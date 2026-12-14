#include <stddef.h>
#include <stdio.h>

#include "bfh.h"

int main(void) {
    printf("version=%u\n", BFH_VERSION);
    printf("fpv_frame=%zu\n", sizeof(fpv_frame));
    printf("channels_off=%zu\n", offsetof(fpv_frame, channels));
    printf("osd_revision_off=%zu\n", offsetof(fpv_frame, osd_revision));
    printf("video_feed_off=%zu\n", offsetof(fpv_frame, video_feed));
    printf("bfh_header=%zu\n", sizeof(bfh_header));
    printf("bfh_hello=%zu\n", sizeof(bfh_hello));
    printf("bfh_status=%zu\n", sizeof(bfh_status));
    printf("bfh_start=%zu\n", sizeof(bfh_start));
    printf("bfh_ray_hit=%zu\n", sizeof(bfh_ray_hit));
    printf("bfh_mesh=%zu\n", sizeof(bfh_mesh));
    printf("bfh_box=%zu\n", sizeof(bfh_box));
    printf("bfh_tick=%zu\n", sizeof(bfh_tick));
    printf("bfh_frame=%zu\n", sizeof(bfh_frame));
    printf("bfh_input=%zu\n", sizeof(bfh_input));
    printf("bfh_draw_list=%zu\n", sizeof(bfh_draw_list));
    printf("bfh_rect=%zu\n", sizeof(bfh_rect));
    printf("bfh_draw_cmd=%zu\n", sizeof(bfh_draw_cmd));
    return 0;
}
