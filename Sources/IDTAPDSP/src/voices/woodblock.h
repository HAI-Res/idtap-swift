// woodblock.h — the metronome click.
//
// src/synths/woodblock.ts: two sines at f and 2.7 f (deliberately inharmonic) through one
// envelope — 1 ms linear attack, then an exponential decay to 0.0001 by 120 ms — with a 15 ms
// burst of noise frequency-modulating the upper sine (0 → 60 Hz depth in 1 ms, exponential back
// to 0.01) to give the attack its knock. The web app's vibhag click is 600 Hz at 0.6, the matra
// click 900 Hz at 0.4.

#ifndef IDTAP_VOICE_WOODBLOCK_H
#define IDTAP_VOICE_WOODBLOCK_H

#include "../dsp_util.h"

namespace idtap {

struct WoodblockHit {
    bool active = false;
    double phase1 = 0, phase2 = 0;
    int32_t pos = 0;
    double sr = 48000;
    double freq = 600;
    float amp = 0.6f;
    int64_t seed = 0;

    void start(double sampleRate, double f, float a, int64_t noiseSeed) {
        active = true;
        pos = 0;
        phase1 = phase2 = 0;
        sr = sampleRate;
        freq = f;
        amp = a;
        seed = noiseSeed;
    }

    inline float next() {
        if (!active) return 0.0f;
        const double t = static_cast<double>(pos) / sr;
        const double attack = 0.001, decay = 0.12;
        double env;
        if (t < attack) {
            env = static_cast<double>(amp) * (t / attack);
        } else if (t < decay) {
            // exponentialRampToValueAtTime(0.0001, when + decay), starting from `amp` at attack
            const double x = (t - attack) / (decay - attack);
            env = static_cast<double>(amp) * std::pow(0.0001 / static_cast<double>(amp), x);
        } else {
            active = false;
            return 0.0f;
        }

        // Noise FM on the second oscillator.
        double depth = 0;
        const double fmDur = 0.015, fmPeak = 60.0;
        if (t < 0.001) {
            depth = fmPeak * (t / 0.001);
        } else if (t < fmDur) {
            const double x = (t - 0.001) / (fmDur - 0.001);
            depth = fmPeak * std::pow(0.01 / fmPeak, x);
        }
        const double fm = depth > 0 ? depth * hashNoise(pos, static_cast<uint64_t>(seed)) : 0.0;

        const double out = (std::sin(phase1) + std::sin(phase2)) * env;
        phase1 += 2.0 * M_PI * freq / sr;
        phase2 += 2.0 * M_PI * (freq * 2.7 + fm) / sr;
        if (phase1 > 2.0 * M_PI) phase1 -= 2.0 * M_PI;
        if (phase2 > 2.0 * M_PI) phase2 -= 2.0 * M_PI;
        ++pos;
        return static_cast<float>(out);
    }
};

class Metronome {
public:
    static constexpr int kVoices = 4;
    static constexpr double kVibhagHz = 600.0;
    static constexpr float kVibhagAmp = 0.6f;
    static constexpr double kMatraHz = 900.0;
    static constexpr float kMatraAmp = 0.4f;

    void init(double sampleRate) { sr_ = sampleRate; reset(); }
    void reset() { for (int i = 0; i < kVoices; ++i) hits_[i].active = false; }

    void strike(bool isVibhag, int64_t seed) {
        for (int i = 0; i < kVoices; ++i) {
            if (!hits_[i].active) {
                hits_[i].start(sr_, isVibhag ? kVibhagHz : kMatraHz,
                               isVibhag ? kVibhagAmp : kMatraAmp, seed);
                return;
            }
        }
        hits_[0].start(sr_, isVibhag ? kVibhagHz : kMatraHz,
                       isVibhag ? kVibhagAmp : kMatraAmp, seed);
    }

    inline float process() {
        float sum = 0;
        for (int i = 0; i < kVoices; ++i) if (hits_[i].active) sum += hits_[i].next();
        return sum;
    }

private:
    double sr_ = 48000;
    WoodblockHit hits_[kVoices];
};

} // namespace idtap

#endif // IDTAP_VOICE_WOODBLOCK_H
