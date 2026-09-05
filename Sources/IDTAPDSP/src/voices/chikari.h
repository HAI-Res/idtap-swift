// chikari.h — the sitar's drone strings: four Karplus-Strong loops sharing one excitation.
//
// chikaris4.worklet.js runs four independent delay lines with per-string frequency and gain, a
// shared `Cutoff` of 0.7, and a set of "init delay" lines that stagger the shared excitation by
// ~2 ms per string, low to high, to make a strum. Here the stagger is done by triggering each
// string's burst at its own sample offset instead, which is the same thing without the second
// bank of delay lines and lets a strum start on an exact sample.
//
// Output is AMP(4) × sum / 4, then the mixer's 5 Hz DC blocker.

#ifndef IDTAP_VOICE_CHIKARI_H
#define IDTAP_VOICE_CHIKARI_H

#include "../dsp_util.h"
#include "../exciter.h"

namespace idtap {

class ChikariVoice {
public:
    static constexpr int kStrings = 4;

    void init(double sampleRate);
    void reset();

    void setFrequencies(const double* hz, int count);
    /// Transposition multiplier applied on top of the score's frequencies.
    void setRatio(double ratio);

    /// Strike string `i` now.
    void strike(int stringIndex, int64_t seed, float amp);

    void beginSubBlock(int32_t frames);

    inline float process() {
        double sum = 0;
        for (int s = 0; s < active_; ++s) {
            const float excite = exciter_[s].next();
            const float delayed = delay_[s].read(delayLen_[s]);
            const float x = excite + loop_[s].process(delayed, kCutoff);
            delay_[s].write(flushDenormal(x));
            sum += x;
        }
        double y = dcBlock_.process(sum * kAmp * 0.25);
        return static_cast<float>(y);
    }

    int stringCount() const { return active_; }
    /// Strings sorted low → high, the order a strum sweeps in (Synths.vue:300-321).
    const int* strumOrder() const { return strumOrder_; }

private:
    static constexpr float kAmp = 4.0f;
    static constexpr float kCutoff = 0.7f;   // Synths.vue: chikariNode.cutoff.value = 0.7

    double sr_ = 48000;
    int active_ = 0;
    double freq_[kStrings] = {110, 110, 110, 110};
    double ratio_ = 1.0;
    double delayLen_[kStrings] = {0, 0, 0, 0};
    int strumOrder_[kStrings] = {0, 1, 2, 3};

    FracDelay delay_[kStrings];
    OnePole loop_[kStrings];
    ExciterBank<2> exciter_[kStrings];
    Biquad dcBlock_;
};

} // namespace idtap

#endif // IDTAP_VOICE_CHIKARI_H
