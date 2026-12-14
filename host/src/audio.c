#include "audio.h"

#include <alsa/asoundlib.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "libfpv.h"
#include "log.h"

#define AUDIO_RATE 44100
#define AUDIO_CHANNELS 2
#define AUDIO_FRAMES 512
/* 40 ms of latency: the motor note and the impact thuds come fast enough
 * without risking an underrun on a busy desktop. */
#define AUDIO_LATENCY_US 40000

struct Audio {
    snd_pcm_t *pcm;
    pthread_t thread;
    int thread_started;
    volatile int running;
};

static void *audio_thread(void *user) {
    Audio *a = user;
    float mix[AUDIO_FRAMES * AUDIO_CHANNELS];
    int16_t pcm[AUDIO_FRAMES * AUDIO_CHANNELS];
    int lost_logged = 0;

    memset(pcm, 0, sizeof pcm);
    while (a->running) {
        uint32_t frames = fpv_audio_read(mix, AUDIO_FRAMES);
        if (frames > AUDIO_FRAMES) frames = AUDIO_FRAMES;
        if (frames == 0) {
            /* libfpv always fills the buffer; be safe against a busy loop. */
            struct timespec ts = {0, 10 * 1000 * 1000};
            nanosleep(&ts, NULL);
            continue;
        }
        for (uint32_t i = 0; i < frames * AUDIO_CHANNELS; i++) {
            float v = mix[i];
            if (v > 1.0f) v = 1.0f;
            else if (v < -1.0f) v = -1.0f;
            pcm[i] = (int16_t)lrintf(v * 32767.0f);
        }
        snd_pcm_sframes_t wrote = snd_pcm_writei(a->pcm, pcm, frames);
        if (wrote < 0) {
            /* An underrun, a suspend or the sink going away under us (EIO,
             * e.g. another client took the device) all recover by preparing
             * the stream. Keep trying: a headphone change or a sink switch
             * should not end the flight's audio. */
            if (snd_pcm_prepare(a->pcm) < 0) {
                if (!lost_logged) {
                    host_log(FPV_LOG_WARN, "audio output lost (%s); retrying",
                             snd_strerror((int)wrote));
                    lost_logged = 1;
                }
                struct timespec ts = {0, 100 * 1000 * 1000};
                nanosleep(&ts, NULL);
            } else if (lost_logged) {
                host_log(FPV_LOG_INFO, "audio output back");
                lost_logged = 0;
            }
        }
    }
    return NULL;
}

Audio *audio_new(void) { return calloc(1, sizeof(Audio)); }

void audio_start(Audio *a) {
    if (!a || a->thread_started) return;

    snd_pcm_t *pcm = NULL;
    int rc = snd_pcm_open(&pcm, "default", SND_PCM_STREAM_PLAYBACK, 0);
    if (rc < 0) {
        host_log(FPV_LOG_WARN, "no audio output (%s); flying without sound",
                 snd_strerror(rc));
        return;
    }
    rc = snd_pcm_set_params(pcm, SND_PCM_FORMAT_S16_LE,
                            SND_PCM_ACCESS_RW_INTERLEAVED, AUDIO_CHANNELS,
                            AUDIO_RATE, 1, AUDIO_LATENCY_US);
    if (rc < 0) {
        host_log(FPV_LOG_WARN, "audio output rejected %d Hz stereo (%s)",
                 AUDIO_RATE, snd_strerror(rc));
        snd_pcm_close(pcm);
        return;
    }
    if (fpv_audio_configure(AUDIO_RATE, AUDIO_CHANNELS) != FPV_OK) {
        host_log(FPV_LOG_WARN, "audio engine: %s", fpv_last_error());
        snd_pcm_close(pcm);
        return;
    }

    a->pcm = pcm;
    a->running = 1;
    if (pthread_create(&a->thread, NULL, audio_thread, a) != 0) {
        a->running = 0;
        a->pcm = NULL;
        snd_pcm_close(pcm);
        host_log(FPV_LOG_WARN, "audio thread did not start");
        return;
    }
    a->thread_started = 1;
    host_log(FPV_LOG_INFO, "audio out: %d Hz stereo on \"default\"", AUDIO_RATE);
}

void audio_stop(Audio *a) {
    if (!a || !a->thread_started) return;
    a->running = 0;
    /* Unblock a write that the device is not draining, then wait for the
     * thread to leave fpv_audio_read before the caller deletes the drone. */
    snd_pcm_drop(a->pcm);
    pthread_join(a->thread, NULL);
    a->thread_started = 0;
    snd_pcm_close(a->pcm);
    a->pcm = NULL;
}

void audio_free(Audio *a) {
    if (!a) return;
    audio_stop(a);
    free(a);
}
