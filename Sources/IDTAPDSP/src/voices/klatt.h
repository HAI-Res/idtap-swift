// klatt.h — the voice: a cascade Klatt synthesiser on continuous phase.
//
// The web app runs a minified build of chdh/klatt-syn. That kernel is pitch-synchronous: it
// rounds the period to `round(sr / f0)` samples and rebuilds every per-period parameter at that
// boundary, which quantises the rendered pitch to a staircase — about 6 cents at 150 Hz and 24
// cents at 600 Hz. For a transcription player, whose entire job is to reproduce a pitch contour,
// that is not acceptable, so the glottal source here runs on an accumulated phase instead, using
// the closed form of KLGLOTT88 derived in the Python port
// (autotranscribe-synth-loss/src/atsl/synth/source.py):
//
//     g(x) = (5/3)x − (5/2)x² − (5/2)x/L      on x = frac/ρ ∈ [0, 1), zero on the closed phase
//
// which is the continuum limit of the kernel's double integrator, with the O(1/L) term kept.
// Everything downstream — flutter, breathiness, the low-passed aspiration, the six-resonator
// cascade and the output low-pass — follows klatt-syn's coefficients exactly.
//
// Parameters come from Synths.vue's own defaults for the worklet: F4..F6 = 3168/4135/5020 Hz
// with bandwidths 102/816/596, cascadeVoicingDb 0, breathinessDb −25, cascadeAspirationDb −25,
// cascadeAspirationMod 0.5, openPhaseRatio 0.7, flutterLevel 0.15. The parallel branch, the
// nasal formant and antiformant, and frication are all disabled there, so they are not ported.
//
// Voice presets (setVoice): the four render parameters of a voice preset from the two-pass
// Klatt predictor (HAI-Res/autotranscribe-synth-loss, src/atsl/preset.py `apply_voice`):
// open phase replaces 0.7; tilt is klatt-syn's tiltFilter (LpFilter1 at 3 kHz, gain −tiltDb,
// on the glottal source, as klatt_kernel_v4 and the worklet's tiltDb); tract scale multiplies
// F1–F6; bandwidth scale multiplies B1–B3. The neutral voice (0.7, 0, 1, 1) is the voice above
// unchanged.
//
// Syllables (startNote with consonants, setSyllable): a sung syllable's onset and coda consonants
// are gestures on the same voice, Klatt-style: a closure (voicing off, or a low voice bar), a burst
// and frication (noise through one place resonator, added after the cascade), aspiration (the
// aspiration noise raised through the cascade), a nasal murmur (F1 pulled to 270 Hz, the upper
// formants damped), and formant transitions from the consonant's locus into the vowel and from
// the vowel into the coda's locus. All of it is a function of musical time inside the segment
// (seconds since its start, seconds to its end), never of a counter, so a render does not depend
// on the buffer size. A segment with no consonant and no formant track renders exactly as before.

#ifndef IDTAP_VOICE_KLATT_H
#define IDTAP_VOICE_KLATT_H

#include "../dsp_util.h"
#include "idtap_dsp.h"

namespace idtap {

class KlattVoice {
public:
    void init(double sampleRate);
    void reset();

    /// Start of a note: latch the vowel and restart the 300 ms onglide.
    void startNote(int32_t vowelIndex);
    /// The same, with the syllable's consonants (either may be null or kind 0).
    /// `syllableBefore` > 0: this note continues a syllable that began that many seconds ago, so the
    /// vowel's onglide carries on instead of restarting.
    /// `next` is the following syllable's onset when it starts inside this note (legato), and
    /// `anticipated` says this syllable's own onset began inside the note before.
    void startNote(int32_t vowelIndex, const idtap_consonant* onset, const idtap_consonant* coda,
                   double syllableBefore = 0, const idtap_consonant* next = nullptr, bool anticipated = false);

    /// Where this sub-block sits in its segment: `sinceStart`/`toEnd` at its first frame and
    /// `midSinceStart`/`midToEnd` at the middle of its musical cell (formants follow that one),
    /// `dt` musical seconds per frame; `formants` = the segment's F1..F3 there, or null for the
    /// vowel table. Call before beginSubBlock.
    void setSyllable(double sinceStart, double toEnd, double midSinceStart, double midToEnd, double dt,
                     const double* formants);

    /// Per sub-block. `gain` is the score automation × the silence-edge envelope;
    /// `advanceFrames` is how far the 300 ms onglide moves, which is the frames actually
    /// rendered rather than the width of the musical grid cell (see KSVoice).
    void beginSubBlock(double f0Hz, float gain, int32_t advanceFrames);

    /// The voice preset (see the header). Cheap when nothing changed, so the engine calls it
    /// every sub-block. Values are clamped to sane ranges.
    void setVoice(double openPhase, double tiltDb, double tractScale, double bandwidthScale);

    /// `index` is the absolute musical sample index; the noise sources are functions of it, so a
    /// loop pass reproduces the one before it.
    float process(int64_t index);

private:
    static constexpr double kOpenPhaseRatio = 0.7;   // the neutral voice's open phase
    static constexpr double kFlutterLevel = 0.15;
    static constexpr double kBreathinessDb = -25.0;
    static constexpr double kAspirationDb = -25.0;
    static constexpr double kAspirationMod = 0.5;
    // Fixed gain in place of klatt-syn's offline RMS normalisation (agcRmsLevel 0.18), which
    // needs the whole signal in hand. Calibrated so a sustained /a/ sits near that RMS; see
    // Sources/IDTAPAudio/HANDOFF.md.
    static constexpr double kTrim = 0.055;

    double sr_ = 48000;
    double phase_ = 0;            // accumulated glottal phase, in cycles
    double f0_ = 220;
    float gain_ = 0;
    double flutterPhaseSeconds_ = 0;

    // Formant state: the onglide runs from start_[] to end_[] over 300 ms.
    double startSet_[6] = {620, 1220, 2550, 80, 50, 140};
    double endSet_[6] = {620, 1220, 2550, 80, 50, 140};
    int32_t onglidePos_ = 0;
    int32_t onglideLen_ = 14400;

    Resonator formant_[6];
    Resonator outputLp_;

    // Voice preset.
    double openPhase_ = kOpenPhaseRatio;
    double tiltDb_ = 0, tractScale_ = 1, bandwidthScale_ = 1;
    bool tiltOn_ = false;
    double tiltA_ = 1, tiltB_ = 0, tiltY1_ = 0;
    double aspirationState_ = 0;
    double aspirationA_ = 0, aspirationB_ = 0;

    // Syllable articulation.
    struct Art { double av = 1, fric = 0, asp = 0, w = 0; int mode = 0; const idtap_consonant* c = nullptr; };
    Art articulation(double sinceStart, double toEnd) const;
    idtap_consonant onset_{}, coda_{}, next_{};
    double onsetLead_ = 0;          // seconds of the onset already sung before the syllable began
    static double lead(const idtap_consonant& c);
    static Art onsetGesture(const idtap_consonant& c, double t, double* end);
    bool artic_ = false;            // the segment has a consonant
    bool hasTrack_ = false;
    double track_[3] = {0, 0, 0};
    double since_ = 0, toEnd_ = 1e9, midSince_ = 0, midToEnd_ = 1e9, dt_ = 0;
    double avS_ = 1, fricS_ = 0, aspS_ = 0;      // smoothed levels
    double smooth_ = 1, smoothFast_ = 1;
    double fricPrev_ = 0, fricHz_ = 0, fricBw_ = 0;
    Resonator fric_;
    // Once a track sings syllables: formants slide to their targets (no steps at a vowel change or a
    // closure) and the glottal pulse's DC is removed, so switching the voicing does not thump.
    bool syllabic_ = false;
    bool slewInit_ = false;
    double fS_[3] = {0, 0, 0}, bwS_[3] = {0, 0, 0}, dampS_ = 1;
    double slew_ = 1;
    double dcState_ = 0, dcCoef_ = 0;
    double gainS_ = 0, gainSmooth_ = 1;

    void updateFormants();
};

} // namespace idtap

#endif // IDTAP_VOICE_KLATT_H
