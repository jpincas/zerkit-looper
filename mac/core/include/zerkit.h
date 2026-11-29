/* The Zerkit audio core's C interface: all the Swift app sees of it.
 *
 * Threads:
 *   zk_core_render  - the audio thread only. Never locks, allocates or waits.
 *   zk_core_send    - any other thread (UI, MIDI callbacks...). Senders take turns on a lock
 *                     among themselves; the audio thread never touches it.
 *   zk_core_poll    - one thread only (the UI's display loop).
 *   zk_samples_*, zk_plugin_* - any non-audio thread.
 *
 * Commands are applied at the start of the next render block, in the order they were sent;
 * timed ones (notes from the loops, clips, clicks) then play at their exact frame.
 *
 * Time: the core counts frames rendered since it was created. zk_core_clock gives the latest
 * block's first frame and the host time it was rendered at, from which the app works out "now"
 * on the same clock and schedules ahead of it. */
#ifndef ZERKIT_H
#define ZERKIT_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ZkCore ZkCore;
typedef struct ZkSamples ZkSamples; /* audio for a sampled instrument, a kit or a recorded clip */
typedef struct ZkPlugin ZkPlugin;   /* a built-in instrument (plugin), one per track that uses it */

#define ZK_TRACKS 8

/* ---- sample sets ------------------------------------------------------------------------------
 * Zones of audio, each covering a key range and a velocity range. A sampled instrument plays the
 * zone covering a note (re-pitched from its root); a kit gives each note its own zone, played
 * as it is; a clip is one zone. Immutable once handed to the core. */

ZkSamples* zk_samples_create(int32_t zone_count);
/* Copies the audio in. right = NULL for mono. False if the index or audio is bad. */
bool zk_samples_set_zone(ZkSamples* s, int32_t index, const float* left, const float* right, int64_t frames,
                         double sample_rate, int32_t root, int32_t lo, int32_t hi, int32_t vel_lo, int32_t vel_hi);
int64_t zk_samples_frames(const ZkSamples* s, int32_t zone);
/* Only for sets the core never had, or once it has given one back (ZK_EVT_RETIRED). */
void zk_samples_destroy(ZkSamples* s);

/* ---- plugins ----------------------------------------------------------------------------------- */

typedef enum {
  ZK_PLUGIN_SYNTH = 1, /* the subtractive synth */
} ZkPluginKind;

/* The synth's parameters: column c (0-7: saw, square, sine, noise, filter, fenv, amp, lfo) has
 * c*5 + 0 on (0/1), +1 main, +2..4 its three controls, all 0-1; then: */
enum {
  ZK_SYNTH_MODE = 40,     /* 0 poly, 1 mono, 2 legato */
  ZK_SYNTH_GLIDE = 41,
  ZK_SYNTH_VELOCITY = 42,
  ZK_SYNTH_VOLUME = 43,
  ZK_SYNTH_PARAMS = 44,
};

ZkPlugin* zk_plugin_create(int32_t kind, double sample_rate);
/* Only once no core can be using it (the app keeps its plugins for as long as the core). */
void zk_plugin_destroy(ZkPlugin* p);

/* ---- commands: app -> audio --------------------------------------------------------------------- */

typedef enum {
  ZK_INST_NONE = 0, /* silent (a MIDI track: its notes go out over MIDI) */
  ZK_INST_SAMPLER,  /* ptr = ZkSamples; value = release in seconds */
  ZK_INST_KIT,      /* ptr = ZkSamples, zones by note, one-shot */
  ZK_INST_PLUGIN,   /* ptr = ZkPlugin */
  ZK_INST_AUDIO,    /* plays its clips; skips the master stage */
} ZkInstrumentKind;

typedef enum {
  ZK_CMD_NOTE_ON = 1,       /* live: track, note, value = velocity 0-127 */
  ZK_CMD_NOTE_OFF,          /* live: track, note */
  ZK_CMD_PLAY_NOTE,         /* from a loop: track, note, value = velocity, frame = on, frame2 = off */
  ZK_CMD_PLAY_CLIP,         /* track, ptr = ZkSamples (zone 0), frame = start, frame2 = offset into it */
  ZK_CMD_CLICK,             /* frame, a = 1 for the bar's first beat */
  ZK_CMD_CANCEL_SCHEDULED,  /* stop everything timed (notes, clips, clicks), live notes stay */
  ZK_CMD_ALL_OFF,           /* release every live note */
  ZK_CMD_SET_INSTRUMENT,    /* track, a = ZkInstrumentKind, ptr, value (see the kinds) */
  ZK_CMD_TRACK_GAIN,        /* track, value = linear gain (volume, mute and solo worked out) */
  ZK_CMD_TRACK_PAN,         /* track, value = -1 left .. 1 right */
  ZK_CMD_PLUGIN_PARAM,      /* ptr = ZkPlugin, a = index, value */
  ZK_CMD_FX_PARAM,          /* track, a = index (pedal p: p*5 + 0 on, 1 mix, 2..4 controls; 40 = all on), value */
  ZK_CMD_TEMPO,             /* value = bpm (synced LFOs and delays) */
  ZK_CMD_CLICK_LEVEL,       /* value = 0-1 */
  ZK_CMD_MASTER_FILTER,     /* value = 0-1, 0.5 open */
  ZK_CMD_MASTER_GAIN,       /* value = linear gain */
  ZK_CMD_RETIRE_SAMPLES,    /* ptr = ZkSamples: stop using it, then ZK_EVT_RETIRED gives it back */
  ZK_CMD_SAMPLER_RELEASE,   /* track, value = a sampled instrument's release in seconds (new notes) */
} ZkCommandType;

typedef struct {
  uint32_t type; /* ZkCommandType */
  int32_t track;
  int32_t note;
  int32_t a;
  float value;
  float value2;
  uint64_t frame;
  uint64_t frame2;
  void* ptr;
} ZkCommand;

/* ---- events: audio -> app ----------------------------------------------------------------------- */

typedef enum {
  ZK_EVT_CLOCK = 1, /* about every 10ms: frame = frames rendered so far, peaks over that window */
  ZK_EVT_RETIRED,   /* ptr = a ZkSamples the core has let go of: free to destroy */
} ZkEventType;

typedef struct {
  uint32_t type;    /* ZkEventType */
  uint32_t dropped; /* events lost since the last one because nobody was polling */
  uint64_t frame;
  float peak_l;
  float peak_r;
  float track_peak[ZK_TRACKS];
  void* ptr;
} ZkEvent;

/* ---- the core ----------------------------------------------------------------------------------- */

/* A core at the output device's sample rate. NULL if the rate is out of range (8k-384k). */
ZkCore* zk_core_create(double sample_rate);
void zk_core_destroy(ZkCore* core);

double zk_core_sample_rate(const ZkCore* core);

/* Queue a command. False if the queue is full (the command is dropped). */
bool zk_core_send(ZkCore* core, const ZkCommand* command);

/* Fill `frames` samples of stereo output (two separate channel buffers, as Core Audio gives them).
 * host_seconds: when this block will be heard, on the app's clock (or anything monotonic). */
void zk_core_render(ZkCore* core, float* left, float* right, int32_t frames, double host_seconds);

/* The latest block's first frame and its host time, read consistently. */
void zk_core_clock(const ZkCore* core, uint64_t* frame, double* host_seconds);

/* Take the next event, if any. */
bool zk_core_poll(ZkCore* core, ZkEvent* event);

/* ---- audio input history --------------------------------------------------------------------
 * An input's rolling history: the input's audio thread writes every frame it captures, stamped
 * with the host time of each block; the app cuts takes out of it afterwards. One writer (the
 * input's audio thread), readers on one other thread. Frames are counted from 0. */

typedef struct ZkCapture ZkCapture;

ZkCapture* zk_capture_create(double sample_rate, double seconds);
void zk_capture_destroy(ZkCapture* c);
double zk_capture_sample_rate(const ZkCapture* c);
/* Audio thread: n frames (right = NULL for mono), the first captured at host_seconds. */
void zk_capture_write(ZkCapture* c, const float* left, const float* right, int32_t n, double host_seconds);
int64_t zk_capture_written(const ZkCapture* c);
double zk_capture_time_of(const ZkCapture* c, int64_t frame);
int64_t zk_capture_frame_at(const ZkCapture* c, double host_seconds);
/* Frames [from, from + n) into left and right (either may be NULL): how many were there. */
int64_t zk_capture_read(const ZkCapture* c, int64_t from, int64_t n, float* left, float* right);
/* The first frame at or after `from` at or above `threshold` (either channel), or -1. */
int64_t zk_capture_find(const ZkCapture* c, int64_t from, float threshold);

#ifdef __cplusplus
}
#endif

#endif /* ZERKIT_H */
