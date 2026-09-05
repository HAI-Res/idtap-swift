// ks.h — the sitar string: Karplus-Strong with a fractional delay.
//
// The web's karplusStrong2.worklet.js is
//     x = excitation + onePole(delayOut, cutoff);  delayIn(x);  out = 8 * x
// with an integer delay line of `round?` — actually truncated — `sampleRate / f` samples, and
// the loop filter's own phase delay ignored. Both errors flatten the pitch, by up to ~30 cents
// near 900 Hz. This port keeps the topology and fixes the tuning:
//
//   • the delay line is read with cubic Lagrange interpolation, so the length is continuous;
//   • the one-pole's phase delay at the played frequency is subtracted from that length.
//
// Outside the loop the web chain is: 5 Hz high-pass (DC block) → low-pass tracking the piece
// fundamental × 8 → output gain. Kept as-is.

#ifndef IDTAP_VOICE_KS_H
#define IDTAP_VOICE_KS_H

#include "../dsp_util.h"
#include "../exciter.h"

namespace idtap {

class KSVoice {
public:
    void init(double sampleRate, double lowPassHz);
    void reset();

    /// Low-pass corner, piece fundamental × 8. Control thread.
    void setLowPassHz(double hz);

    /// Schedule the dampen articulation: cutoff → 0 over 25 ms, held 25 ms, back over 5 ms.
    void dampen();

    /// Excite the string. `seed` makes the burst reproducible; `amp` is the score's amplitude.
    void pluck(int64_t seed, float amp);

    /// Call once per sub-block, before `process`. Advances the dampen envelope, retargets the
    /// delay length (which then glides linearly across the sub-block) and moves the tracking
    /// low-pass to eight times the played frequency.
    ///
    /// A frequency of zero means "hold": the string keeps the pitch and the corner it had and
    /// simply rings on. That is what a silent segment and a stopped transport both want — a
    /// plucked string is never gated off, it decays.
    /// `rampFrames` is the distance to the end of the musical grid cell, over which the delay
    /// length glides to its target; `advanceFrames` is how much of it this call actually
    /// renders. They differ when the caller's buffer ends inside a cell, and keeping them apart
    /// is what makes a render independent of the buffer size: the increment recomputes to the
    /// same value on the continuation, so a split cell and a whole one produce identical output.
    void beginSubBlock(double frequencyHz, int32_t rampFrames, int32_t advanceFrames);

    inline float process() {
        const float excite = exciter_.next();
        const float delayed = delay_.read(delayLen_);
        const float x = excite + loop_.process(delayed, cutoff_);
        delay_.write(flushDenormal(x));
        delayLen_ += delayInc_;
        double y = dcBlock_.process(static_cast<double>(x) * kAmp);
        y = lowPass_.process(y);
        return static_cast<float>(y);
    }

    bool ringing() const { return true; }

private:
    static constexpr float kAmp = 8.0f;          // worklet's AMP
    static constexpr float kBaseCutoff = 0.5f;   // worklet's Cutoff default (`dampen` param)

    double sr_ = 48000;
    double lowPassHz_ = 1760;
    FracDelay delay_;
    OnePole loop_;
    Biquad dcBlock_;
    Biquad lowPass_;
    ExciterBank<4> exciter_;

    double delayLen_ = 218;
    double delayInc_ = 0;
    bool primed_ = false;
    float cutoff_ = kBaseCutoff;

    // Dampen envelope, in samples from the articulation.
    int32_t dampenPos_ = -1;
    int32_t dampenA_ = 0, dampenB_ = 0, dampenC_ = 0;

    float cutoffAt(int32_t pos) const;
};

} // namespace idtap

#endif // IDTAP_VOICE_KS_H
