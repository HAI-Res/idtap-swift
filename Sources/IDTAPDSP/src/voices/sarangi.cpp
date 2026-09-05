#include "sarangi.h"

#include <algorithm>

namespace idtap {

void SarangiVoice::init(double sampleRate) {
    sr_ = sampleRate;
    delay1_.init(4096);
    delay2_.init(4096);
    bowFilter_.setBandPass(sr_, 800.0, 1.0);       // BandPassFrequency 800, Q 1
    static const double resFreqs[kResonators] = {185, 275, 405, 460, 530};
    for (int i = 0; i < kResonators; ++i) res_[i].setBandPass(sr_, resFreqs[i], 1.0);
    notch_.setNotch(sr_, 10000.0, 1.4);
    reset();
}

void SarangiVoice::reset() {
    delay1_.reset();
    delay2_.reset();
    smoothing_.reset();
    bowFilter_.resetState();
    for (int i = 0; i < kResonators; ++i) res_[i].resetState();
    notch_.resetState();
    delayInc_ = 0;
    primed_ = false;
    bowGain_ = 0;
    gain_ = 0;
}

void SarangiVoice::beginSubBlock(double frequencyHz, float bowGain, float gain, int32_t rampFrames) {
    bowGain_ = bowGain;
    gain_ = gain;
    if (frequencyHz < 20) frequencyHz = 20;
    if (frequencyHz > sr_ * 0.45) frequencyHz = sr_ * 0.45;
    // The loop is delay1 + delay2 + the 0.4 one-pole, so each line carries half of what is left
    // of the period once the filter's own phase delay is taken out.
    double total = sr_ / frequencyHz - onePolePhaseDelay(0.4, frequencyHz, sr_);
    double target = total * 0.5;
    target = std::max(2.0, std::min(target, 2000.0));
    if (!primed_) { delayLen_ = target; primed_ = true; }
    delayInc_ = rampFrames > 0 ? (target - delayLen_) / static_cast<double>(rampFrames) : 0.0;
}

} // namespace idtap
