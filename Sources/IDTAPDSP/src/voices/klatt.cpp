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

// Consonant gestures.
constexpr double kBurst = 0.008;           // s of burst noise at a stop's release
constexpr double kAffricateFric = 0.06;    // s of frication after an affricate's closure
constexpr double kFricLevel = 0.4;         // frication at noise_gain 1, relative to the cascade's output
constexpr double kAspLevel = 0.15;         // aspiration into the cascade during h and after a release
constexpr int kOpen = 0, kClosure = 1, kNasal = 2;

inline double clamp01(double x) { return x < 0 ? 0 : (x > 1 ? 1 : x); }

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

    smooth_ = 1.0 - std::exp(-1.0 / (0.005 * sr_));
    smoothFast_ = 1.0 - std::exp(-1.0 / (0.0015 * sr_));
    dcCoef_ = 1.0 - std::exp(-2.0 * M_PI * 40.0 / sr_);
    gainSmooth_ = 1.0 - std::exp(-1.0 / (0.003 * sr_));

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
    onset_ = idtap_consonant{};
    coda_ = idtap_consonant{};
    next_ = idtap_consonant{};
    onsetLead_ = 0;
    artic_ = hasTrack_ = false;
    syllabic_ = slewInit_ = false; dcState_ = 0; slew_ = 1; gainS_ = 0;
    avS_ = 1; fricS_ = aspS_ = 0; fricPrev_ = 0;
    fric_.resetState();
    since_ = midSince_ = 0; toEnd_ = midToEnd_ = 1e9; dt_ = 0;
    updateFormants();
}

void KlattVoice::startNote(int32_t vowelIndex) { startNote(vowelIndex, nullptr, nullptr); }

void KlattVoice::startNote(int32_t vowelIndex, const idtap_consonant* onset, const idtap_consonant* coda,
                           double syllableBefore, const idtap_consonant* next, bool anticipated) {
    vowelFormants(vowelIndex, startSet_, endSet_);
    onglidePos_ = syllableBefore > 0
        ? std::min(onglideLen_, static_cast<int32_t>(syllableBefore * sr_)) : 0;
    onset_ = onset ? *onset : idtap_consonant{};
    coda_ = coda ? *coda : idtap_consonant{};
    next_ = next ? *next : idtap_consonant{};
    onsetLead_ = anticipated ? lead(onset_) : 0.0;
    artic_ = onset_.kind != IDTAP_CONSONANT_NONE || coda_.kind != IDTAP_CONSONANT_NONE || next_.kind != IDTAP_CONSONANT_NONE;
    if (artic_) syllabic_ = true;
    since_ = midSince_ = syllableBefore; toEnd_ = midToEnd_ = 1e9;
    if (onset_.kind != IDTAP_CONSONANT_NONE && syllableBefore <= 0 && !anticipated) {
        // a consonant out of silence starts closed: no slide down from an open voice
        const Art a0 = articulation(0, 1e9);
        avS_ = a0.av; fricS_ = 0; aspS_ = a0.asp;
    }
    updateFormants();
}

void KlattVoice::setSyllable(double sinceStart, double toEnd, double midSinceStart, double midToEnd, double dt,
                             const double* formants) {
    since_ = sinceStart; toEnd_ = toEnd; midSince_ = midSinceStart; midToEnd_ = midToEnd; dt_ = dt;
    hasTrack_ = formants != nullptr;
    if (formants) { syllabic_ = true; for (int i = 0; i < 3; ++i) track_[i] = formants[i]; }
}

// How much of an onset is sung before its syllable's note begins (legato): the closure, murmur or
// hiss sits in the end of the note before, and the release lands just after the note starts. Measured
// on a thumri (Babul Mora, 2026-11-23): the level dip of a stop is centred 20-40 ms before the mark.
double KlattVoice::lead(const idtap_consonant& c) {
    switch (c.kind) {
        case IDTAP_CONSONANT_STOP: return c.voiced ? c.hold + 0.01 : std::max(0.0, static_cast<double>(c.hold) - 0.03);
        case IDTAP_CONSONANT_AFFRICATE: return std::max(0.0, static_cast<double>(c.hold) + kAffricateFric - 0.02);
        case IDTAP_CONSONANT_NONE: return 0;
        default: return c.hold;
    }
}

// An onset consonant `t` seconds into its gesture: voicing, frication and aspiration levels, how far
// the formants are pulled to the locus (w), and whether the tract is closed or nasal. `end` receives
// the time the gesture is over.
KlattVoice::Art KlattVoice::onsetGesture(const idtap_consonant& c, double t, double* end) {
    Art a;
    const double H = c.hold, V = c.vot, T = c.transition > 0.005 ? c.transition : 0.005;
    const double bar = c.voiced ? 0.85 : 0.0;       // a voiced closure keeps singing, about 8 dB down with F1 closed
    double release = H, onsetEnd = H;
    switch (c.kind) {
        case IDTAP_CONSONANT_STOP: {
            onsetEnd = H + kBurst + V;
            if (t < H) { a.av = bar; a.mode = kClosure; a.w = 1; a.c = &c; *end = onsetEnd + T; return a; }
            if (t < H + kBurst) { a.av = c.voiced ? 0.85 : 0.0; a.fric = c.voiced ? 0.6 : 3; }
            else if (t < onsetEnd) { a.av = c.voiced ? 0.7 : 0.0; a.asp = c.voiced ? 0.6 : 1.0; }
            break;
        }
        case IDTAP_CONSONANT_AFFRICATE: {
            release = H + kAffricateFric;
            onsetEnd = release + V;
            if (t < H) { a.av = bar; a.mode = kClosure; a.w = 1; a.c = &c; *end = onsetEnd + T; return a; }
            if (t < release) { a.av = c.voiced ? 0.7 : 0.0; a.fric = c.voiced ? 0.6 : 1; a.w = 1; a.c = &c; *end = onsetEnd + T; return a; }
            if (t < onsetEnd) { a.av = c.voiced ? 0.7 : 0.0; a.asp = c.voiced ? 0.6 : 1.0; }
            break;
        }
        case IDTAP_CONSONANT_FRICATIVE:
            if (t < H) { a.av = c.voiced ? 0.7 : 0.0; a.fric = 1; a.w = 1; a.c = &c; *end = H + T; return a; }
            break;
        case IDTAP_CONSONANT_NASAL:
            if (t < H) { a.av = 1.0; a.mode = kNasal; a.w = 1; a.c = &c; *end = H + T; return a; }
            break;
        case IDTAP_CONSONANT_APPROXIMANT:
            if (t < H) { a.av = 1.0; a.w = 1; a.c = &c; *end = H + T; return a; }
            break;
        case IDTAP_CONSONANT_TAP:
            if (t < H) { a.av = 0.6; a.w = 1; a.c = &c; *end = H + T; return a; }
            break;
        case IDTAP_CONSONANT_ASPIRATE:
            *end = H;
            if (t < H) { a.av = c.voiced ? 0.5 : 0.0; a.asp = 1.2; }       // no place: the vowel's formants
            return a;
        default: *end = 0; return a;
    }
    if (t >= release && t < release + T) {
        const double x = 1.0 - (t - release) / T;
        a.w = x * x * (3.0 - 2.0 * x);
        a.c = &c;
    }
    *end = std::max(onsetEnd, release + T);
    return a;
}

// The state of the vocal tract `t` seconds into the syllable and `u` seconds before its end.
KlattVoice::Art KlattVoice::articulation(double t, double u) const {
    // the next syllable's consonant, begun before this one ends
    if (next_.kind != IDTAP_CONSONANT_NONE) {
        const double L = lead(next_);
        if (u < L) { double e; return onsetGesture(next_, L - u, &e); }
    }
    Art a;
    double onsetEnd = 0;
    if (onset_.kind != IDTAP_CONSONANT_NONE) {
        a = onsetGesture(onset_, t + onsetLead_, &onsetEnd);
        onsetEnd -= onsetLead_;
        if (t < onsetEnd && (a.mode != kOpen || a.fric > 0 || a.asp > 0)) return a;
    }
    if (coda_.kind != IDTAP_CONSONANT_NONE && t > onsetEnd) {
        const idtap_consonant& c = coda_;
        const double H = c.hold, T = c.transition > 0.005 ? c.transition : 0.005;
        if (u < H) {
            a.c = &c; a.w = 1; a.fric = 0; a.asp = 0;
            switch (c.kind) {
                case IDTAP_CONSONANT_STOP:
                case IDTAP_CONSONANT_AFFRICATE: a.av = c.voiced ? 0.5 : 0.0; a.mode = kClosure; break;
                case IDTAP_CONSONANT_NASAL: a.av = 1.0; a.mode = kNasal; break;
                case IDTAP_CONSONANT_FRICATIVE: a.av = c.voiced ? 0.7 : 0.0; a.fric = 1; break;
                case IDTAP_CONSONANT_ASPIRATE: a.av = 0; a.asp = 1; a.w = 0; a.c = nullptr; break;
                case IDTAP_CONSONANT_TAP: a.av = 0.6; break;
                default: a.av = 1.0; break;
            }
        } else if (u < H + T && c.kind != IDTAP_CONSONANT_ASPIRATE) {
            const double x = 1.0 - (u - H) / T;
            const double w = x * x * (3.0 - 2.0 * x);
            if (w > a.w) { a.w = w; a.c = &c; }
        }
    }
    return a;
}

void KlattVoice::updateFormants() {
    double x = onglideLen_ > 0 ? static_cast<double>(onglidePos_) / static_cast<double>(onglideLen_) : 1.0;
    if (x > 1.0) x = 1.0;
    const double fMax = 0.45 * sr_;
    if (!syllabic_) {
        for (int i = 0; i < 3; ++i) {
            const double f = (startSet_[i] + (endSet_[i] - startSet_[i]) * x) * tractScale_;
            const double bw = (startSet_[i + 3] + (endSet_[i + 3] - startSet_[i + 3]) * x) * bandwidthScale_;
            formant_[i].set(std::min(f, fMax), bw, sr_);
        }
        for (int i = 0; i < 3; ++i) formant_[i + 3].set(std::min(kUpperF[i] * tractScale_, fMax), kUpperB[i], sr_);
        return;
    }
    // A syllable: the vowel (its measured track, or the table), pulled to the consonant's locus.
    const Art a = articulation(midSince_, midToEnd_);
    double f[3], bw[3];
    for (int i = 0; i < 3; ++i) {
        f[i] = hasTrack_ ? track_[i] : startSet_[i] + (endSet_[i] - startSet_[i]) * x;
        bw[i] = startSet_[i + 3] + (endSet_[i + 3] - startSet_[i + 3]) * x;
    }
    if (a.c && a.w > 0)
        for (int i = 0; i < 3; ++i)
            if (a.c->locus[i] > 0) f[i] += (a.c->locus[i] - f[i]) * a.w;
    double upperDamp = 1.0;
    if (a.mode == kClosure) { f[0] = 180; bw[0] = 60; bw[1] *= 3; bw[2] *= 3; upperDamp = 3; }
    else if (a.mode == kNasal) { f[0] = 270; bw[0] = 70; bw[1] *= 2.5; bw[2] *= 2.5; upperDamp = 2.5; }
    // Slide to the targets (6 ms): a vowel change, a closure or a murmur is a movement, not a step.
    if (!slewInit_) {
        for (int i = 0; i < 3; ++i) { fS_[i] = f[i]; bwS_[i] = bw[i]; }
        dampS_ = upperDamp; slewInit_ = true;
    } else {
        for (int i = 0; i < 3; ++i) { fS_[i] += (f[i] - fS_[i]) * slew_; bwS_[i] += (bw[i] - bwS_[i]) * slew_; }
        dampS_ += (upperDamp - dampS_) * slew_;
    }
    for (int i = 0; i < 3; ++i)
        formant_[i].set(std::min(fS_[i] * tractScale_, fMax), bwS_[i] * bandwidthScale_, sr_);
    for (int i = 0; i < 3; ++i)
        formant_[i + 3].set(std::min(kUpperF[i] * tractScale_, fMax), kUpperB[i] * dampS_, sr_);
    // The place filter for the burst and frication.
    const idtap_consonant* n = a.c ? a.c : (a.fric > 0 || midSince_ < 0.3 ? &onset_ : nullptr);
    if (n && n->kind == IDTAP_CONSONANT_NONE) n = nullptr;
    if (n && n->noise_hz > 0 && (n->noise_hz != fricHz_ || n->noise_bw != fricBw_)) {
        fricHz_ = n->noise_hz; fricBw_ = n->noise_bw;
        fric_.set(std::min(fricHz_, fMax), std::max(100.0, fricBw_), sr_);
    }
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
    slew_ = 1.0 - std::exp(-static_cast<double>(advanceFrames) / (0.006 * sr_));
    if (onglidePos_ < onglideLen_) {
        onglidePos_ += advanceFrames;
        if (onglidePos_ > onglideLen_) onglidePos_ = onglideLen_;
        updateFormants();
    } else if (syllabic_) {
        updateFormants();
    }
}

float KlattVoice::process(int64_t index) {
    if (f0_ <= 0) {
        // Still run the cascade so its state decays instead of freezing mid-ring.
        double y = 0;
        for (int i = 0; i < 6; ++i) y = formant_[i].process(y);
        y = outputLp_.process(y);
        gainS_ += (0.0 - gainS_) * gainSmooth_;       // let the last few ms ring out instead of cutting them
        return static_cast<float>(y * kTrim * gainS_);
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

    // The syllable's consonants: voicing, frication and aspiration levels at this sample.
    double fricOut = 0, aspExtra = 0, breath = 1;
    if (syllabic_) {            // the pulse without its DC: gating the voicing then moves no offset
        dcState_ += (voice - dcState_) * dcCoef_;
        voice -= dcState_;
    }
    if (syllabic_) {            // a note with no consonant is the open tract: the levels slide back to it
        const Art a = articulation(since_, toEnd_);
        since_ += dt_; toEnd_ -= dt_;
        avS_ += (a.av - avS_) * smooth_;
        fricS_ += (a.fric - fricS_) * smoothFast_;
        aspS_ += (a.asp - aspS_) * smooth_;
        voice *= avS_;
        breath = avS_;
        aspExtra = aspS_ * kAspLevel;
        const idtap_consonant* n = a.c ? a.c : &onset_;
        const double white = hashNoise(index, 0x6B6C617474667269ull);
        const double d = white - fricPrev_;       // differenced: no low-frequency rumble under the hiss
        fricPrev_ = white;
        // the difference attenuates low centres (a labial burst at 1.5 kHz by 14 dB): give that back
        const double comp = std::min(8.0, 1.0 / std::max(0.05, 2.0 * std::sin(M_PI * std::max(200.0, fricHz_) / sr_)));
        fricOut = fric_.process(d) * fricS_ * static_cast<double>(n->noise_gain) * kFricLevel * comp;
    }

    // Breathiness rides inside the open phase; aspiration is attenuated over the second half of
    // the period.
    double source = voice;   // cascadeVoicingDb 0 → unity
    if (frac < openPhase_)
        source += hashNoise(index, 0x6B6C617474627221ull) * dbToLin(kBreathinessDb) * breath;
    const double white = hashNoise(index, 0x6B6C61747461737Full);
    aspirationState_ = aspirationA_ * white + aspirationB_ * aspirationState_;
    const double mod = frac >= 0.5 ? kAspirationMod : 0.0;
    source += aspirationState_ * dbToLin(kAspirationDb) * (1.0 - mod) * breath;
    source += aspirationState_ * aspExtra;

    double y = source;
    for (int i = 0; i < 6; ++i) y = formant_[i].process(y);
    y += fricOut;
    y = outputLp_.process(y);
    // The level slides (3 ms) between the values the score gives per cell and across a jump from
    // one trajectory's loudness to the next; stepping it clicked.
    gainS_ += (static_cast<double>(gain_) - gainS_) * gainSmooth_;
    return static_cast<float>(y * kTrim * gainS_);
}

} // namespace idtap
