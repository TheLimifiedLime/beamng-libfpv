#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "bfh.h"
#include "host.h"
#include "log.h"
#include "util.h"

#define MAX_BODY (16u * 1024u * 1024u)

static volatile sig_atomic_t g_stop;
static volatile int g_listen_fd = -1;
static volatile int g_client_fd = -1;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
    if (g_client_fd >= 0) shutdown(g_client_fd, SHUT_RDWR);
    if (g_listen_fd >= 0) shutdown(g_listen_fd, SHUT_RDWR);
}

static int send_status(int fd, uint32_t seq, int32_t result,
                       const char *message) {
    bfh_status st;
    memset(&st, 0, sizeof st);
    st.result = result;
    snprintf(st.message, sizeof st.message, "%s", message ? message : "");
    bfh_header hdr = {
        .magic = BFH_MAGIC,
        .size = sizeof st,
        .type = BFH_STATUS,
        .version = BFH_VERSION,
        .seq = seq,
    };
    if (write_full(fd, &hdr, sizeof hdr) < 0) return -1;
    return write_full(fd, &st, sizeof st);
}

static int send_frame(int fd, uint32_t seq, const Buf *body) {
    bfh_header hdr = {
        .magic = BFH_MAGIC,
        .size = (uint32_t)body->len,
        .type = BFH_FRAME,
        .version = BFH_VERSION,
        .seq = seq,
    };
    if (write_full(fd, &hdr, sizeof hdr) < 0) return -1;
    return write_full(fd, body->data, body->len);
}

static int dispatch(Host *h, int fd, const bfh_header *hdr, const uint8_t *body,
                    size_t len, int *hello_done) {
    char msg[256] = "";

    switch (hdr->type) {
    case BFH_HELLO: {
        if (len < 1) return send_status(fd, hdr->seq, -1, "empty hello");
        char user_dir[512];
        size_t n = strnlen((const char *)body, len < 511 ? len : 511);
        memcpy(user_dir, body, n);
        user_dir[n] = 0;
        host_game_connected(h, user_dir);
        *hello_done = 1;
        return send_status(fd, hdr->seq, 0, host_libfpv_version());
    }
    case BFH_START: {
        if (!*hello_done) return send_status(fd, hdr->seq, -1, "hello first");
        if (len != sizeof(bfh_start))
            return send_status(fd, hdr->seq, -1, "bad start size");
        bfh_start start;
        memcpy(&start, body, sizeof start);
        int rc = host_start(h, &start, msg, sizeof msg);
        return send_status(fd, hdr->seq, rc, msg);
    }
    case BFH_STOP:
        if (!*hello_done) return send_status(fd, hdr->seq, -1, "hello first");
        host_stop(h);
        return send_status(fd, hdr->seq, 0, "");
    case BFH_RESPAWN: {
        if (!*hello_done) return send_status(fd, hdr->seq, -1, "hello first");
        if (len != sizeof(bfh_start))
            return send_status(fd, hdr->seq, -1, "bad respawn size");
        bfh_start start;
        memcpy(&start, body, sizeof start);
        int rc = host_respawn(h, &start, msg, sizeof msg);
        return send_status(fd, hdr->seq, rc, msg);
    }
    case BFH_MESH: {
        if (!*hello_done) return send_status(fd, hdr->seq, -1, "hello first");
        int rc = host_mesh(h, body, len, msg, sizeof msg);
        return send_status(fd, hdr->seq, rc, msg);
    }
    case BFH_INPUT:
        if (!*hello_done) return 0;
        host_input(h, body, len);
        return 0;
    case BFH_TICK: {
        if (!*hello_done) return send_status(fd, hdr->seq, -1, "hello first");
        if (len < sizeof(bfh_tick))
            return send_status(fd, hdr->seq, -1, "short tick");
        bfh_tick tick;
        memcpy(&tick, body, sizeof tick);
        size_t need = sizeof tick + (size_t)tick.hit_count * sizeof(bfh_ray_hit) +
                      (size_t)tick.box_count * sizeof(bfh_box);
        if (tick.hit_count > 64 || tick.box_count > 64 || need != len)
            return send_status(fd, hdr->seq, -1, "bad tick sizes");
        const bfh_ray_hit *hits =
            (const bfh_ray_hit *)(body + sizeof(bfh_tick));
        const bfh_box *boxes = (const bfh_box *)(hits + tick.hit_count);
        Buf frame;
        buf_init(&frame, 8192);
        host_tick(h, &tick, hits, boxes, &frame);
        int rc = send_frame(fd, hdr->seq, &frame);
        buf_free(&frame);
        return rc;
    }
    default:
        return send_status(fd, hdr->seq, -1, "unknown message type");
    }
}

static void serve_client(Host *h, int fd) {
    int one = 1;
    g_client_fd = fd;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);

    int hello_done = 0;
    while (!g_stop) {
        bfh_header hdr;
        if (read_full(fd, &hdr, sizeof hdr) < 0) break;
        if (hdr.magic != BFH_MAGIC || hdr.version != BFH_VERSION) {
            host_log(FPV_LOG_ERROR,
                     "bad message (magic %08x, version %u, want %u): the mod "
                     "and host are from different builds",
                     hdr.magic, hdr.version, BFH_VERSION);
            break;
        }
        if (hdr.size > MAX_BODY) {
            host_log(FPV_LOG_ERROR, "message too large (%u bytes)", hdr.size);
            break;
        }
        uint8_t *body = xmalloc(hdr.size ? hdr.size : 1);
        if (hdr.size && read_full(fd, body, hdr.size) < 0) {
            free(body);
            break;
        }
        int rc = dispatch(h, fd, &hdr, body, hdr.size, &hello_done);
        free(body);
        if (rc < 0) break;
    }
    if (hello_done) host_game_disconnected(h);
    g_client_fd = -1;
}

static void usage(FILE *out) {
    fprintf(out, "usage: beamng-drive-libfpv-host [--port N] [--data-dir PATH]\n");
    fprintf(out, "\n");
    fprintf(out, "  --port N        listen on 127.0.0.1:N (default %u)\n",
            BFH_PORT);
    fprintf(out, "  --data-dir PATH libfpv data folder (default "
                 "$XDG_CONFIG_HOME/libfpv)\n");
    fprintf(out, "  --no-audio      do not open an audio output (silent)\n");
}

int main(int argc, char **argv) {
    uint16_t port = BFH_PORT;
    const char *data_dir = NULL;
    int audio = 1;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            usage(stdout);
            return 0;
        } else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) {
            long v = strtol(argv[++i], NULL, 10);
            if (v < 1 || v > 65535) {
                fprintf(stderr, "bad port: %s\n", argv[i]);
                return 2;
            }
            port = (uint16_t)v;
        } else if (strcmp(argv[i], "--data-dir") == 0 && i + 1 < argc) {
            data_dir = argv[++i];
        } else if (strcmp(argv[i], "--no-audio") == 0) {
            audio = 0;
        } else {
            fprintf(stderr, "unknown argument: %s\n", argv[i]);
            usage(stderr);
            return 2;
        }
    }

    char shared[1024];
    if (!data_dir) {
        if (fpv_shared_data_dir(shared, sizeof shared) != FPV_OK ||
            !shared[0]) {
            fprintf(stderr, "no data folder; pass --data-dir\n");
            return 2;
        }
        data_dir = shared;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGPIPE, SIG_IGN);

    Host *h = host_new(data_dir, audio);
    char err[512];
    if (!host_libfpv_init(h, err, sizeof err)) {
        fprintf(stderr, "The drone's simulation can't start:\n\n%s\n", err);
        host_free(h);
        return 1;
    }

    host_log(FPV_LOG_INFO, "beamng-drive-libfpv-host %s, libfpv %s, data in %s",
             "0.1.0 (dev)", host_libfpv_version(), data_dir);

    int listen_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (listen_fd < 0) {
        perror("socket");
        host_free(h);
        return 1;
    }
    int one = 1;
    setsockopt(listen_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    if (bind(listen_fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
        fprintf(stderr, "cannot listen on 127.0.0.1:%u (already running?)\n",
                port);
        close(listen_fd);
        host_free(h);
        return 1;
    }
    if (listen(listen_fd, 1) < 0) {
        perror("listen");
        close(listen_fd);
        host_free(h);
        return 1;
    }
    g_listen_fd = listen_fd;

    host_log(FPV_LOG_INFO, "waiting for BeamNG.drive on 127.0.0.1:%u", port);
    while (!g_stop) {
        int fd = accept(listen_fd, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR) {
                if (g_stop) break;
                continue;
            }
            if (g_stop) break;
            perror("accept");
            break;
        }
        serve_client(h, fd);
        close(fd);
    }

    g_listen_fd = -1;
    close(listen_fd);
    host_free(h);
    host_log_close();
    return 0;
}
