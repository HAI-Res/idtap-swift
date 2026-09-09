#include "ks.h"

#include <cmath>

namespace idtap {

void KSVoice::init(double sampleRate, double lowPassHz) {
    sr_ = sampleRate;
    // The longest delay the score can ask for is the lowest playable pitch. 2048 samples is the
    // web's line length (≈ 23 Hz at 48 kHz); 4096 gives headroom at 96 kHz without thinking.
    delay_.init(4096);
    dcBlock_.setHighPassRBJ(sr_, 5.0, 0.7071);
    setLowPassHz(lowPassHz);
    reset();
}

void KSVoice::setLowPassHz(double hz) {
    lowPassHz_ = hz > 20 ? hz : 20;
    lowPass_.setLowPassRBJ(sr_, lowPassHz_, 1.0);
}

void KSVoice::reset() {
    delay_.reset();
    loop_.reset();
    dcBlock_.resetState();
    lowPass_.resetState();
    exciter_.reset();
    delayInc_ = 0;
    primed_ = false;
    cutoff_ = kBaseCutoff;
    dampenPos_ = -1;
}

// One deliberate divergence from Synths.vue:743-750, which ramps the cutoff back to
// `to.cutoff.value` read at the moment the dampen fires. Normally that is the base cutoff and
// the two agree; but a dampen landing inside another one reads 0 there and restores 0, leaving
// the string dead for the rest of the piece. Restoring the base value is what the gesture means.
void KSVoice::dampen() {
    dampenA_ = static_cast<int32_t>(0.025 * sr_);   // lagTime: cutoff → 0
    dampenB_ = static_cast<int32_t>(0.025 * sr_);   // held at 0
    dampenC_ = static_cast<int32_t>(0.005 * sr_);   // back to the base cutoff
    dampenPos_ = 0;
}

void KSVoice::pluck(int64_t seed, float amp) {
    // Synths.vue sends plucks, hammers and slides through the same burst with atk 0.05, dur 0.01.
    exciter_.trigger(seed, amp, 0.05, 0.01, sr_);
}

float KSVoice::cutoffAt(int32_t pos) const {
    if (pos < 0) return kBaseCutoff;
    if (pos < dampenA_)
        return kBaseCutoff * (1.0f - static_cast<float>(pos) / static_cast<float>(dampenA_));
    if (pos < dampenA_ + dampenB_) return 0.0f;
    const int32_t p = pos - dampenA_ - dampenB_;
    if (p < dampenC_) return kBaseCutoff * static_cast<float>(p) / static_cast<float>(dampenC_);
    return kBaseCutoff;
}

void KSVoice::beginSubBlock(double frequencyHz, int32_t rampFrames, int32_t advanceFrames) {
    if (dampenPos_ >= 0) {
        cutoff_ = cutoffAt(dampenPos_);
        dampenPos_ += advanceFrames;
        if (dampenPos_ >= dampenA_ + dampenB_ + dampenC_) dampenPos_ = -1;
    } else {
        cutoff_ = kBaseCutoff;
    }

    // Hold: silence on this string, or a stopped transport. A NaN slips through every
    // comparison below and would poison the delay length for good, so it holds too.
    if (!(frequencyHz > 0) || !std::isfinite(frequencyHz)) {
        delayInc_ = 0;
        return;
    }
    if (frequencyHz < 20) frequencyHz = 20;
    if (frequencyHz > sr_ * 0.45) frequencyHz = sr_ * 0.45;

    // Synths.vue:780 automates lpNode.frequency alongside the string's own frequency:
    //     lpEnv[i] = transp * traj.compute(...) * 2 ** 3
    // so the low-pass tracks the NOTE, not the piece fundamental. The fundamental only sets its
    // value at spawn. Getting this wrong makes every high note duller than it should be.
    setLowPassHz(frequencyHz * 8.0);
    // Total loop delay must be one period. The one-pole in the loop already supplies part of it.
    double target = sr_ / frequencyHz - onePolePhaseDelay(cutoff_, frequencyHz, sr_);
    if (target < 2.0) target = 2.0;
    if (target > 4000.0) target = 4000.0;
    if (!primed_) { delayLen_ = target; primed_ = true; }   // first block: jump, don't glide
    delayInc_ = rampFrames > 0 ? (target - delayLen_) / static_cast<double>(rampFrames) : 0.0;
}

} // namespace idtap
