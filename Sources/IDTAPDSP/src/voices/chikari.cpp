#include "chikari.h"

#include <algorithm>

namespace idtap {

void ChikariVoice::init(double sampleRate) {
    sr_ = sampleRate;
    for (int s = 0; s < kStrings; ++s) delay_[s].init(4096);
    dcBlock_.setHighPassRBJ(sr_, 5.0, 0.7071);
    reset();
}

void ChikariVoice::reset() {
    for (int s = 0; s < kStrings; ++s) {
        delay_[s].reset();
        loop_[s].reset();
        exciter_[s].reset();
    }
    dcBlock_.resetState();
    beginSubBlock(0);
}

void ChikariVoice::setFrequencies(const double* hz, int count) {
    active_ = std::max(0, std::min(count, kStrings));
    for (int s = 0; s < active_; ++s) freq_[s] = hz[s] > 0 ? hz[s] : 110.0;
    // Strum order: ascending frequency, as the web sorts before assigning strum delays. A stable
    // insertion sort rather than std::stable_sort, which may allocate: the engine also calls
    // this on the audio thread when it carries voices across a score swap.
    for (int s = 0; s < kStrings; ++s) strumOrder_[s] = s;
    for (int i = 1; i < active_; ++i)
        for (int j = i; j > 0 && freq_[strumOrder_[j]] < freq_[strumOrder_[j - 1]]; --j)
            std::swap(strumOrder_[j], strumOrder_[j - 1]);
    beginSubBlock(0);
}

void ChikariVoice::setRatio(double ratio) {
    ratio_ = ratio > 0 ? ratio : 1.0;
    beginSubBlock(0);
}

void ChikariVoice::strike(int stringIndex, int64_t seed, float amp) {
    if (stringIndex < 0 || stringIndex >= active_) return;
    // Synths.vue sendChikariStrum: atk 0.025, default dur 0.01.
    exciter_[stringIndex].trigger(seed, amp, 0.025, 0.01, sr_);
}

void ChikariVoice::beginSubBlock(int32_t) {
    // Drone frequencies are constant, so the delay length only has to be recomputed when the
    // frequencies or the transposition change; doing it per sub-block costs four divides and
    // keeps the call site free of bookkeeping.
    for (int s = 0; s < kStrings; ++s) {
        double f = freq_[s] * ratio_;
        if (f < 20) f = 20;
        if (f > sr_ * 0.45) f = sr_ * 0.45;
        double d = sr_ / f - onePolePhaseDelay(kCutoff, f, sr_);
        delayLen_[s] = std::max(2.0, std::min(d, 4000.0));
    }
}

} // namespace idtap
