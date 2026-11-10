#include "klatt.h"

#include "../vowels.h"

namespace idtap {

namespace {

inline double dbToLin(double db) { return db <= -99.0 ? 0.0 : std::pow(10.0, db / 20.0); }

// Klatt's flutter: three incommensurate components so the wobble never repeats.
constexpr double kFlutterHz[3] = {12.7, 7.1, 4.7};

// The upper formants are never varied by the app, so they stay at the worklet's defaults.
constexpr double kUpperF[3] = {3168, 4135, 5020};
constexpr double kUpperB[3] = {102, 816, 596};

} // namespace

void KlattVoice::init(double sampleRate) {
    sr_ = sampleRate;
    onglideLen_ = static_cast<int32_t>(kVowelOnglideSeconds * sr_);
    if (onglideLen_ < 1) onglideLen_ = 1;

    // klatt-syn's LpNoiseSource, used for the aspiration: uniform white through a one-pole whose
    // corner is normalised so the level is independent of the sample rate.
    const double oldB = 0.75;
    const double g = (1.0 - oldB) /
        std::sqrt(1.0 - 2.0 * oldB * std::cos(2.0 * M_PI * 1000.0 / 10000.0) + oldB * oldB);
    const double extraGain = 2.5 * std::pow(sr_ / 10000.0, 0.33);
    const double w = 2.0 * M_PI * 1000.0 / sr_;
    const double q = (1.0 - g * g * std::cos(w)) / (1.0 - g * g);
    aspirationB_ = q - std::sqrt(q * q - 1.0);
    aspirationA_ = (1.0 - aspirationB_) * extraGain;

    // Output low-pass: Resonator.set(0, sr/2).
    outputLp_.set(0.0, sr_ * 0.5, sr_);
    reset();
}

void KlattVoice::reset() {
    phase_ = 0;
    flutterPhaseSeconds_ = 0;
    gain_ = 0;
    aspirationState_ = 0;
    for (int i = 0; i < 6; ++i) formant_[i].resetState();
    outputLp_.resetState();
    tiltY1_ = 0;
    onglidePos_ = onglideLen_;
    updateFormants();
}

void KlattVoice::startNote(int32_t vowelIndex) {
    vowelFormants(vowelIndex, startSet_, endSet_);
    onglidePos_ = 0;
    updateFormants();
}

void KlattVoice::updateFormants() {
    double x = onglideLen_ > 0 ? static_cast<double>(onglidePos_) / static_cast<double>(onglideLen_) : 1.0;
    if (x > 1.0) x = 1.0;
    const double fMax = 0.45 * sr_;
    for (int i = 0; i < 3; ++i) {
        const double f = (startSet_[i] + (endSet_[i] - startSet_[i]) * x) * tractScale_;
        const double bw = (startSet_[i + 3] + (endSet_[i + 3] - startSet_[i + 3]) * x) * bandwidthScale_;
        formant_[i].set(std::min(f, fMax), bw, sr_);
    }
    for (int i = 0; i < 3; ++i) formant_[i + 3].set(std::min(kUpperF[i] * tractScale_, fMax), kUpperB[i], sr_);
}

void KlattVoice::setVoice(double openPhase, double tiltDb, double tractScale, double bandwidthScale) {
    openPhase = std::clamp(openPhase, 0.2, 0.95);
    tiltDb = std::clamp(tiltDb, 0.0, 40.0);
    tractScale = std::clamp(tractScale, 0.6, 1.6);
    bandwidthScale = std::clamp(bandwidthScale, 0.3, 3.0);
    if (openPhase == openPhase_ && tiltDb == tiltDb_ && tractScale == tractScale_ && bandwidthScale == bandwidthScale_)
        return;
    openPhase_ = openPhase;
    if (tiltDb != tiltDb_) {
        tiltDb_ = tiltDb;
        // klatt-syn LpFilter1.set(3000, dbToLin(-tiltDb)); tilt 0 is a passthrough.
        tiltOn_ = tiltDb_ > 0;
        if (tiltOn_) {
            const double g = dbToLin(-tiltDb_);
            const double w = 2.0 * M_PI * 3000.0 / sr_;
            const double q = (1.0 - g * g * std::cos(w)) / (1.0 - g * g);
            tiltB_ = q - std::sqrt(q * q - 1.0);
            tiltA_ = 1.0 - tiltB_;
        } else {
            tiltY1_ = 0;
        }
    }
    if (tractScale != tractScale_ || bandwidthScale != bandwidthScale_) {
        tractScale_ = tractScale;
        bandwidthScale_ = bandwidthScale;
        updateFormants();
    }
}

void KlattVoice::beginSubBlock(double f0Hz, float gain, int32_t advanceFrames) {
    f0_ = f0Hz > 0 ? f0Hz : 0.0;
    gain_ = gain;
    if (onglidePos_ < onglideLen_) {
        onglidePos_ += advanceFrames;
        if (onglidePos_ > onglideLen_) onglidePos_ = onglideLen_;
        updateFormants();
    }
}

float KlattVoice::process(int64_t index) {
    if (f0_ <= 0) {
        // Still run the cascade so its state decays instead of freezing mid-ring.
        double y = 0;
        for (int i = 0; i < 6; ++i) y = formant_[i].process(y);
        outputLp_.process(y);
        return 0.0f;
    }

    // Flutter: f0 *= 1 + fm * level / 50.
    double fm = 0;
    for (int i = 0; i < 3; ++i) fm += std::sin(kFlutterHz[i] * 2.0 * M_PI * flutterPhaseSeconds_);
    const double f0eff = f0_ * (1.0 + fm * kFlutterLevel / 50.0);
    flutterPhaseSeconds_ += 1.0 / sr_;

    phase_ += f0eff / sr_;
    if (phase_ >= 1.0) phase_ -= std::floor(phase_);
    const double frac = phase_;

    // KLGLOTT88 as a function of phase (see the header).
    double voice = 0;
    if (frac < openPhase_) {
        const double openLen = std::max(1.0, openPhase_ * sr_ / f0eff);
        const double x = frac / openPhase_;
        voice = (5.0 / 3.0) * x - 2.5 * x * x - 2.5 * x / openLen;
    }
    // Spectral tilt on the glottal source, before breathiness (klatt-syn order).
    if (tiltOn_) {
        tiltY1_ = tiltA_ * voice + tiltB_ * tiltY1_;
        voice = tiltY1_;
    }

    // Breathiness rides inside the open phase; aspiration is attenuated over the second half of
    // the period.
    double source = voice;   // cascadeVoicingDb 0 → unity
    if (frac < openPhase_)
        source += hashNoise(index, 0x6B6C617474627221ull) * dbToLin(kBreathinessDb);
    const double white = hashNoise(index, 0x6B6C61747461737Full);
    aspirationState_ = aspirationA_ * white + aspirationB_ * aspirationState_;
    const double mod = frac >= 0.5 ? kAspirationMod : 0.0;
    source += aspirationState_ * dbToLin(kAspirationDb) * (1.0 - mod);

    double y = source;
    for (int i = 0; i < 6; ++i) y = formant_[i].process(y);
    y = outputLp_.process(y);
    return static_cast<float>(y * kTrim) * gain_;
}

} // namespace idtap
