// The camera's sensor, the first pass of an analog feed with the resolution
// effect (libfpv's docs/renderers/fpv_video_d3d9.h, signal MODE 3; keep in
// step): the scene into the camera's own pixels, 960 by the frame's lines
// (480 NTSC, 576 PAL; the target is always 960 x 576 and the rows past the
// frame's are left black), each the average of 4 x 4 samples over its area,
// the light the sensor's pixel gathers. The scene is at the screen's
// resolution, several of its pixels to one of the sensor's: read at one point
// a field line, edges snapped to whole lines (hard stair steps that crawled).
// videoFeed.cs.hlsl then reads its field lines from here, between two frame
// lines. No lens (the host runs libfpv with FPV_INIT_NO_LENS_DISTORTION): the
// picture's middle at its aspect, as videoFeed.cs.hlsl's vfTap.
#define PFX_COMPUTE 1

#include "shaders/common/postFx/postFx.h.hlsl"

uniform_sampler2D(inputTex, 0);

cbuffer perDraw : register(b0)
{
    uniform float4 vfSensor;  // on (0/1), picture aspect, frame lines (480/576), 0
    POSTFX_UNIFORMS
};

#include "shaders/common/postFx/postFxCompute.h.hlsl"

static float vfPicAspect, vfSceneAspect;

// picture (0..1, top left origin) to the scene: its middle at the picture's aspect
float3 vfSensorTap(float2 p) {
  float2 d = p - 0.5;
  float s = vfPicAspect / vfSceneAspect;
  if (s <= 1.0) d.x *= s; else d.y /= s;
  float2 s2 = d + 0.5;
  if (s2.x < 0.0 || s2.x > 1.0 || s2.y < 0.0 || s2.y > 1.0) return float3(0.0, 0.0, 0.0);
  return inputTexTex.SampleLevel(inputTex_sampler_, viewportCoordToRenderTarget(s2, rtParams0), 0).rgb;
}

PFX_NUMTHREADS
void main(uint3 dispatchThreadID : SV_DispatchThreadID)
{
    uint2 storePos;
    if (!postFxComputeThread(dispatchThreadID, storePos))
    {
        return;
    }
    float2 size = float2(dispatchRect.z, vfSensor.z);
    if (vfSensor.x < 0.5 || float(dispatchThreadID.y) >= size.y)
    {
        pfxOut[storePos] = float4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    // the scene's aspect: the viewport's pixels in the back buffer
    float2 dim; inputTexTex.GetDimensions(dim.x, dim.y);
    float2 vp = dim * rtParams0.zw;
    vfSceneAspect = vp.x / max(vp.y, 1.0);
    vfPicAspect = vfSensor.y > 0.1 ? vfSensor.y : vfSceneAspect;

    float2 uv = (float2(dispatchThreadID.xy) + 0.5) / size;
    float3 c = float3(0.0, 0.0, 0.0);
    [unroll] for (int j = 0; j < 4; j++)
      [unroll] for (int i = 0; i < 4; i++) c += vfSensorTap(saturate(uv + (float2(i, j) - 1.5) * 0.25 / size));
    pfxOut[storePos] = float4(c / 16.0, 1.0);
}
