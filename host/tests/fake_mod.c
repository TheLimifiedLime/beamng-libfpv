/*
 * fake_mod - a synthetic BeamNG client for exercising the host without the
 * game. It connects, says hello, spawns a drone on flat ground, sends ticks at
 * 100 Hz, presses F7 through the input channel, and prints what comes back.
 */
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "bfh.h"
#include "util.h"

static int send_msg(int fd, uint16_t type, uint32_t seq, const void *body,
                    size_t len) {
    bfh_header hdr = {
        .magic = BFH_MAGIC,
        .size = (uint32_t)len,
        .type = type,
        .version = BFH_VERSION,
        .seq = seq,
    };
    if (write_full(fd, &hdr, sizeof hdr) < 0) return -1;
    return len ? write_full(fd, body, len) : 0;
}

static int recv_msg(int fd, bfh_header *hdr, Buf *body) {
    if (read_full(fd, hdr, sizeof *hdr) < 0) return -1;
    body->len = 0;
    buf_reserve(body, hdr->size);
    if (hdr->size && read_full(fd, body->data, hdr->size) < 0) return -1;
    body->len = hdr->size;
    return 0;
}

int main(int argc, char **argv) {
    const char *user_dir = argc > 1 ? argv[1] : "/tmp/opencode/fake-user";
    int port = argc > 2 ? atoi(argv[2]) : BFH_PORT;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
        perror("connect");
        return 1;
    }
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);

    Buf body, frame;
    buf_init(&body, 8192);
    buf_init(&frame, 8192);
    bfh_header hdr;

    bfh_hello hello;
    memset(&hello, 0, sizeof hello);
    snprintf(hello.user_dir, sizeof hello.user_dir, "%s", user_dir);
    if (send_msg(fd, BFH_HELLO, 1, &hello, sizeof hello) < 0) return 1;
    if (recv_msg(fd, &hdr, &body) < 0) return 1;
    bfh_status st;
    memcpy(&st, body.data, sizeof st);
    printf("hello: result=%d '%s'\n", st.result, st.message);

    bfh_start start;
    memset(&start, 0, sizeof start);
    start.position[0] = 0;
    start.position[1] = 0;
    start.position[2] = 2;
    start.rotation[3] = 1;
    if (send_msg(fd, BFH_START, 2, &start, sizeof start) < 0) return 1;
    if (recv_msg(fd, &hdr, &body) < 0) return 1;
    memcpy(&st, body.data, sizeof st);
    printf("start: result=%d '%s'\n", st.result, st.message);

    bfh_ray_hit hits[8];
    memset(hits, 0, sizeof hits);
    /* Ground under the spawn, and a low wall in front (+X). */
    hits[0].point[2] = 0;
    hits[0].normal[2] = 1;
    hits[1].point[0] = 2;
    hits[1].point[2] = 0;
    hits[1].normal[2] = 1;
    hits[2].point[0] = 3;
    hits[2].point[1] = 0;
    hits[2].point[2] = 1;
    hits[2].normal[0] = -1;

    uint32_t seq = 3;
    for (int i = 0; i < 220; i++) {
        bfh_tick tick;
        memset(&tick, 0, sizeof tick);
        tick.dt = 0.01f;
        tick.display_width = 1920;
        tick.display_height = 1080;
        tick.flags = BFH_TICK_DRAW_OVERLAY;
        if (i == 130) tick.flags |= BFH_TICK_TOGGLE_OVERLAY;
        if (i >= 20) {
            tick.flags |= BFH_TICK_TEST_CHANNELS;
            tick.test_channels[0] = 0.0f;  /* roll */
            tick.test_channels[1] = 0.0f;  /* pitch */
            tick.test_channels[2] = i >= 60 ? 0.5f : -1.0f; /* throttle */
            tick.test_channels[3] = 0.0f;  /* yaw */
            tick.test_channels[4] = 1.0f;  /* AUX1 arm */
            for (int c = 5; c < 10; c++) tick.test_channels[c] = -1.0f;
        }
        tick.hit_count = 3;
        tick.view = FPV_VIEW_FPV;

        Buf tb;
        buf_init(&tb, sizeof tick + sizeof hits + 64);
        buf_append(&tb, &tick, sizeof tick);
        buf_append(&tb, hits, sizeof(bfh_ray_hit) * tick.hit_count);

        /* Frame 100 establishes the baseline; 101 presses F7, 103 releases.
         * 120 opens the overlay with F8; 122 releases it and types text. */
        if (i == 100 || i == 101 || i == 103 || i == 120 || i == 122) {
            bfh_input in;
            memset(&in, 0, sizeof in);
            int key = 0;
            if (i == 101) key = FPV_KEY_F7;
            if (i == 120) key = FPV_KEY_F8;
            in.key_count = key ? 1 : 0;
            in.mouse_x = 100;
            in.mouse_y = 200;
            in.flags = (i == 100) ? BFH_INPUT_BASELINE : 0;
            if (i == 122) in.text_len = 9;
            Buf ib;
            buf_init(&ib, sizeof in + 4);
            buf_append(&ib, &in, sizeof in);
            if (key) {
                int32_t k = key;
                buf_append(&ib, &k, sizeof k);
            }
            if (i == 122) buf_append(&ib, "diff all\n", 9);
            send_msg(fd, BFH_INPUT, seq++, ib.data, ib.len);
            buf_free(&ib);
        }

        if (send_msg(fd, BFH_TICK, seq++, tb.data, tb.len) < 0) return 1;
        buf_free(&tb);

        if (recv_msg(fd, &hdr, &frame) < 0) return 1;
        if (hdr.type != BFH_FRAME) {
            memcpy(&st, frame.data, sizeof st);
            printf("tick: unexpected status %d '%s'\n", st.result, st.message);
            return 1;
        }
        bfh_frame fr;
        memcpy(&fr, frame.data, sizeof fr);
        if (i % 50 == 0 || (i >= 98 && i <= 106) || (i >= 118 && i <= 134) ||
            (i >= 18 && i <= 80 && i % 10 == 0))
            printf("t%3d pos %.2f %.2f %.2f flags %u events %u lists %u "
                   "tex %u/%u bytes %zu\n",
                   i, fr.frame.position[0], fr.frame.position[1],
                   fr.frame.position[2], fr.flags, fr.events,
                   fr.draw_list_count, fr.texture_revision[1],
                   fr.texture_revision[2], frame.len);
        sleep_us(10000);
    }

    send_msg(fd, BFH_STOP, seq++, NULL, 0);
    recv_msg(fd, &hdr, &body);
    printf("stop: done\n");

    buf_free(&body);
    buf_free(&frame);
    close(fd);
    return 0;
}
