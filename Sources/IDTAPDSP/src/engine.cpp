// engine.cpp — STUB. The IDTAPAudio worker replaces this with the real engine.
//
// The stub exists so the package builds and the Swift facade can be compiled against the ABI
// from day one. It renders silence and tracks musical time so the transport can be exercised.

#include "idtap_dsp.h"
#include <atomic>
#include <cstring>
#include <string>

struct idtap_engine {
    double sampleRate = 48000;
    int32_t maxBlock = 1024;
    std::atomic<int32_t> playing{0};
    std::atomic<double> musicalTime{0};
    double speed = 1.0;
    float peak = 0;
};

extern "C" {

idtap_engine* idtap_engine_create(double sample_rate, int32_t max_block_frames) {
    auto* e = new idtap_engine();
    e->sampleRate = sample_rate;
    e->maxBlock = max_block_frames;
    return e;
}
void idtap_engine_destroy(idtap_engine* e) { delete e; }
void idtap_engine_set_score(idtap_engine*, const idtap_score*) {}

int32_t idtap_engine_recording_push(idtap_engine*, const float*, int32_t frame_count, int64_t) { return frame_count; }
int32_t idtap_engine_recording_writable(const idtap_engine*) { return 1 << 16; }
int64_t idtap_engine_recording_wanted_position(const idtap_engine*) { return -1; }
void idtap_engine_recording_set_length(idtap_engine*, int64_t) {}
void idtap_engine_recording_clear(idtap_engine*) {}

void idtap_engine_play(idtap_engine* e) { e->playing.store(1); }
void idtap_engine_pause(idtap_engine* e) { e->playing.store(0); }
void idtap_engine_seek(idtap_engine* e, double s) { e->musicalTime.store(s); }
void idtap_engine_set_speed(idtap_engine* e, double r) { e->speed = r; }
void idtap_engine_set_transposition(idtap_engine*, double) {}
void idtap_engine_set_loop(idtap_engine*, int32_t, double, double) {}
int32_t idtap_engine_is_playing(const idtap_engine* e) { return e->playing.load(); }
double idtap_engine_musical_time(const idtap_engine* e) { return e->musicalTime.load(); }

void idtap_engine_set_track_gain(idtap_engine*, int32_t, int32_t, float) {}
void idtap_engine_set_chikari_gain(idtap_engine*, int32_t, float) {}
void idtap_engine_set_recording_gain(idtap_engine*, float) {}
void idtap_engine_set_metronome_enabled(idtap_engine*, int32_t) {}
void idtap_engine_set_metronome_gain(idtap_engine*, float) {}
void idtap_engine_set_tuning_gain(idtap_engine*, int32_t, float) {}
void idtap_engine_set_master_gain(idtap_engine*, float) {}
void idtap_engine_audition(idtap_engine*, int32_t, double, double) {}

void idtap_engine_render(idtap_engine* e, float* l, float* r, int32_t n) {
    std::memset(l, 0, sizeof(float) * n);
    std::memset(r, 0, sizeof(float) * n);
    if (e->playing.load()) {
        e->musicalTime.store(e->musicalTime.load() + (double)n / e->sampleRate * e->speed);
    }
    e->peak = 0;
}
float idtap_engine_peak_level(const idtap_engine* e) { return e->peak; }

int32_t idtap_vowel_index(const char* v) {
    static const char* vowels[] = {"a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"};
    for (int32_t i = 0; i < 11; ++i) if (std::strcmp(v, vowels[i]) == 0) return i;
    return -1;
}
int32_t idtap_dsp_abi_version(void) { return IDTAP_DSP_ABI_VERSION; }

} // extern "C"
