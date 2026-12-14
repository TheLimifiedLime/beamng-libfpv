#include "log.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "util.h"

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static FILE *g_file;

void host_log_init(const char *data_dir) {
    if (!data_dir || !*data_dir) return;
    if (mkdir_p(data_dir) < 0) return;
    char *path = path_join(data_dir, "beamng-drive-libfpv-host.log");
    g_file = fopen(path, "a");
    free(path);
}

void host_log_close(void) {
    pthread_mutex_lock(&g_lock);
    if (g_file) {
        fclose(g_file);
        g_file = NULL;
    }
    pthread_mutex_unlock(&g_lock);
}

void host_log_v(fpv_log_level level, const char *fmt, va_list ap) {
    static const char *const names[] = {"debug", "info", "warn", "error"};
    int idx = (int)level;
    if (idx < 0 || idx > 3) idx = 1;

    char message[4096];
    vsnprintf(message, sizeof message, fmt, ap);

    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm;
    localtime_r(&ts.tv_sec, &tm);

    pthread_mutex_lock(&g_lock);
    fprintf(stderr, "%02d:%02d:%02d.%03ld %-5s %s\n", tm.tm_hour, tm.tm_min,
            tm.tm_sec, ts.tv_nsec / 1000000, names[idx], message);
    if (g_file) {
        fprintf(g_file, "%04d-%02d-%02d %02d:%02d:%02d.%03ld %-5s %s\n",
                tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour,
                tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000, names[idx],
                message);
        fflush(g_file);
    }
    pthread_mutex_unlock(&g_lock);
}

void host_log(fpv_log_level level, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    host_log_v(level, fmt, ap);
    va_end(ap);
}

void host_log_cb(void *user, fpv_log_level level, const char *message) {
    (void)user;
    host_log(level, "libfpv: %s", message);
}
