#include "draw.h"

#include <math.h>
#include <string.h>

#include "util.h"

static float fabsf_(float v) { return v < 0 ? -v : v; }

/* ImGui emits a solid quad as indices v0,v1,v2, v0,v2,v3 into four
 * axis-aligned vertices. Only those can become a PrimRectUV. */
static int is_rect_quad(const fpv_draw_list *l, const fpv_draw_cmd *cmd,
                        uint32_t i) {
    const uint32_t *idx = l->indices + cmd->index_offset + i;
    if (idx[0] != idx[3] || idx[2] != idx[4] || idx[1] == idx[5]) return 0;

    const fpv_draw_vertex *v0 = l->vertices + cmd->vertex_offset + idx[0];
    const fpv_draw_vertex *v1 = l->vertices + cmd->vertex_offset + idx[1];
    const fpv_draw_vertex *v2 = l->vertices + cmd->vertex_offset + idx[2];
    const fpv_draw_vertex *v3 = l->vertices + cmd->vertex_offset + idx[5];

    /* PrimRectUV has one colour; a gradient quad must stay triangles. */
    if (v0->color != v1->color || v0->color != v2->color ||
        v0->color != v3->color)
        return 0;

    const float eps = 0.01f;
    if (fabsf_(v0->pos[1] - v1->pos[1]) > eps) return 0;
    if (fabsf_(v2->pos[1] - v3->pos[1]) > eps) return 0;
    if (fabsf_(v0->pos[0] - v3->pos[0]) > eps) return 0;
    if (fabsf_(v1->pos[0] - v2->pos[0]) > eps) return 0;
    return 1;
}

static void emit_cmd(Buf *cmds, const fpv_draw_cmd *cmd, uint32_t rect_base,
                     uint32_t rect_count, uint32_t vert_base,
                     uint32_t vert_count) {
    if (!rect_count && !vert_count) return;
    bfh_draw_cmd out;
    memset(&out, 0, sizeof out);
    memcpy(out.clip_rect, cmd->clip_rect, sizeof out.clip_rect);
    out.texture_id = (uint32_t)cmd->texture_id;
    out.rect_offset = rect_base;
    out.rect_count = rect_count;
    out.vertex_offset = vert_base;
    out.vertex_count = vert_count;
    buf_append(cmds, &out, sizeof out);
}

enum { RUN_NONE, RUN_RECTS, RUN_VERTS };

static void serialize_list(Buf *out, const fpv_draw_list *l) {
    Buf rects, verts, cmds;
    buf_init(&rects, 256);
    buf_init(&verts, 256);
    buf_init(&cmds, 128);

    for (uint32_t c = 0; c < l->command_count; c++) {
        const fpv_draw_cmd *cmd = &l->commands[c];
        const uint32_t n = cmd->index_count;
        uint32_t i = 0;
        int mode = RUN_NONE;
        uint32_t run_base = 0;

        while (i < n) {
            if (i + 6 <= n && is_rect_quad(l, cmd, i)) {
                if (mode == RUN_VERTS) {
                    emit_cmd(&cmds, cmd, 0, 0, run_base,
                             (uint32_t)(verts.len / sizeof(fpv_draw_vertex)) -
                                 run_base);
                }
                if (mode != RUN_RECTS) {
                    mode = RUN_RECTS;
                    run_base = (uint32_t)(rects.len / sizeof(bfh_rect));
                }
                const uint32_t *idx = l->indices + cmd->index_offset + i;
                const fpv_draw_vertex *v0 =
                    l->vertices + cmd->vertex_offset + idx[0];
                const fpv_draw_vertex *v2 =
                    l->vertices + cmd->vertex_offset + idx[2];
                bfh_rect r;
                memcpy(r.a, v0->pos, sizeof r.a);
                memcpy(r.b, v2->pos, sizeof r.b);
                memcpy(r.uv_a, v0->uv, sizeof r.uv_a);
                memcpy(r.uv_b, v2->uv, sizeof r.uv_b);
                r.color = v0->color;
                buf_append(&rects, &r, sizeof r);
                i += 6;
            } else {
                if (mode == RUN_RECTS) {
                    emit_cmd(&cmds, cmd, run_base,
                             (uint32_t)(rects.len / sizeof(bfh_rect)) -
                                 run_base,
                             0, 0);
                }
                if (mode != RUN_VERTS) {
                    mode = RUN_VERTS;
                    run_base =
                        (uint32_t)(verts.len / sizeof(fpv_draw_vertex));
                }
                const fpv_draw_vertex *v = l->vertices + cmd->vertex_offset +
                                          l->indices[cmd->index_offset + i];
                buf_append(&verts, v, sizeof *v);
                i++;
            }
        }
        if (mode == RUN_RECTS)
            emit_cmd(&cmds, cmd, run_base,
                     (uint32_t)(rects.len / sizeof(bfh_rect)) - run_base, 0,
                     0);
        else if (mode == RUN_VERTS)
            emit_cmd(&cmds, cmd, 0, 0, run_base,
                     (uint32_t)(verts.len / sizeof(fpv_draw_vertex)) -
                         run_base);
    }

    size_t list_off = out->len;
    bfh_draw_list head;
    memset(&head, 0, sizeof head);
    buf_append(out, &head, sizeof head);
    buf_append(out, rects.data, rects.len);
    buf_append(out, verts.data, verts.len);
    buf_append(out, cmds.data, cmds.len);

    head.rect_count = (uint32_t)(rects.len / sizeof(bfh_rect));
    head.vertex_count = (uint32_t)(verts.len / sizeof(fpv_draw_vertex));
    head.command_count = (uint32_t)(cmds.len / sizeof(bfh_draw_cmd));
    memcpy(out->data + list_off, &head, sizeof head);

    buf_free(&rects);
    buf_free(&verts);
    buf_free(&cmds);
}

uint32_t draw_serialize(Buf *out, const fpv_draw_data *dd) {
    if (!dd || !dd->list_count) return 0;
    for (uint32_t i = 0; i < dd->list_count; i++)
        serialize_list(out, &dd->lists[i]);
    return dd->list_count;
}
