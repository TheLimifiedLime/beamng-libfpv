// libfpv's video feed (frame.video_feed) as a BeamNG post effect over the FPV
// view: the analog link's noise (grain, sparkles, torn and rolling lines,
// snow, colour loss, motor noise), the camera's resolution and aspect with
// black bars, and digital breakup. A port of libfpv's
// docs/renderers/fpv_video_d3d9.h (keep in step), drawn in one pass at the
// screen's resolution instead of into a field texture first: each screen
// pixel evaluates the field line it shows. An analog field with the
// resolution effect is read from the camera's sensor, the pass before this
// one (videoFeedSensor.cs.hlsl, texture 2). The constants change once a field
// (videoFeed.lua), so the noise holds still between fields. An analog OSD
// goes into the signal like the flight controller's OSD chip writes it, from
// frame.osd (constants) and libfpv's OSD font (texture 1), so it tears, rolls
// and sparkles with the picture; the host then draws no ImGui OSD.
// Not here: the lens (the host runs libfpv with FPV_INIT_NO_LENS_DISTORTION)
// and a digital link's frozen picture (no history texture).
#define PFX_COMPUTE 1

#include "shaders/common/postFx/postFx.h.hlsl"
#include "shaders/libfpv/videoFeedLines.h.hlsl"

uniform_sampler2D(inputTex, 0);
uniform_sampler2D(vfFont, 1);  // libfpv's OSD font: 12 x 18 glyphs, 16 to a row, analog font first
uniform_sampler2D(vfSensor, 2); // the camera's sensor: 960 x 576, its frame's lines (480 or 576) from the top

cbuffer perDraw : register(b0)
{
    uniform float4 vfMode;    // mode (1 analog, 2 digital), noise, res, parity
    uniform float4 vfField;   // roll, seed, active lines, total lines
    uniform float4 vfCycles;  // luma cycles, chroma cycles, subcarrier cycles, sharpening
    uniform float4 vfAspect;  // picture aspect, display aspect, raster width, raster height
    uniform float4 vfDigital; // block errors, softness
    uniform float4 vfInterf;  // amplitude, cycles per line, step per line, phase
    uniform float4 vfUpset;   // chroma boost, tint I, Q, hue sweep (turns)
    uniform float4 vfOsd;     // OSD in the signal (0/1), its lines (rows x 18)
    VF_LINE_UNIFORMS
    VF_OSD_UNIFORMS
    POSTFX_UNIFORMS
};

#include "shaders/common/postFx/postFxCompute.h.hlsl"

// two lines per float4: x, y the even line, z, w the odd one (main.lua, packLines)
groupshared float4 vfLines[VF_LINE_CONSTS];
// frame.osd, row major, 3 characters per float (low byte first), 12 per float4 (videoFeed.lua, packOsd)
groupshared float4 vfOsdGrid[VF_OSD_CONSTS];

static const float VF_PI = 3.14159265;
static float vfNoise, vfRes, vfParity, vfRoll, vfSeed, vfActiveLines, vfTotalLines;
static float vfLumaCycles, vfChromaCycles, vfSubcarrier, vfSharpen, vfPicAspect, vfSceneAspect;
static float2 vfRaster;
static float vfOsdIn, vfOsdLines, vfDirect;

// Dave Hoskins' hash without sine: the same on every GPU
float vfH13(float3 p) { p = frac(p * 0.1031); p += dot(p, p.zyx + 31.32); return frac((p.x + p.y) * p.z); }
float vfGn(float3 p) { return (vfH13(p) + vfH13(p + float3(17.1, 3.7, 9.3)) - 1.0) * 2.45; }
float vfGlmod(float x, float y) { return x - y * floor(x / y); }

// picture (0..1, y up) to the scene (0..1, y up): its middle at the picture's aspect
float2 vfSceneUv(float2 p) {
  float2 d = p - 0.5;
  float s = vfPicAspect / vfSceneAspect;
  if (s <= 1.0) d.x *= s; else d.y /= s;
  return d + 0.5;
}
static const float2 VF_SENSOR_SIZE = float2(960.0, 576.0);  // videoFeed.lua, sensorSize
float3 vfTap(float2 p) {
  // an analog field with the resolution effect: the sensor's picture as it is, edges clamped
  [branch] if (vfDirect > 0.5) {
    float v = clamp((1.0 - p.y) * 2.0 * vfActiveLines, 0.5, 2.0 * vfActiveLines - 0.5) / VF_SENSOR_SIZE.y;
    return vfSensorTex.SampleLevel(vfSensor_sampler_, float2(saturate(p.x), v), 0).rgb;
  }
  float2 s = vfSceneUv(p);
  if (s.x < 0.0 || s.x > 1.0 || s.y < 0.0 || s.y > 1.0) return float3(0.0, 0.0, 0.0);
  float2 t = viewportCoordToRenderTarget(float2(s.x, 1.0 - s.y), rtParams0);
  return tex2D(inputTex, t).rgb;
}
float vfLuma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
float3 vfToYiq(float3 c) {
  return float3(vfLuma(c), dot(c, float3(0.596, -0.274, -0.322)), dot(c, float3(0.211, -0.523, 0.312)));
}
float3 vfToRgb(float3 y) {
  return float3(dot(y, float3(1.0, 0.956, 0.621)), dot(y, float3(1.0, -0.272, -0.647)), dot(y, float3(1.0, -1.106, 1.703)));
}

// The OSD chip's picture (360 font pixels by vfOsdLines, premultiplied): font
// pixel (i, ln) of the grid, nearest.
uint vfOsdChar(uint k) {
  uint f = k / 3u;
  float4 q = vfOsdGrid[min(f >> 2, (uint)VF_OSD_CONSTS - 1u)];
  uint c = f & 3u;
  float v = c == 0u ? q.x : c == 1u ? q.y : c == 2u ? q.z : q.w;
  return ((uint)v >> (8u * (k % 3u))) & 255u;
}
float4 vfOsdTexel(float i, float ln) {
  if (i < 0.0 || i >= 360.0 || ln < 0.0 || ln >= vfOsdLines) return float4(0.0, 0.0, 0.0, 0.0);
  uint ix = (uint)i, il = (uint)ln;
  uint g = vfOsdChar((il / 18u) * 30u + ix / 12u);
  if (g == 0u || g == 32u) return float4(0.0, 0.0, 0.0, 0.0);
  // Sampled (point, clamp) rather than Load(): the engine binds a texture to a
  // sampler it finds by name in the shader, and an unused sampler is compiled out.
  float2 dim; vfFontTex.GetDimensions(dim.x, dim.y);
  float2 texel = float2((g % 16u) * 12u + ix % 12u, (g / 16u) * 18u + il % 18u) + 0.5;
  return vfFontTex.SampleLevel(vfFont_sampler_, texel / dim, 0);
}
// The chip's own grid, a font pixel two samples wide and one field line tall (S, measured
// on a Cobra X DVR: 24 x 36 pixel cells in its 720 x 480 frame), column 0 nine samples
// into the line (column 29 is cut at the right edge) and NTSC's 13 rows starting two field
// lines above the picture; PAL's 16 rows fill its 288 lines. NTSC with all 16 rows (288
// lines in 240) is scaled to fit 0.95 of the picture around its centre. Looked up at the field's
// own frame line (interlaced, as the chip writes it) between the four nearest font
// pixels, each step kept to about a sample or a line, so every glyph row stays and the
// edges crisp. x 0..1 across the line, line from the top. Over a picture of another
// aspect (resolution off) the grid stays 4:3.
float4 vfOsdChip(float x, float fieldLine) {
  if (vfRes < 0.5) x = (x - 0.5) * vfPicAspect / (4.0 / 3.0) + 0.5;
  if (vfOsdIn < 0.5) return float4(0.0, 0.0, 0.0, 0.0);
  float2 S = float2(1.0, 1.0); float left = 9.0, top = vfActiveLines < 288.0 ? -4.0 : vfActiveLines - vfOsdLines;
  if (vfOsdLines > vfActiveLines) {
    S = float2(0.95, 0.95 * vfActiveLines / vfOsdLines); left = 360.0 * (1.0 - S.x); top = vfActiveLines - vfOsdLines * S.y;
  }
  float gx = (x * 720.0 - left) / (2.0 * S.x) - 0.5;
  float gy = (2.0 * fieldLine + vfParity + 0.5 - top) / (2.0 * S.y) - 0.5;
  float ix = floor(gx), iy = floor(gy);
  float2 f = saturate((float2(gx - ix, gy - iy) - 0.5) * (2.0 * S) + 0.5);
  return lerp(lerp(vfOsdTexel(ix, iy), vfOsdTexel(ix + 1.0, iy), f.x),
              lerp(vfOsdTexel(ix, iy + 1.0), vfOsdTexel(ix + 1.0, iy + 1.0), f.x), f.y);
}

// One line's data, as fpv_video_feed.lines' two texels would sample:
// A = grain | density << 6 | chroma << 12 | picture << 18 (6 bits each, / 63)
// B = shift (12 bits, / 4094) | luma << 12 | hue << 18 (6 bits, / 62: 31 is the middle)
void vfLineData(float ln, out float4 t0, out float4 t1, out float shift) {
  uint i = (uint)clamp(ln, 0.0, 2.0 * VF_LINE_CONSTS - 1.0);
  float4 q = vfLines[i >> 1];
  bool odd = (i & 1u) != 0;
  uint a = (uint)(odd ? q.z : q.x), b = (uint)(odd ? q.w : q.y);
  t0 = float4(a & 63, (a >> 6) & 63, (a >> 12) & 63, (a >> 18) & 63) / 63.0;
  shift = float(b & 4095) / 4094.0 * 0.5 - 0.25;
  t1 = float4(0.0, 0.0, float((b >> 12) & 63) / 62.0, float((b >> 18) & 63) / 62.0);
}

float3 vfAnalog(float2 uv) {
  float2 px = floor(uv * vfRaster);
  // the field line this pixel shows (from the top) and, when the picture
  // rolls, the transmitted line it carries
  float lineF = vfRes > 0.5 ? vfRaster.y - 1.0 - px.y : (1.0 - uv.y) * vfActiveLines;
  float rolled = vfGlmod(lineF + vfRoll * vfTotalLines, vfTotalLines);
  float ln = floor(rolled);
  float4 t0 = float4(0.0, 0.0, 1.0, 1.0), t1 = float4(0.5, 0.5, 0.5, 0.5);
  float shift = 0.0;
  if (vfNoise > 0.5) vfLineData(ln, t0, t1, shift);
  bool blank = rolled >= vfActiveLines;  // the vertical blanking: a black bar
  // where the line sits in the camera's picture: interlaced, a field carries every other line
  // (with the resolution effect, the camera's field integration: a field line is the sum of
  // two of the sensor's frame lines, 2 line + parity and the next, read between them)
  float yTop = vfRes > 0.5 ? (2.0 * ln + vfParity + 1.0) / (2.0 * vfActiveLines) : rolled / vfActiveLines;
  float x = (vfRes > 0.5 ? (px.x + 0.5) / vfRaster.x : uv.x) + shift;
  // a line torn past its end shows the black porch, then the next line's start
  bool porch = false;
  if (x > 1.0) { x -= 1.035; porch = x < 0.0; } else if (x < 0.0) { x += 1.035; porch = x > 1.0; }
  float2 p = float2(x, 1.0 - yTop);
  float3 yiq;
  float ph = 2.0 * VF_PI * (x * vfSubcarrier + 0.5 * ln + 0.5 * vfParity);
  float2 carrier = float2(cos(ph), sin(ph));
  [branch] if (vfRes > 0.5) {
    // the camera and the link: luma limited to lumaCycles (about -6 dB there), colour
    // to chromaCycles, colour a little late
    float sl = 0.25 / vfLumaCycles, sc = 0.35 / vfChromaCycles;
    float Y = 0.0, Yring = 0.0, wsum = 0.0; float3 wide = float3(0.0, 0.0, 0.0); float wcs = 0.0;
    [loop] for (int i = -3; i <= 3; i++) {
      float fi = float(i); float w = exp(-0.5 * (fi * 0.75) * (fi * 0.75));
      float2 q = p + float2(fi * 0.75 * sl, 0.0);
      float y = vfLuma(vfTap(q));
      Y += w * y; wsum += w; if (abs(fi) >= 2.0) Yring += y * 0.25;
      wide += w * vfTap(p + float2(fi * 0.75 * sc + 0.3 * sc, 0.0)); wcs += w;
    }
    Y /= wsum; wide /= wcs;
    // the camera's edge enhancement and the goggles' peaking: crisp edges with halos
    Y += (0.6 + vfSharpen * 1.6) * (Y - Yring);
    yiq = float3(Y, vfToYiq(wide).yz);
    // composite: fine detail near the subcarrier decodes as colour (rainbows)
    float hp = 0.5 / vfSubcarrier;
    float yc = vfLuma(vfTap(p));
    float yhf = yc - 0.5 * (vfLuma(vfTap(p + float2(hp, 0.0))) + vfLuma(vfTap(p - float2(hp, 0.0))));
    yiq.yz += 0.45 * yhf * carrier;
  } else {
    yiq = vfToYiq(vfTap(p));
  }
  // The OSD chip switches the video to its black or white level after the camera: sharp
  // pixels, a little softened by the link, its colour gone, and faint colour dots where
  // its steps ring in the decoder's colour filter.
  float osdA = 0.0;
  [branch] if (vfOsdIn > 0.5 && !blank) {
    float s1 = 1.0 / 720.0;
    float4 oc = vfOsdChip(x, ln), ol = vfOsdChip(x - s1, ln), orr = vfOsdChip(x + s1, ln);
    float4 ol2 = vfOsdChip(x - 2.0 * s1, ln), or2 = vfOsdChip(x + 2.0 * s1, ln);
    float a = 0.7 * oc.a + 0.15 * (ol.a + orr.a);
    float oy = 1.1 * (0.7 * oc.r + 0.15 * (ol.r + orr.r));  // the chip's white sits over the picture's peak
    float y0 = yiq.x;
    yiq.x = yiq.x * (1.0 - a) + oy;
    yiq.yz *= 1.0 - a;
    osdA = a;
    // NTSC cross-colour: the decoder's notch can't tell the OSD's one-pixel strokes (near
    // the subcarrier's period) from colour, and demodulates them into a solid hue over a
    // glyph; the subcarrier turns half a cycle a field, so the next field shows the
    // complementary hue. Wide strokes stay white.
    float2 cx = float2(0.0, 0.0); float cw = 1.0;
    [branch] if (oc.a + ol.a + orr.a + ol2.a + or2.a > 0.0) { cw = 0.0; [loop] for (int k = -4; k <= 4; k++) {
      float fk = float(k), xs = x + fk * s1;
      float4 o = vfOsdChip(xs, ln);
      float w = exp(-0.08 * fk * fk), phk = 2.0 * VF_PI * (xs * vfSubcarrier + 0.5 * vfParity);
      cx += w * (o.r + (1.0 - o.a) * y0) * float2(cos(phk), sin(phk)); cw += w;
    } }
    yiq.yz += 0.35 * cx / cw;
  }
  // the black porch where a torn line starts, the blanking bar of a rolling picture:
  // black while there is a signal, the receiver's snow when there is none
  if (porch) yiq = float3(0.0, 0.0, 0.0);
  [branch] if (vfNoise > 0.5) {
    float grain = t0.r * 0.5, density = t0.g * t0.g * t0.g, chroma = t0.b, pic = t0.a;
    float hue = (t1.a - 0.5) * 2.0 * VF_PI + 2.0 * VF_PI * vfUpset.w * x;
    float3 sd = float3(0.0, ln, vfSeed);
    // grain: the link's bandwidth stretches it along the line
    float gc = x * vfLumaCycles * 2.0; float gi = floor(gc), gf = gc - gi;
    float g = lerp(vfGn(sd + float3(gi, 0.0, 0.0)), vfGn(sd + float3(gi + 1.0, 0.0, 0.0)), gf);
    float cc = x * 360.0; float ci = floor(cc), cf = cc - ci;
    float2 gcol = lerp(float2(vfGn(sd + float3(ci, 51.0, 0.0)), vfGn(sd + float3(ci, 77.0, 0.0))),
                       float2(vfGn(sd + float3(ci + 1.0, 51.0, 0.0)), vfGn(sd + float3(ci + 1.0, 77.0, 0.0))), cf);
    // no picture: the receiver shows its own noise, coarse grey streaks
    float sc2 = x * 260.0; float si = floor(sc2), sf = sc2 - si;
    float snow = 0.42 + 0.30 * lerp(vfGn(sd + float3(si, 9.0, 1.0)), vfGn(sd + float3(si + 1.0, 9.0, 1.0)), sf) + 0.12 * g;
    if (blank) { yiq = float3(0.01, 0.0, 0.0); chroma = 0.0; }
    yiq.x = lerp(snow, yiq.x, pic);
    yiq.yz *= pic;
    // colour: the burst's phase (hue), the colour killer, and the decoder thrown off
    // by a hit (oversaturated, the hue sweeping across, the highlights tinted)
    float cs = cos(hue), sn = sin(hue);
    yiq.yz = float2(cs * yiq.y - sn * yiq.z, sn * yiq.y + cs * yiq.z) * chroma * (1.0 + vfUpset.x);
    yiq.yz += vfUpset.yz * saturate(yiq.x) * chroma;
    yiq.x += grain * g;
    // FM noise is strongest high up the spectrum, where the colour lives: saturated
    // colour speckle while the burst holds; the colour killer leaves grey snow
    yiq.yz += grain * 1.0 * gcol * chroma;
    // over the OSD's white strokes the noise turns the colour much harder (thin bright
    // strokes put their energy where the colour lives): glyphs come out tinted in patches
    [branch] if (osdA > 0.0) {
      float wc = x * 90.0; float wi = floor(wc), wf = wc - wi; float3 wd = float3(0.0, floor(ln * 0.25), vfSeed);
      float2 wash = lerp(float2(vfGn(wd + float3(wi, 23.0, 0.0)), vfGn(wd + float3(wi, 41.0, 0.0))),
                         float2(vfGn(wd + float3(wi + 1.0, 23.0, 0.0)), vfGn(wd + float3(wi + 1.0, 41.0, 0.0))), wf);
      yiq.yz += osdA * saturate(yiq.x) * (grain * 3.0 * wash + grain * 2.0 * gcol) * chroma;
    }
    // FM clicks: specks a sample or two long, as often coloured as dark: black or a
    // colour on bright, white on dark. The whites click first (the carrier swings
    // furthest there), the darks hardly. Goggles show them in dense bands; the odd
    // lone click of a fair line doesn't show, so a sparse line keeps few of them.
    [branch] if (density > 0.0) {
      float lum = saturate(yiq.x);
      float dens = density * (0.15 + 1.7 * lum * lum) * smoothstep(0.004, 0.04, density);
      float kc = x * 360.0; float k0 = floor(kc);
      [loop] for (int j = 0; j < 2; j++) {
        float cell = k0 - float(j);
        float3 q = sd + float3(cell, 0.0, 33.0);
        [branch] if (vfH13(q) < dens) {
          float dist = kc - cell - vfH13(q + 1.3) * 0.5;
          float len = 0.35 + 0.6 * vfH13(q + 2.9);
          float v = dist < 0.0 || dist > len ? 0.0 : 1.0;
          float pol = vfH13(q + 4.7) < 0.85 ? (lum < 0.4 ? 1.0 : -1.0) : (vfH13(q + 6.1) < 0.5 ? 1.0 : -1.0);
          float hueK = 2.0 * VF_PI * vfH13(q + 7.7);
          float sat = vfH13(q + 8.3);
          yiq.x += pol * v * (1.0 - 0.6 * sat) * 0.9;
          yiq.yz += float2(cos(hueK), sin(hueK)) * v * sat * 0.6 * max(chroma, 0.2);
        }
      }
    }
    // motor and ESC noise on the power wiring, and the line's own offset
    yiq.x += vfInterf.x * sin(2.0 * VF_PI * (x * vfInterf.y + ln * vfInterf.z + vfInterf.w));
    yiq.x += t1.b - 0.5;
  }
  return saturate(vfToRgb(yiq));
}

float3 vfBoxTap(float2 p, float2 size) {
  float2 o = 0.25 * size;
  return 0.25 * (vfTap(p + float2(-o.x, -o.y)) + vfTap(p + float2(o.x, -o.y)) + vfTap(p + float2(-o.x, o.y)) + vfTap(p + float2(o.x, o.y)));
}
float3 vfDigitalPix(float2 uv) {
  float2 p = uv;
  float blocks = vfDigital.x, softness = vfDigital.y;
  float3 c = vfRes > 0.5 ? vfBoxTap(p, 1.0 / vfRaster) : vfTap(p);
  float2 bsize = 16.0 / vfAspect.zw;
  float2 b = floor(p / bsize);
  [branch] if (softness > 0.0) {  // the bitrate drops: detail goes first, in blocks
    float2 bc = (b + 0.5) * bsize;
    float3 dc = vfBoxTap(bc, bsize);
    float3 mid = vfBoxTap(p, bsize * 0.5);
    c = lerp(c, lerp(mid, dc, 0.35 * softness), softness);
  }
  [branch] if (vfNoise > 0.5 && blocks > 0.0) {
    float3 q = float3(b, vfSeed);
    // a lost packet takes a run of blocks along the row, then the decoder resyncs
    float runStart = floor(b.x / 6.0);
    float run = vfH13(float3(runStart, b.y, vfSeed + 3.1));
    float runLen = 1.0 + floor(vfH13(float3(runStart, b.y, vfSeed + 9.7)) * 6.0);
    bool inRun = run < blocks * 0.7 && b.x - runStart * 6.0 < runLen;
    [branch] if (inRun || vfH13(q) < blocks * 0.3) {
      float kind = vfH13(q + 5.5);
      [branch] if (kind < 0.6) {  // stale, moved by a broken motion vector (this frame's: no history here)
        float2 mv = (float2(vfH13(q + 1.1), vfH13(q + 2.2)) - 0.5) * bsize * 3.0;
        c = vfTap(p + mv);
      } else if (kind < 0.9) {  // only the DC: a flat block, colour off
        float3 dc = vfBoxTap((b + 0.5) * bsize, bsize);
        float3 y = vfToYiq(dc);
        y.yz += (float2(vfH13(float3(runStart, b.y, vfSeed + 3.3)), vfH13(float3(runStart, b.y, vfSeed + 4.4))) - 0.5) * 0.18;
        float2 f = frac(p / bsize) * 2.0 - 1.0;
        y.x += 0.08 * (vfH13(q + 6.6) - 0.5) * (f.x + f.y);
        c = vfToRgb(y);
      } else {  // garbage coefficients: stripes
        float2 f = frac(p / bsize);
        float s = cos(VF_PI * floor(vfH13(q + 7.7) * 8.0) * f.x) * cos(VF_PI * floor(vfH13(q + 8.8) * 8.0) * f.y);
        c = saturate(vfBoxTap((b + 0.5) * bsize, bsize) + 0.25 * s * float3(0.8, 1.0, 0.7));
      }
    }
  }
  return saturate(c);
}

PFX_NUMTHREADS
void main(uint3 dispatchThreadID : SV_DispatchThreadID, uint groupIndex : SV_GroupIndex)
{
    // the lines into groupshared memory, before any thread leaves
    VF_LOAD_LINES(vfLines, vfOsdGrid, groupIndex)
    GroupMemoryBarrierWithGroupSync();

    uint2 storePos;
    if (!postFxComputeThread(dispatchThreadID, storePos))
    {
        return;
    }

    float mode = vfMode.x;
    vfNoise = vfMode.y; vfRes = vfMode.z; vfParity = vfMode.w;
    vfRoll = vfField.x; vfSeed = vfField.y; vfActiveLines = vfField.z; vfTotalLines = vfField.w;
    vfOsdIn = mode < 1.5 ? vfOsd.x : 0.0; vfOsdLines = max(vfOsd.y, 18.0);
    vfLumaCycles = vfCycles.x; vfChromaCycles = vfCycles.y; vfSubcarrier = vfCycles.z; vfSharpen = vfCycles.w;

    // the picture on the screen: the goggles' aspect with black bars, or all of it
    float2 vp = dispatchRect.zw;
    vfSceneAspect = vp.x / vp.y;
    float4 rect = float4(0.0, 0.0, vp.x, vp.y);
    vfPicAspect = vfSceneAspect;
    if (vfRes > 0.5 && vfAspect.x > 0.1) {
      float shown = vfAspect.y > 0.1 ? vfAspect.y : vfAspect.x;
      vfPicAspect = vfAspect.x;
      if (vp.x / vp.y > shown) { rect.z = vp.y * shown; rect.x = (vp.x - rect.z) * 0.5; }
      else { rect.w = vp.x / shown; rect.y = (vp.y - rect.w) * 0.5; }
    }
    float2 pix = float2(dispatchThreadID.xy) + 0.5;  // top left origin
    float2 q = (pix - rect.xy) / rect.zw;
    if (q.x < 0.0 || q.x > 1.0 || q.y < 0.0 || q.y > 1.0)
    {
        pfxOut[storePos] = float4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    // the signal's raster: an analog field, a digital frame, or the screen's pixels
    vfRaster = rect.zw;
    if (vfRes > 0.5 && mode < 1.5) vfRaster = float2(vfAspect.z, vfActiveLines);
    else if (vfRes > 0.5) vfRaster = vfAspect.zw;
    vfRaster = max(vfRaster, float2(1.0, 1.0));
    // bob: a field's lines sit half a line lower when it carries the odd lines
    float fromTop = q.y;
    if (vfRes > 0.5 && mode < 1.5) fromTop = clamp((q.y * vfActiveLines - 0.5 * vfParity) / vfActiveLines, 0.0, 0.99999);
    float2 uv = float2(q.x, 1.0 - fromTop);  // GL's: y up

    vfDirect = vfRes > 0.5 && mode < 1.5 ? 1.0 : 0.0;
    float3 c = mode < 1.5 ? vfAnalog(uv) : vfDigitalPix(uv);
    // Diagnostics: a red square top left while the OSD should be in the signal
    // but no font texture is bound; with vfOsd.z the font itself, as sampled.
    if (vfOsdIn > 0.5) {
      float2 rp = pix - rect.xy;  // from the picture's top left (the bars return above)
      float2 fdim; vfFontTex.GetDimensions(fdim.x, fdim.y);
      if (fdim.x < 1.0 && all(rp < 24.0)) c = float3(1.0, 0.0, 0.0);
      if (vfOsd.z > 0.5 && fdim.x >= 1.0 && rp.x < fdim.x && rp.y < fdim.y) {
        float4 f = vfFontTex.SampleLevel(vfFont_sampler_, rp / fdim, 0);
        c = float3(0.3, 0.0, 0.3) * (1.0 - f.a) + f.rgb;
      }
    }
    pfxOut[storePos] = float4(c, 1.0);
}
