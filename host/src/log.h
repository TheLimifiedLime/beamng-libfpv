#pragma once

#include <stdarg.h>

#include "libfpv.h"

void host_log_init(const char *data_dir);
void host_log_close(void);
void host_log(fpv_log_level level, const char *fmt, ...)
    __attribute__((format(printf, 2, 3)));
void host_log_v(fpv_log_level level, const char *fmt, va_list ap);

/* The same callback shape libfpv wants. */
void host_log_cb(void *user, fpv_log_level level, const char *message);
