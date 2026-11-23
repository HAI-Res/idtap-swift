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

// A consonant gesture on a sung syllable (vocal tracks). `kind` 0 = none. Times are seconds.
typedef enum idtap_consonant_kind {
    IDTAP_CONSONANT_NONE = 0,
    IDTAP_CONSONANT_STOP = 1,          // closure, burst, then `vot` of aspiration
    IDTAP_CONSONANT_NASAL = 2,         // voiced murmur
    IDTAP_CONSONANT_FRICATIVE = 3,     // noise through the place filter for `hold`
    IDTAP_CONSONANT_APPROXIMANT = 4,   // voiced, formants held at the locus
    IDTAP_CONSONANT_AFFRICATE = 5,     // closure, then frication, then `vot`
    IDTAP_CONSONANT_ASPIRATE = 6,      // h: aspiration through the vowel's own formants
    IDTAP_CONSONANT_TAP = 7            // a short dip in voicing at the locus
} idtap_consonant_kind;

typedef struct idtap_consonant {
    int32_t kind;
    int32_t voiced;
    float locus[3];       // F1..F3 the vowel's formants start from (onset) or end on (coda), Hz
    float noise_hz;       // centre of the burst / frication noise
    float noise_bw;
    float noise_gain;     // 1 = a full sibilant
    float hold;           // closure, murmur or frication length
    float vot;            // aspiration after the release
    float transition;     // locus -> vowel
} idtap_consonant;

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
    int32_t vowel;              // -1 = neutral
    int32_t from_silence;
    int32_t to_silence;
    int32_t trajectory_id;
    // Vocal only. `formants`: F1,F2,F3 (Hz) at `formant_count` uniformly spaced points across the
    // segment, replacing the vowel table's frequencies (its bandwidths stay); NULL = the table.
    const float* formants;
    int32_t formant_count;
    idtap_consonant onset;      // sung at the start of the syllable
    idtap_consonant coda;       // sung into the end of the syllable
    // A syllable may run over several segments: how much of it lies before this segment's start
    // and after its end (seconds). Every segment of the syllable carries its onset and coda.
    float syllable_before;
    float syllable_after;
    // Singers close for a consonant before the syllable's note starts. When the note before is
    // sung too (legato), the syllable's `onset` begins inside it: that earlier segment carries the
    // consonant as `next_onset`, and this one says `onset_anticipated` so it picks the gesture up
    // where the other left it.
    int32_t onset_anticipated;
    idtap_consonant next_onset;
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
    const idtap_string* strings;     // [0] main, [1] second/jor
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
// The vocal voice of a track, as a voice preset from the two-pass Klatt predictor
// (autotranscribe-synth-loss atsl.preset): open phase (0.7 neutral), spectral tilt in dB at
// 3 kHz (0 = off), tract scale (×F1–F6, 1 neutral), bandwidth scale (×B1–B3, 1 neutral).
// Ignored (the track keeps its voice) if any parameter is NaN or infinite.
void idtap_engine_set_voice(idtap_engine* e, int32_t track, float open_phase, float tilt_db,
                            float tract_scale, float bandwidth_scale);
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
// of the transport. Used for hover / selection sonification and the tuning panel.
void idtap_engine_audition(idtap_engine* e, int32_t instrument, double frequency_hz, double duration);

// ---- Render ----------------------------------------------------------------------------------
// Audio thread. Writes `frame_count` frames of non-interleaved stereo (out_left/out_right).
// Never allocates, never blocks.
void idtap_engine_render(idtap_engine* e, float* out_left, float* out_right, int32_t frame_count);

// Peak level of the last rendered block, linear, for meters.
float idtap_engine_peak_level(const idtap_engine* e);

// ---- Vowel table -----------------------------------------------------------------------------
// The engine owns the Klatt vowel formant table (ported from Synths.vue vowelParams). Core maps
// the transcription's vowel string (a, ā, i, ī, u, ū, ē, ai, ō, au, _) to an index via this.
int32_t idtap_vowel_index(const char* vowel_utf8);   // -1 if unknown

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
#define IDTAP_DSP_ABI_VERSION 1

#ifdef __cplusplus
}
#endif

#endif // IDTAP_DSP_H
