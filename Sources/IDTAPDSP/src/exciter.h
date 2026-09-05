// exciter.h — the pluck / strum excitation burst.
//
// Synths.vue:123-175 (`sendBurst`): 10 ms of pink noise (Paul Kellet's filter), scaled by a
// linear ramp of length `atk`, then by `amp * 2`. Note that `atk` (0.05 s for a pluck, 0.025 s
// for a chikari strum) is longer than the 10 ms buffer, so the ramp never completes: the burst
// is a rising sliver reaching 0.2 (pluck) or 0.4 (strum) of full pink amplitude. That is the
// web's sound, quirk included.
//
// The noise is drawn from the counter-based hash keyed on the articulation's own sample time,
// so the same articulation excites the string identically on every pass of a loop and on every
// run of the offline renderer.

#ifndef IDTAP_EXCITER_H
#define IDTAP_EXCITER_H

#include "dsp_util.h"

namespace idtap {

struct BurstVoice {
    bool active = false;
    int32_t remaining = 0;
    int32_t index = 0;
    int32_t attackSamples = 1;
    float amp = 0;
    int64_t seed = 0;
    // Paul Kellet pink filter state.
    float b0 = 0, b1 = 0, b2 = 0, b3 = 0, b4 = 0, b5 = 0, b6 = 0;

    void start(int64_t noiseSeed, float amplitude, double attackSeconds, double durSeconds, double sr) {
        active = true;
        index = 0;
        remaining = static_cast<int32_t>(durSeconds * sr);
        if (remaining < 1) remaining = 1;
        attackSamples = static_cast<int32_t>(attackSeconds * sr);
        if (attackSamples < 1) attackSamples = 1;
        amp = amplitude * 2.0f;          // Synths.vue: option.amp *= 2
        seed = noiseSeed;
        b0 = b1 = b2 = b3 = b4 = b5 = b6 = 0;
    }

    inline float next() {
        if (!active) return 0.0f;
        const float white = hashNoise(index, static_cast<uint64_t>(seed));
        b0 = 0.99886f * b0 + white * 0.0555179f;
        b1 = 0.99332f * b1 + white * 0.0750759f;
        b2 = 0.96900f * b2 + white * 0.1538520f;
        b3 = 0.86650f * b3 + white * 0.3104856f;
        b4 = 0.55000f * b4 + white * 0.5329522f;
        b5 = -0.7616f * b5 - white * 0.0168980f;
        float out = (b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362f) * 0.11f;
        b6 = white * 0.115926f;
        if (index < attackSamples) out *= static_cast<float>(index) / static_cast<float>(attackSamples);
        out *= amp;
        ++index;
        if (--remaining <= 0) active = false;
        return out;
    }

    void reset() { active = false; remaining = 0; index = 0; }
};

/// A handful of overlapping bursts per string is plenty: a 10 ms burst and a chikari strum of
/// four strings 2 ms apart is the worst case the score can produce.
template <int N>
struct ExciterBank {
    BurstVoice voices[N];
    /// Fires immediately; `delaySamples` is honoured by the caller scheduling the trigger, not
    /// by the bank, so that a strum lands on exact sample offsets.
    void trigger(int64_t seed, float amp, double atk, double dur, double sr) {
        for (int i = 0; i < N; ++i) {
            if (!voices[i].active) { voices[i].start(seed, amp, atk, dur, sr); return; }
        }
        voices[0].start(seed, amp, atk, dur, sr);   // steal the oldest slot
    }
    inline float next() {
        float sum = 0;
        for (int i = 0; i < N; ++i) if (voices[i].active) sum += voices[i].next();
        return sum;
    }
    void reset() { for (int i = 0; i < N; ++i) voices[i].reset(); }
};

} // namespace idtap

#endif // IDTAP_EXCITER_H
