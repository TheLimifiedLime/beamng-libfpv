#pragma once

/* libfpv synthesises the drone's sound (motors, Betaflight's beeps, wind) in
 * the library; nothing about it goes over the socket. The host only has to
 * pull fpv_audio_read and play it. */

typedef struct Audio Audio;

/* NULL when the user passed --no-audio; every call below takes NULL. */
Audio *audio_new(void);
void audio_free(Audio *a);

/* Open the output and start the thread that pulls fpv_audio_read. A missing
 * or unusable device is logged once and leaves the host silent; it is never
 * an error. */
void audio_start(Audio *a);

/* Stop and join. Call before fpv_drone_delete: the thread reads the drone. */
void audio_stop(Audio *a);
