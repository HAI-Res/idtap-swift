// idtap_dsp.h — C ABI for the IDTAP real-time engine.
//
// The engine is C++ inside; this header is plain C so Swift, WebAssembly and Python bindings
// all see the same surface without C++ interop. Everything the engine needs is passed in as
// plain structs and arrays. The engine COPIES the score on set; callers may free their arrays
// afterwards.
//
// Threading: idtap_engine_render is called on the audio thread. Every other function is called
// from one control thread. Control calls must not block the audio thread: implementations use
// lock-free queues and atomic swaps (see src/engine.cpp). idtap_engine_set_score allocates on
// the control thread and hands the audio thread a pointer; the previous score is released on
// the control thread on the next control call.
//
// Owner: the IDTAPAudio worker. Keep the Swift facade (Sources/IDTAPAudio/AudioEngine.swift) in
// step with this header.

#ifndef IDTAP_DSP_H
#define IDTAP_DSP_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct idtap_engine idtap_engine;

// ---- Score (mirrors IDTAPScore/Score.swift) ------------------------------------------------

typedef enum idtap_instrument {
    IDTAP_INSTRUMENT_SITAR = 0,
    IDTAP_INSTRUMENT_SARANGI = 1,
    IDTAP_INSTRUMENT_VOCAL_MALE = 2,
    IDTAP_INSTRUMENT_VOCAL_FEMALE = 3
} idtap_instrument;

typedef enum idtap_articulation_kind {
    IDTAP_ART_PLUCK = 0,
    IDTAP_ART_HAMMER_ON = 1,
    IDTAP_ART_HAMMER_OFF = 2,
    IDTAP_ART_SLIDE = 3,
    IDTAP_ART_DAMPEN = 4,
    IDTAP_ART_CONSONANT = 5
} idtap_articulation_kind;

typedef struct idtap_articulation {
    double time;          // absolute musical seconds
    int32_t kind;         // idtap_articulation_kind
    float amplitude;      // 0..1
} idtap_articulation;

typedef struct idtap_segment {
    double start;
    double duration;
    int32_t silent;
    const float* log_freq;      // uniformly spaced log2(Hz) control points; NULL when silent
    int32_t log_freq_count;
    const float* gain;          // optional uniform gain points, NULL = unity
    int32_t gain_count;
    const idtap_articulation* articulations;
    int32_t articulation_count;
    int32_t from_silence;
    int32_t to_silence;
    int32_t trajectory_id;
} idtap_segment;

typedef struct idtap_string {
    const idtap_segment* segments;   // sorted by start
    int32_t segment_count;
} idtap_string;

typedef struct idtap_chikari_strum {
    double time;
    uint8_t string_mask;
    double strum_delay;
    float amplitude;
} idtap_chikari_strum;

typedef struct idtap_chikari {
    double frequencies[4];
    int32_t frequency_count;
    const idtap_chikari_strum* strums;
    int32_t strum_count;
} idtap_chikari;

typedef struct idtap_track {
    int32_t instrument;              // idtap_instrument
    const idtap_string* strings;     // [0] main, [1] second/jor. A vocal track's segments are not
                                     // played: its voice arrives through idtap_engine_vocal_push.
    int32_t string_count;
    const idtap_chikari* chikari;    // NULL if none
} idtap_track;

typedef struct idtap_meter_pulse {
    double time;
    int32_t is_vibhag;
} idtap_meter_pulse;

typedef struct idtap_score {
    double duration;
    const idtap_track* tracks;
    int32_t track_count;
    const idtap_meter_pulse* meter_pulses;   // sorted
    int32_t meter_pulse_count;
    const double* tuning_hz;                 // one per sargam degree
    int32_t tuning_count;
} idtap_score;

// ---- Lifecycle -------------------------------------------------------------------------------

float idtap_vocal_trim(void);
idtap_engine* idtap_engine_create(double sample_rate, int32_t max_block_frames);
void idtap_engine_destroy(idtap_engine* e);

// Replace the score. Copies. Safe to call while playing; takes effect at the next block.
void idtap_engine_set_score(idtap_engine* e, const idtap_score* score);

// ---- Recording (the audio file being transcribed) -------------------------------------------
// The Swift side does file decoding (AVAudioFile) and feeds PCM through a ring buffer so the
// engine never touches the filesystem. Frames are interleaved stereo float at the engine's
// sample rate. `position_frames` is the musical-time position of the first frame pushed, so
// the engine can validate continuity after seeks.
int32_t idtap_engine_recording_push(idtap_engine* e, const float* interleaved_stereo,
                                    int32_t frame_count, int64_t position_frames);
// How many frames the engine can accept right now (ring free space).
int32_t idtap_engine_recording_writable(const idtap_engine* e);
// The engine wants data from here (musical-time frames), e.g. after a seek. -1 = none needed.
// Consumed on read. The engine publishes a position at every jump of its read position — a
// seek, a loop wrap, a switch between the stretched and the plain path — and after
// `recording_set_length`, which is how a freshly loaded recording learns where to start.
int64_t idtap_engine_recording_wanted_position(const idtap_engine* e);
// Declares a (new) recording behind the ring. Whatever the ring still holds from the previous
// one is dropped at the next render, and the transport position is then published as wanted.
void idtap_engine_recording_set_length(idtap_engine* e, int64_t total_frames);
void idtap_engine_recording_clear(idtap_engine* e);

// ---- Transport -------------------------------------------------------------------------------

void idtap_engine_play(idtap_engine* e);
void idtap_engine_pause(idtap_engine* e);
void idtap_engine_seek(idtap_engine* e, double musical_seconds);
void idtap_engine_set_speed(idtap_engine* e, double ratio);           // 0.25 .. 2.0
void idtap_engine_set_transposition(idtap_engine* e, double cents);   // synths AND recording
void idtap_engine_set_loop(idtap_engine* e, int32_t enabled, double start, double end);

int32_t idtap_engine_is_playing(const idtap_engine* e);
double idtap_engine_musical_time(const idtap_engine* e);              // atomic read, any thread

// ---- Mix -------------------------------------------------------------------------------------
// string_index -1 addresses the whole track. Gains are linear 0..1 (may exceed 1).
void idtap_engine_set_track_gain(idtap_engine* e, int32_t track, int32_t string_index, float gain);
void idtap_engine_set_chikari_gain(idtap_engine* e, int32_t track, float gain);
void idtap_engine_set_recording_gain(idtap_engine* e, float gain);
// Pan, -1 (left) .. 0 .. 1 (right): the far side is turned down, the centre is unity.
void idtap_engine_set_track_pan(idtap_engine* e, int32_t track, float pan);
void idtap_engine_set_recording_pan(idtap_engine* e, float pan);
// Channel meters: the highest peak (linear, before the master gain) of each track and of the
// recording since the last call, then cleared. Any thread; `tracks` holds `track_count` floats.
void idtap_engine_take_peaks(idtap_engine* e, float* tracks, int32_t track_count, float* recording);
void idtap_engine_set_metronome_enabled(idtap_engine* e, int32_t enabled);
void idtap_engine_set_metronome_gain(idtap_engine* e, float gain);
void idtap_engine_set_tuning_gain(idtap_engine* e, int32_t degree, float gain);
void idtap_engine_set_master_gain(idtap_engine* e, float gain);

// Audition: play one pitch on one instrument's spare voice for `duration` seconds, independent
// of the transport. Used for hover / selection sonification and the tuning panel. Sitar and sarangi
// only: a vocal audition is rendered by the caller and played with idtap_engine_audition_pcm.
void idtap_engine_audition(idtap_engine* e, int32_t instrument, double frequency_hz, double duration);
// Plays `frame_count` mono frames (engine sample rate) once, from now, independent of the transport,
// through the vocal trim. Copies. Replaces an audition still sounding.
void idtap_engine_audition_pcm(idtap_engine* e, const float* mono, int32_t frame_count);

// ---- Vocal tracks ----------------------------------------------------------------------------
// The vocal voice is IDTAP's Klatt voice (HAI-Res/idtap-klatt), a library outside this engine. The
// caller renders each vocal track ahead of the playhead on a thread of its own, at the transport's
// speed and transposition, and pushes the samples here; the engine mixes them in time.
//
// Playback is a sequence of stretches. A stretch starts when the transport jumps or changes rate (a
// seek, a speed or transposition change, a loop set or cleared, idtap_engine_vocal_restart): that is
// a new `generation`, with `pass` 0. Each wrap of the loop starts the next `pass` of the same
// generation, at the loop's start; the caller knows the loop, so it renders the next pass before
// the wrap happens. Frames are pushed with their generation, pass and position (output frames from
// the first frame of that pass); the engine plays the ones for where it is and drops the rest.
typedef struct idtap_vocal_state {
    uint32_t generation;
    uint32_t serial;        // the value given to the last idtap_engine_vocal_restart (0 before any)
    double start;           // musical seconds where pass 0 of this generation starts
    double speed;           // musical seconds per output second
    double ratio;           // transposition, a frequency ratio
    int32_t loop_enabled;
    double loop_start;      // musical seconds
    double loop_end;
} idtap_vocal_state;
// A consistent copy of the current state. Any thread.
void idtap_engine_vocal_state(const idtap_engine* e, idtap_vocal_state* out);
// Starts a new generation at the playhead, tagged `serial`: the caller has new material for the
// vocal tracks (an edit, a voice preset, a new piece) and whatever was pushed before is stale.
// A track that is sounding goes on playing what it has until the new material is far enough ahead,
// then crossfades.
void idtap_engine_vocal_restart(idtap_engine* e, uint32_t serial);
// The same, but nothing pushed before is played: a sounding track fades out over a few milliseconds
// and is silent until the new material arrives. For a new piece, whose voice must not be sung over
// by the old one's.
void idtap_engine_vocal_reset(idtap_engine* e, uint32_t serial);
// Frames the writer may still push for `generation` on this track: the free room, less what keeps
// one generation from filling the ring (a new one has to fit beside the one still playing).
int32_t idtap_engine_vocal_writable(const idtap_engine* e, int32_t track, uint32_t generation);
// Mono frames at the engine's sample rate. Returns the frames accepted.
int32_t idtap_engine_vocal_push(idtap_engine* e, int32_t track, const float* mono, int32_t frame_count,
                                uint32_t generation, uint32_t pass, int64_t position_frames);

// ---- Render ----------------------------------------------------------------------------------
// Audio thread. Writes `frame_count` frames of non-interleaved stereo (out_left/out_right).
// Never allocates, never blocks.
void idtap_engine_render(idtap_engine* e, float* out_left, float* out_right, int32_t frame_count);

// Applies the control calls made so far (seek, play, loop, restart…) without rendering, so that
// idtap_engine_vocal_state already reflects them. For an offline render loop, which has no audio
// thread: call it, feed the vocal rings, then render. Never call it while a device is rendering.
void idtap_engine_process_commands(idtap_engine* e);

// Peak level of the last rendered block, linear, for meters.
float idtap_engine_peak_level(const idtap_engine* e);

// ---- Debug --------------------------------------------------------------------------------
// Counts allocation activity on the calling thread between the two calls, so a test can assert
// that idtap_engine_render never allocates. Returns -1 where the platform has no hook. Not for
// production use: while a watch is open every malloc in the process takes an extra branch.
void idtap_debug_alloc_watch_begin(void);
int64_t idtap_debug_alloc_watch_end(void);
// Renders `blocks` blocks in a C loop and returns the engine's allocation count, with the hook's
// own constant overhead already subtracted. The loop is here because a Swift for-loop in a debug
// build allocates twice an iteration on its own.
int64_t idtap_debug_render_blocks(idtap_engine* e, float* left, float* right,
                                  int32_t frames, int32_t blocks);

// Version, for the Swift side to assert against.
int32_t idtap_dsp_abi_version(void);
#define IDTAP_DSP_ABI_VERSION 2

#ifdef __cplusplus
}
#endif

#endif // IDTAP_DSP_H
