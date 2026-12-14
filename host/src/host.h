#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "bfh.h"
#include "util.h"

typedef struct Host Host;

Host *host_new(const char *data_dir, int audio);
void host_free(Host *h);

bool host_libfpv_init(Host *h, char *err, size_t err_len);

void host_game_connected(Host *h, const char *user_dir);
void host_game_disconnected(Host *h);

int host_start(Host *h, const bfh_start *start, char *msg, size_t msg_len);
void host_stop(Host *h);
int host_respawn(Host *h, const bfh_start *start, char *msg, size_t msg_len);
int host_mesh(Host *h, const uint8_t *body, size_t len, char *msg, size_t msg_len);
void host_input(Host *h, const uint8_t *body, size_t len);

/* Handles one BFH_TICK and appends the BFH_FRAME body (fixed frame followed
 * by draw lists) to out. out is reset first. */
void host_tick(Host *h, const bfh_tick *tick, const bfh_ray_hit *hits,
               const bfh_box *boxes, Buf *out);

const char *host_libfpv_version(void);
