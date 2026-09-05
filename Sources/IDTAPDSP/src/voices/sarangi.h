// sarangi.h — the bowed string: a two-delay waveguide with a body.
//
// sarangi.worklet.js, sample for sample:
//     noise  = bandpass(white, 800 Hz, Q 1)                 // the bow
//     fb     = noise * bowGain + delay2Out * 0.98
//     delay1 <- fb ;  d1 = onePole(delay1Out, 0.4) ;  delay2 <- d1
//     body   = sum of bandpass(delay2Out) at 185/275/405/460/530 Hz, Q 1, × 0.2
//     out    = notch(body, 10 kHz, bw 1.4) * gain
// with each delay line half a period long. As with the sitar the web uses integer delays and
// ignores the loop filter's phase delay; both are fixed here.
//
// BowGain is the note envelope: 0 → 0.5 over 10 ms when the note starts out of silence, 0.5 → 0
// over the last 10 ms when the next thing is silence (Synths.vue:892-960). `Gain` is the score's
// gain automation.

#ifndef IDTAP_VOICE_SARANGI_H
#define IDTAP_VOICE_SARANGI_H

#include "../dsp_util.h"

namespace idtap {

class SarangiVoice {
public:
    static constexpr int kResonators = 5;

    void init(double sampleRate);
    void reset();

    /// Per sub-block: retarget the delay lines and hold the bow / gain values.
    /// `rampFrames` is the distance to the end of the musical grid cell (see KSVoice).
    void beginSubBlock(double frequencyHz, float bowGain, float gain, int32_t rampFrames);

    /// `noiseIndex` is the absolute musical sample index, so the bow noise is a function of
    /// musical time and repeats exactly on a loop.
    inline float process(int64_t noiseIndex) {
        const double d2 = delay2_.read(delayLen_);
        float noise = hashNoise(noiseIndex, 0x5A4E617267696ull);
        const double bow = bowFilter_.process(noise);
        const double fb = bow * static_cast<double>(bowGain_) + d2 * kFeedback;
        delay1_.write(flushDenormal(static_cast<float>(fb)));
        const double d1 = delay1_.read(delayLen_);
        const float smoothed = smoothing_.process(static_cast<float>(d1), 0.4f);
        delay2_.write(flushDenormal(smoothed));

        double body = 0;
        for (int i = 0; i < kResonators; ++i) body += res_[i].process(d2);
        body *= 0.2;
        body = notch_.process(body);
        delayLen_ += delayInc_;
        return static_cast<float>(body) * gain_;
    }

private:
    static constexpr double kFeedback = 0.98;

    double sr_ = 48000;
    FracDelay delay1_, delay2_;
    OnePole smoothing_;
    Biquad bowFilter_;
    Biquad res_[kResonators];
    Biquad notch_;

    double delayLen_ = 100;      // half a period, in samples
    double delayInc_ = 0;
    bool primed_ = false;
    float bowGain_ = 0;
    float gain_ = 0;
};

} // namespace idtap

#endif // IDTAP_VOICE_SARANGI_H
