/* The Zerkit audio core's C interface: all the Swift app sees of it.
 *
 * Threads:
 *   zk_core_render  - the audio thread only. Never locks, allocates or waits.
 *   zk_core_send    - any other thread (UI, MIDI callbacks...). Senders take turns on a lock
 *                     among themselves; the audio thread never touches it.
 *   zk_core_poll    - one thread only (the UI's display loop).
 *
 * Commands are applied at the start of the next render block, in the order they were sent. */
#ifndef ZERKIT_H
#define ZERKIT_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ZkCore ZkCore;

/* ---- commands: app -> audio ---------------------------------------------------------------- */

typedef enum {
  ZK_CMD_NOTE_ON = 1,  /* track, note, value = velocity 0-1 */
  ZK_CMD_NOTE_OFF,     /* track, note */
  ZK_CMD_ALL_OFF,      /* release every sounding note */
  ZK_CMD_MASTER_GAIN,  /* value = linear gain */
} ZkCommandType;

typedef struct {
  uint32_t type;  /* ZkCommandType */
  int32_t track;
  int32_t note;
  float value;
} ZkCommand;

/* ---- events: audio -> app ------------------------------------------------------------------ */

typedef enum {
  ZK_EVT_CLOCK = 1, /* about every 10ms: frame = frames rendered so far, peaks over that window */
} ZkEventType;

typedef struct {
  uint32_t type;  /* ZkEventType */
  uint32_t dropped; /* events lost since the last one because nobody was polling */
  uint64_t frame;
  float peak_l;
  float peak_r;
} ZkEvent;

/* ---- the core ------------------------------------------------------------------------------ */

/* A core at the output device's sample rate. NULL if the rate is out of range (8k-384k). */
ZkCore* zk_core_create(double sample_rate);
void zk_core_destroy(ZkCore* core);

double zk_core_sample_rate(const ZkCore* core);

/* Queue a command. False if the queue is full (the command is dropped). */
bool zk_core_send(ZkCore* core, const ZkCommand* command);

/* Fill `frames` samples of stereo output (two separate channel buffers, as Core Audio gives them). */
void zk_core_render(ZkCore* core, float* left, float* right, int32_t frames);

/* Take the next event, if any. */
bool zk_core_poll(ZkCore* core, ZkEvent* event);

#ifdef __cplusplus
}
#endif

#endif /* ZERKIT_H */
