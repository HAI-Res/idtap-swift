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

#ifndef IDTAP_VOICE_KLATT_H
#define IDTAP_VOICE_KLATT_H

#include "../dsp_util.h"

namespace idtap {

class KlattVoice {
public:
    void init(double sampleRate);
    void reset();

    /// Start of a note: latch the vowel and restart the 300 ms onglide.
    void startNote(int32_t vowelIndex);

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

    void updateFormants();
};

} // namespace idtap

#endif // IDTAP_VOICE_KLATT_H
