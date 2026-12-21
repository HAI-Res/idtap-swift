// engine.cpp — the one sample clock.
//
// Everything the app hears is produced here: the synthesised parts of the score, the metronome,
// the tuning drones, auditions, and the streamed recording, all advanced by one render callback
// against one musical-time position. There is no node graph and no parameter timeline; a voice
// is asked for a frequency and a gain once per sub-block and interpolates in between.
//
// Threading, in full:
//   • idtap_engine_render runs on the audio thread. It allocates nothing, locks nothing, and
//     frees nothing. Every buffer it touches was sized at create() or at set_score().
//   • Every other entry point runs on one control thread. Things that must land in order at a
//     block boundary (score swaps, seeks, auditions) go through an SPSC command queue; things
//     that are just values (gains, speed, transposition) are relaxed atomics.
//   • A replaced Program is handed back to the control thread through a second SPSC queue and
//     deleted there, on the next control call. Nothing is ever deleted on the audio thread.
//
// Sub-blocks are anchored to musical time, not to the output block: a sub-block ends at the next
// multiple of 32 musical frames. So a render is bit-identical however the caller carves it up —
// the offline renderer in the tests and the device callback produce the same samples — and, with
// the loop points snapped to whole musical frames, so does every pass of a loop.

#include "idtap_dsp.h"

#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "commands.h"
#include "dsp_util.h"
#include "ring.h"
#include "score.h"
#include "stretch/signalsmith-stretch.h"
#include "voices/chikari.h"
#include "voices/ks.h"
#include "voices/sarangi.h"
#include "vocal_ring.h"
#include "voices/sine.h"
#include "voices/woodblock.h"

using namespace idtap;

namespace {

constexpr int kMaxTracks = 32;
constexpr int kMaxStrings = 4;
constexpr int kMaxTuning = 16;
constexpr int kMusicalSubBlock = 32;      // musical frames per sub-block
constexpr int kMaxSubBlockFrames = 256;   // output frames, at the slowest supported speed
constexpr int kMaxEventsPerSubBlock = 16;

// Per-instrument output trims. The web app's mixer applies outGain × 0.707 and a set of
// per-track "ext" gains that live in the UI, none of which reach the Score; these constants
// stand in for that chain and put a full-gain note comfortably below clipping. Measured, not
// guessed — see Sources/IDTAPAudio/HANDOFF.md.
constexpr float kSitarTrim = 0.40f;
constexpr float kChikariTrim = 0.24f;
constexpr float kSarangiTrim = 0.55f;
// The Klatt voice (idtap-klatt) at full gain is about 0.7 rms; this puts it where the engine's own
// voice used to sit: equal rms on two real pieces (Babul Mora 0.038, a Cantonese song 0.021). The web
// app's vocal chain is 7 dB hotter (its trim is 0.12), as it was before the voices were shared.
constexpr float kVocalTrim = 0.052f;
/// After the voice's stream has been missing (a jump it has not caught up with), fade back in over this.
constexpr double kVocalFadeIn = 0.005;
constexpr float kTuningMaster = 0.25f;
// The woodblock sums two oscillators under one envelope, so a vibhag click reaches 2 x 0.6
// before anything else touches it — enough to clip on its own at unity gains. The web app's
// metronome bus carries a gain that never reaches the Score; this stands in for it.
constexpr float kMetronomeTrim = 0.5f;

/// The silence-edge envelope both the sarangi and the voice use: 10 ms in, 10 ms out.
constexpr double kEdgeFade = 0.01;

struct PendingStrike {
    double time = 0;
    int string = 0;
    float amp = 0;
    int64_t seed = 0;
};

struct StringVoice {
    KSVoice ks;
    SarangiVoice sarangi;
    size_t segCursor = 0;
    size_t artCursor = 0;
    size_t startedSegment = static_cast<size_t>(-1);
    // The sarangi's last sounding frequency and gain: held through silence so the loop rings out.
    double sarangiHoldHz = 0;
    float sarangiHoldGain = 0;
};

struct TrackVoice {
    int32_t instrument = IDTAP_INSTRUMENT_SITAR;
    std::vector<StringVoice> strings;
    bool hasChikari = false;
    ChikariVoice chikari;
    size_t strumCursor = 0;
    PendingStrike pending[16];
    int pendingCount = 0;
};

/// A score and the voices sized for it, built together on the control thread so the audio thread
/// never has to allocate when the piece changes.
struct Program {
    ScoreData score;
    std::vector<TrackVoice> tracks;
};

/// A rendered audition (the vocal voice): played once, then handed back to the control thread.
struct AuditionClip {
    std::vector<float> samples;
};

inline double log2ToHz(float logFreq) { return std::exp2(static_cast<double>(logFreq)); }

} // namespace

// ---------------------------------------------------------------------------------------------

struct idtap_engine {
    double sampleRate = 48000;
    int32_t maxBlock = 1024;

    CommandQueue<128> commands;      // control → audio
    CommandQueue<64> retired;        // audio → control (Program* to delete)

    Program* program = nullptr;      // audio thread only

    // Transport. `musicalFrames` is the position in musical samples and may be fractional when
    // the speed is not 1; it is the single source of truth for where everything is.
    double musicalFrames = 0;
    std::atomic<double> musicalTimeOut{0};
    std::atomic<int32_t> playingFlag{0};   // mirrors the transport for the UI, set on both threads
    bool playing = false;

    std::atomic<double> speed{1.0};
    std::atomic<double> transposeRatio{1.0};
    bool loopEnabled = false;
    double loopStartFrames = 0;
    double loopEndFrames = 0;

    // Mix, written by the control thread and read by the audio thread.
    std::atomic<float> trackGain[kMaxTracks];
    std::atomic<float> stringGain[kMaxTracks][kMaxStrings];
    std::atomic<float> chikariGain[kMaxTracks];
    std::atomic<float> recordingGain{1.0f};
    std::atomic<float> metronomeGain{1.0f};
    std::atomic<int32_t> metronomeEnabled{0};
    std::atomic<float> tuningGain[kMaxTuning];
    std::atomic<float> masterGain{1.0f};
    // The gains above as the audio thread applies them: each glides to its atomic (Glide), so
    // a slider that jumps does not click (#25). Audio thread only.
    Glide stringGlide[kMaxTracks][kMaxStrings];   // track gain x string gain
    Glide chikariGlide[kMaxTracks];               // track gain x chikari gain
    Glide recordingGlide, metronomeGlide, masterGlide;
    Glide tuningGlide[kMaxTuning];
    std::atomic<float> peak{0};
    // Pan per track and for the recording, -1 (left) .. 1 (right), a balance law: the far
    // side is turned down, the near side kept, so the centre is unity.
    std::atomic<float> trackPan[kMaxTracks];
    std::atomic<float> recordingPan{0.0f};
    // Channel meters: the audio thread gathers each block's peak (pre-master) in the *Acc
    // fields, then raises the published ones; idtap_engine_take_peaks reads and clears them.
    float trackPeakAcc[kMaxTracks] = {};
    float recordingPeakAcc = 0;
    std::atomic<float> trackPeak[kMaxTracks];
    std::atomic<float> recordingPeak{0.0f};

    // Global voices.
    Metronome metronome;
    size_t pulseCursor = 0;
    SineVoice tuning[kMaxTuning];

    KSVoice auditionKs;
    SarangiVoice auditionSarangi;
    AuditionClip* auditionClip = nullptr;    // audio thread only
    size_t auditionClipPos = 0;
    int32_t auditionInstrument = -1;
    double auditionFreq = 220;
    int32_t auditionRemaining = 0;
    int32_t auditionTotal = 0;

    // Recording stream.
    RecordingRing recording;
    std::atomic<int64_t> recordingWanted{-1};
    std::atomic<int64_t> recordingLength{0};
    std::vector<float> recScratchL, recScratchR;

    // Time-stretch / pitch-shift for the recording (Signalsmith Stretch, MIT). Engaged only when
    // speed != 1 or transposition != 0; otherwise the recording is copied straight through so the
    // common case costs nothing and stays sample-exact. Seeded so renders are deterministic.
    signalsmith::stretch::SignalsmithStretch<float> stretch{12345L};
    bool stretchActive = false;
    double stretchInputPos = 0;      // musical frame of the next input sample to feed
    double stretchInputAcc = 0;      // fractional input frames carried between sub-blocks
    double stretchRatioApplied = 1.0;
    std::vector<float> stretchInL, stretchInR, stretchOutL, stretchOutR;
    int32_t readRecordingInto(int64_t first, float* l, float* r, int32_t n);
    void recordingJump(int64_t position);

    // Vocal tracks: the Klatt voice, rendered ahead by the Swift side into one ring a track (see
    // idtap_dsp.h "Vocal tracks"). `vocalGen`/`vocalPass`/`vocalOffset` say which stretch of
    // playback the audio thread is in and how many output frames of it have gone by; the state the
    // writer needs is published under a sequence count it can read consistently.
    VocalRing vocalRing[kMaxTracks];
    uint32_t vocalGen = 0, vocalPass = 0, vocalSerial = 0;
    int64_t vocalOffset = 0;
    double vocalSpeed = 1.0, vocalRatio = 1.0;     // the rate the current generation was announced with
    float vocalFade[kMaxTracks] = {};              // 0 = the stream was missing, 1 = fully in
    // Leaving a stream. On a jump the next few milliseconds of the stream being left are kept and
    // faded out under whatever comes next (`vocalTail`). When only the material changed (an edit, a
    // voice preset: VocalRestart) the track goes on playing the old stream (`vocalOld*`) until the new
    // one is far enough ahead (`vocalHandoverFrames`), then crossfades; so an edit is neither a hole
    // nor a step in a sounding note.
    static constexpr int32_t kVocalTailMax = 1024;
    float vocalTail[kMaxTracks][kVocalTailMax] = {};
    int32_t vocalTailLen[kMaxTracks] = {}, vocalTailPos[kMaxTracks] = {};
    bool vocalOld[kMaxTracks] = {};                // still on the stream of before the restart
    uint32_t vocalOldGen[kMaxTracks] = {}, vocalOldPass[kMaxTracks] = {};
    int64_t vocalOldOffset[kMaxTracks] = {};
    int32_t vocalOldLeft[kMaxTracks] = {};         // frames before giving up on the new stream
    int32_t vocalTailFrames() const {
        const int32_t n = static_cast<int32_t>(kVocalFadeIn * sampleRate);
        return n < 1 ? 1 : (n > kVocalTailMax ? kVocalTailMax : n);
    }
    /// How far ahead of the playhead the new stream has to reach before a track leaves the old one
    /// for it: the tail plus a whole callback, during which the writer may add nothing. Less than
    /// what the writer keeps ahead, so it can be met.
    int32_t vocalHandoverFrames() const {
        const int32_t n = vocalTailFrames() + maxBlock;
        const int32_t most = (VocalRing::kAheadChunks - 2) * VocalRing::kChunkFrames;
        return n > most ? most : n;
    }
    // The sub-block being rendered ends a loop pass. The writer works out each pass's length in one
    // step and the audio thread by adding sub-blocks up, so at some speeds they differ by a frame:
    // a stream one frame short there has its last sample held (`vocalLast`), one frame long loses it.
    bool vocalPassEnd = false;
    float vocalLast[kMaxTracks] = {};
    bool isVocalTrack(size_t ti) const;
    void vocalKeepTail(size_t ti);
    // What the writer needs to know (idtap_vocal_state), published as a seqlock: `vocalSeq` is odd
    // while the audio thread writes. The fields are atomics, so a reader racing a write reads
    // defined (if mixed) values and the sequence count tells it to read again.
    std::atomic<uint32_t> vocalSeq{0};
    struct VocalPub {
        std::atomic<uint32_t> generation{0}, serial{0};
        std::atomic<double> start{0}, speed{1}, ratio{1}, loopStart{0}, loopEnd{0};
        std::atomic<int32_t> loopEnabled{0};
    } vocalPub;
    static_assert(std::atomic<double>::is_always_lock_free && std::atomic<uint32_t>::is_always_lock_free,
                  "the vocal state is written on the audio thread");
    std::vector<float> vocalScratch;
    void vocalJump(bool sameTransport = false);
    void vocalSyncRate();

    // Sub-block scratch.
    std::vector<float> subL, subR;

    double lowPassHz = 1760;   // piece fundamental × 8, from the score's first tuning tone

    // ---- helpers (audio thread) ----

    void applySeek(double seconds);
    void resetVoices();
    void resetCursors();
    void processCommands();
    void renderSubBlock(float* outL, float* outR, int32_t frames, double startFrames,
                        double sp, double cellEndFrames);
    void renderRecording(float* outL, float* outR, int32_t frames, double startFrames, double sp);

    // ---- helpers (control thread) ----
    void reclaim();
};

namespace {

/// True when `b` has the same tracks, instruments and strings as `a`, so the sounding state of
/// a's voices can carry over to b. An edit changes segments, never this shape.
bool voicesCompatible(const Program& a, const Program& b) {
    if (a.tracks.size() != b.tracks.size()) return false;
    for (size_t i = 0; i < a.tracks.size(); ++i) {
        const TrackVoice& x = a.tracks[i];
        const TrackVoice& y = b.tracks[i];
        if (x.instrument != y.instrument || x.strings.size() != y.strings.size() ||
            x.hasChikari != y.hasChikari) return false;
    }
    return true;
}

/// Moves the sounding state (delay lines, filters, envelopes, the held sarangi pitch) of every
/// voice from `from` into `to`. Swaps, so nothing is allocated or freed on the audio thread.
void carryVoices(Program& from, Program& to) {
    for (size_t i = 0; i < to.tracks.size(); ++i) {
        TrackVoice& src = from.tracks[i];
        TrackVoice& dst = to.tracks[i];
        for (size_t s = 0; s < dst.strings.size(); ++s) {
            std::swap(src.strings[s].ks, dst.strings[s].ks);
            std::swap(src.strings[s].sarangi, dst.strings[s].sarangi);
            dst.strings[s].sarangiHoldHz = src.strings[s].sarangiHoldHz;
            dst.strings[s].sarangiHoldGain = src.strings[s].sarangiHoldGain;
        }
        if (dst.hasChikari) {
            std::swap(src.chikari, dst.chikari);
            const ChikariPart& part = to.score.tracks[i].chikari;
            dst.chikari.setFrequencies(part.frequencies, part.frequencyCount);
        }
    }
}

void resetTrackVoices(TrackVoice& tv, double sr) {
    for (auto& s : tv.strings) {
        s.ks.reset();
        s.sarangi.reset();
        s.startedSegment = static_cast<size_t>(-1);
        s.sarangiHoldHz = 0;
        s.sarangiHoldGain = 0;
    }
    if (tv.hasChikari) tv.chikari.reset();
    tv.pendingCount = 0;
    (void)sr;
}

/// Amplitude envelope at the edges of a non-silent segment: fade in over 10 ms when the segment
/// follows silence, fade out over the last 10 ms when silence follows it (Synths.vue:892-960 for
/// the sarangi's BowGain, :1052-1058 for the voice's envGain).
float edgeEnvelope(const Segment& seg, double t) {
    float e = 1.0f;
    if (seg.fromSilence) {
        const double d = t - seg.start;
        if (d < kEdgeFade) e *= static_cast<float>(d < 0 ? 0.0 : d / kEdgeFade);
    }
    if (seg.toSilence) {
        const double d = seg.end() - t;
        if (d < kEdgeFade) e *= static_cast<float>(d < 0 ? 0.0 : d / kEdgeFade);
    }
    return e;
}

} // namespace

// ---------------------------------------------------------------------------------------------
// Transport helpers

void idtap_engine::resetVoices() {
    if (program) for (auto& tv : program->tracks) resetTrackVoices(tv, sampleRate);
    metronome.reset();
    auditionKs.reset();
    auditionSarangi.reset();
    auditionRemaining = 0;
    auditionInstrument = -1;
}

void idtap_engine::resetCursors() {
    if (!program) return;
    const double t = musicalFrames / sampleRate;
    for (size_t ti = 0; ti < program->tracks.size(); ++ti) {
        TrackVoice& tv = program->tracks[ti];
        const Track& track = program->score.tracks[ti];
        for (size_t si = 0; si < tv.strings.size(); ++si) {
            tv.strings[si].segCursor = track.strings[si].indexAt(t);
            tv.strings[si].artCursor = 0;
            tv.strings[si].startedSegment = static_cast<size_t>(-1);
        }
        if (tv.hasChikari) {
            const auto& strums = track.chikari.strums;
            size_t lo = 0, hi = strums.size();
            while (lo < hi) {
                const size_t mid = (lo + hi) / 2;
                if (strums[mid].time < t) lo = mid + 1; else hi = mid;
            }
            tv.strumCursor = lo;
        }
        tv.pendingCount = 0;
    }
    pulseCursor = program->score.pulseIndexAt(t);
}

void idtap_engine::applySeek(double seconds) {
    if (seconds < 0) seconds = 0;
    musicalFrames = std::round(seconds * sampleRate);
    musicalTimeOut.store(musicalFrames / sampleRate, std::memory_order_relaxed);
    resetVoices();
    resetCursors();
    recordingJump(static_cast<int64_t>(musicalFrames));
    vocalJump();
}

bool idtap_engine::isVocalTrack(size_t ti) const {
    if (!program || ti >= program->tracks.size() || ti >= kMaxTracks) return false;
    const int32_t inst = program->tracks[ti].instrument;
    return inst == IDTAP_INSTRUMENT_VOCAL_MALE || inst == IDTAP_INSTRUMENT_VOCAL_FEMALE;
}

/// Keep the next few milliseconds of the stream track `ti` is on, to fade out under what follows.
void idtap_engine::vocalKeepTail(size_t ti) {
    const bool old = vocalOld[ti];
    const uint64_t tag = (static_cast<uint64_t>(old ? vocalOldGen[ti] : vocalGen) << 32) | (old ? vocalOldPass[ti] : vocalPass);
    const int32_t n = vocalTailFrames();
    std::memset(vocalTail[ti], 0, sizeof(float) * static_cast<size_t>(n));
    const int32_t got = vocalFade[ti] > 0 ? vocalRing[ti].read(tag, old ? vocalOldOffset[ti] : vocalOffset, vocalTail[ti], n) : 0;
    const float level = vocalFade[ti];
    for (int32_t i = 0; i < got; ++i) vocalTail[ti][i] *= level;
    vocalTailLen[ti] = got;
    vocalTailPos[ti] = 0;
}

/// The vocal stream has to start again from the playhead: the transport jumped or changed rate, or
/// (`sameTransport`) the writer has new material for where we are. A new generation. Audio thread.
///
/// On a jump the stream being left fades out over a few milliseconds and the rings are emptied, so
/// the writer can fill them for the new place at once (also while paused, when nothing reads them).
/// With new material and the transport where it was, a sounding track stays on the old stream until
/// the new one is there (see renderSubBlock).
void idtap_engine::vocalJump(bool sameTransport) {
    for (size_t ti = 0; ti < kMaxTracks; ++ti) {
        if (!isVocalTrack(ti)) { vocalOld[ti] = false; vocalTailLen[ti] = 0; continue; }
        if (sameTransport && playing) {
            if (!vocalOld[ti]) {                       // (already waiting: stay on the older stream)
                vocalOld[ti] = true;
                vocalOldGen[ti] = vocalGen;
                vocalOldPass[ti] = vocalPass;
                vocalOldOffset[ti] = vocalOffset;
            }
            vocalOldLeft[ti] = static_cast<int32_t>(0.25 * sampleRate);
        } else {
            if (playing) vocalKeepTail(ti); else vocalTailLen[ti] = 0;
            vocalOld[ti] = false;
            vocalFade[ti] = 0;
            vocalRing[ti].drop();
        }
    }
    ++vocalGen;
    vocalPass = 0;
    vocalOffset = 0;
    vocalSpeed = speed.load(std::memory_order_relaxed);
    vocalRatio = transposeRatio.load(std::memory_order_relaxed);
    // Sequentially consistent stores throughout: the odd count is ordered before every field and
    // the even one after, for any reader. Lock-free, no allocation.
    const uint32_t seq = vocalSeq.load();
    vocalSeq.store(seq + 1);                                      // odd: being written
    vocalPub.generation.store(vocalGen);
    vocalPub.serial.store(vocalSerial);
    vocalPub.start.store(musicalFrames / sampleRate);
    vocalPub.speed.store(vocalSpeed);
    vocalPub.ratio.store(vocalRatio);
    vocalPub.loopEnabled.store(loopEnabled ? 1 : 0);
    vocalPub.loopStart.store(loopStartFrames / sampleRate);
    vocalPub.loopEnd.store(loopEndFrames / sampleRate);
    vocalSeq.store(seq + 2);
}

/// The voice was rendered ahead at a speed and a transposition: a change to either restarts it.
void idtap_engine::vocalSyncRate() {
    if (speed.load(std::memory_order_relaxed) != vocalSpeed ||
        transposeRatio.load(std::memory_order_relaxed) != vocalRatio || vocalGen == 0)
        vocalJump();
}

/// The recording reader's position is about to change discontinuously — a seek, a loop wrap,
/// the stretcher's lookahead being abandoned for the plain path, a new recording. Every such
/// jump goes through here, because the streaming thread has no other way of knowing: it decodes
/// forwards from wherever it was until told otherwise, and the ring only ever hands the reader
/// frames at the position it asks for. Announce the position, forget the stretcher's priming,
/// and free the ring so the streamer has somewhere to put the new data at once rather than as
/// playback drains the old a block at a time.
void idtap_engine::recordingJump(int64_t position) {
    if (position < 0) position = 0;
    stretchActive = false;
    recordingWanted.store(position, std::memory_order_release);
    recording.dropStale(position);
}

void idtap_engine::processCommands() {
    Command c;
    while (commands.pop(c)) {
        switch (c.type) {
            case CommandType::SetProgram: {
                Program* old = program;
                program = static_cast<Program*>(c.ptr);
                // An edit during playback used to restart every voice: a click on each edit and
                // a plucked note cut dead. When the shape is unchanged the voices carry over and
                // the note under the playhead follows the new contour instead.
                const bool carry = playing && old && program && voicesCompatible(*old, *program);
                if (carry) carryVoices(*old, *program);
                if (old) {
                    Command back;
                    back.type = CommandType::SetProgram;
                    back.ptr = old;
                    retired.push(back);   // deleted on the control thread
                }
                lowPassHz = 1760;
                if (program && !program->score.tuning.empty() && program->score.tuning[0] > 20)
                    lowPassHz = program->score.tuning[0] * 8.0;
                if (program) {
                    for (auto& tv : program->tracks)
                        for (auto& s : tv.strings) s.ks.setLowPassHz(lowPassHz);
                    const double ratio = transposeRatio.load(std::memory_order_relaxed);
                    for (size_t ti = 0; ti < program->tracks.size(); ++ti)
                        if (program->tracks[ti].hasChikari)
                            program->tracks[ti].chikari.setRatio(ratio);
                }
                if (!carry) resetVoices();
                resetCursors();
                if (carry) {
                    // The segment under the playhead has already started: do not restart its
                    // note (a vowel's onglide) as if the playhead had just arrived.
                    const double t = musicalFrames / sampleRate;
                    for (size_t ti = 0; ti < program->tracks.size(); ++ti)
                        for (size_t si = 0; si < program->tracks[ti].strings.size(); ++si) {
                            StringVoice& sv = program->tracks[ti].strings[si];
                            const auto& segs = program->score.tracks[ti].strings[si].segments;
                            if (sv.segCursor < segs.size()) {
                                const Segment& seg = segs[sv.segCursor];
                                if (!seg.silent && t >= seg.start && t < seg.end())
                                    sv.startedSegment = sv.segCursor;
                            }
                        }
                }
                break;
            }
            case CommandType::Seek:
                applySeek(c.a);
                break;
            case CommandType::Play:
                playing = true;
                break;
            case CommandType::Pause:
                playing = false;
                break;
            case CommandType::SetLoop:
                loopEnabled = c.i != 0;
                // Snapped to whole musical frames so a loop is an exact number of samples long
                // and every pass reproduces the one before it.
                loopStartFrames = std::round(c.a * sampleRate);
                if (loopStartFrames < 0) loopStartFrames = 0;   // -1 is the "none" sentinel
                loopEndFrames = std::round(c.b * sampleRate);
                if (loopEndFrames <= loopStartFrames) loopEnabled = false;
                vocalJump();   // the voice is rendered ahead across the loop's wrap: it has to know the loop
                break;
            case CommandType::Audition:
                auditionInstrument = c.i;
                auditionFreq = c.a > 0 ? c.a : 220;
                auditionTotal = static_cast<int32_t>(c.b * sampleRate);
                if (auditionTotal < 1) auditionTotal = 1;
                auditionRemaining = auditionTotal;
                switch (auditionInstrument) {
                    case IDTAP_INSTRUMENT_SITAR:
                        auditionKs.reset();
                        auditionKs.setLowPassHz(lowPassHz);
                        auditionKs.pluck(static_cast<int64_t>(auditionFreq * 1000.0), 0.5f);
                        break;
                    case IDTAP_INSTRUMENT_SARANGI:
                        auditionSarangi.reset();
                        break;
                    default:
                        auditionRemaining = 0;   // the vocal voice is auditioned as a clip (AuditionPcm)
                        break;
                }
                break;
            case CommandType::AuditionPcm: {
                if (auditionClip) {
                    Command back;
                    back.type = CommandType::AuditionPcm;
                    back.ptr = auditionClip;
                    retired.push(back);
                }
                auditionClip = static_cast<AuditionClip*>(c.ptr);
                auditionClipPos = 0;
                auditionRemaining = 0;
                break;
            }
            case CommandType::VocalRestart:
                vocalSerial = static_cast<uint32_t>(c.i);
                vocalJump(c.a == 0);       // c.a != 0: a reset, nothing of the old stream is kept
                break;
            case CommandType::RecordingReset:
                // A new recording is behind the ring. What it holds was decoded from the old
                // one at positions that are still valid, so it has to go here, on the reader's
                // side; the new streamer pushes nothing until the jump below tells it where.
                recording.dropAll();
                recordingJump(static_cast<int64_t>(musicalFrames));
                break;
            case CommandType::None:
                break;
        }
    }
}

void idtap_engine::reclaim() {
    Command c;
    while (retired.pop(c)) {
        if (c.type == CommandType::AuditionPcm) delete static_cast<AuditionClip*>(c.ptr);
        else delete static_cast<Program*>(c.ptr);
    }
}

// ---------------------------------------------------------------------------------------------
// Recording

int32_t idtap_engine::readRecordingInto(int64_t first, float* l, float* r, int32_t n) {
    std::memset(l, 0, sizeof(float) * static_cast<size_t>(n));
    std::memset(r, 0, sizeof(float) * static_cast<size_t>(n));
    if (first < 0) {
        const int64_t skip = -first;
        if (skip >= n) return 0;
        return recording.read(0, l + skip, r + skip, static_cast<int32_t>(n - skip));
    }
    return recording.read(first, l, r, n);
}

void idtap_engine::renderRecording(float* outL, float* outR, int32_t frames,
                                   double startFrames, double sp) {
    if (!recording.allocated() || frames <= 0) return;
    const int64_t total = recordingLength.load(std::memory_order_relaxed);
    if (total <= 0) { stretchActive = false; return; }
    float g0, dg;
    recordingGlide.advance(recordingGain.load(std::memory_order_relaxed), frames, sampleRate, g0, dg);
    const float pan = recordingPan.load(std::memory_order_relaxed);
    const float pL = pan > 0 ? 1.0f - pan : 1.0f, pR = pan < 0 ? 1.0f + pan : 1.0f;
    float& rp = recordingPeakAcc;
    const double ratio = transposeRatio.load(std::memory_order_relaxed);
    const bool useStretch = std::fabs(sp - 1.0) > 1e-9 || std::fabs(ratio - 1.0) > 1e-9;

    if (!useStretch) {
        const int64_t first = static_cast<int64_t>(std::floor(startFrames));
        if (stretchActive) {
            // The stretched reader ran inputLatency + speed × outputLatency frames ahead of the
            // transport, and the ring has already handed those frames over. Reading at the
            // transport again is a jump backwards, and has to be announced like any other.
            recordingJump(first);
        }
        if (first >= total) return;
        int64_t need = frames + 2;
        if (need > static_cast<int64_t>(recScratchL.size())) need = static_cast<int64_t>(recScratchL.size());
        readRecordingInto(first, recScratchL.data(), recScratchR.data(), static_cast<int32_t>(need));
        for (int32_t i = 0; i < frames; ++i) {
            const double pos = startFrames + static_cast<double>(i) - static_cast<double>(first);
            const int64_t idx = static_cast<int64_t>(pos);
            if (idx < 0 || idx + 1 >= need) continue;
            const float f = static_cast<float>(pos - static_cast<double>(idx));
            const size_t j = static_cast<size_t>(idx);
            const float g = g0 + dg * static_cast<float>(i);
            const float yl = (recScratchL[j] * (1.0f - f) + recScratchL[j + 1] * f) * g * pL;
            const float yr = (recScratchR[j] * (1.0f - f) + recScratchR[j + 1] * f) * g * pR;
            outL[i] += yl;
            outR[i] += yr;
            if (std::fabs(yl) > rp) rp = std::fabs(yl);
            if (std::fabs(yr) > rp) rp = std::fabs(yr);
        }
        return;
    }

    // ---- stretched path ----
    if (frames > kMaxSubBlockFrames) frames = kMaxSubBlockFrames;
    if (std::fabs(ratio - stretchRatioApplied) > 1e-12) {
        stretch.setTransposeFactor(static_cast<float>(ratio));
        stretchRatioApplied = ratio;
    }
    float* ins[2] = { stretchInL.data(), stretchInR.data() };
    float* outs[2] = { stretchOutL.data(), stretchOutR.data() };

    if (!stretchActive) {
        // Prime so that the first sample process() returns lines up with startFrames: feed the
        // stretcher inputLatency + speed × outputLatency frames starting at the current position.
        int primeLen = stretch.outputSeekLength(static_cast<float>(sp));
        if (primeLen < 1) primeLen = 1;
        if (primeLen > static_cast<int>(stretchInL.size())) primeLen = static_cast<int>(stretchInL.size());
        const int64_t first = static_cast<int64_t>(std::floor(startFrames));
        if (first >= total) return;
        // Prime only once the ring can actually supply the frames. Right after a seek or a loop
        // wrap the ring has just been emptied and the streamer has not refilled it yet; priming
        // on the zeros it returns would put the input position past frames that arrive a few
        // milliseconds later, and they would then be dropped as stale — a ~100 ms hole on
        // every jump. Nothing is lost by waiting: `read` releases only what is behind `first`.
        int64_t need = total - first;
        if (need > primeLen) need = primeLen;
        const int32_t got = readRecordingInto(first, ins[0], ins[1], primeLen);
        if (got < need) return;
        stretch.outputSeek(ins, primeLen);
        stretchInputPos = static_cast<double>(first) + primeLen;
        stretchInputAcc = 0;
        stretchActive = true;
    }

    stretchInputAcc += static_cast<double>(frames) * sp;
    int nIn = static_cast<int>(std::floor(stretchInputAcc));
    stretchInputAcc -= nIn;
    if (nIn > static_cast<int>(stretchInL.size())) nIn = static_cast<int>(stretchInL.size());
    if (nIn > 0) {
        readRecordingInto(static_cast<int64_t>(std::llround(stretchInputPos)), ins[0], ins[1], nIn);
        stretchInputPos += nIn;
    }
    stretch.process(ins, nIn, outs, frames);
    for (int32_t i = 0; i < frames; ++i) {
        const float g = g0 + dg * static_cast<float>(i);
        const float yl = outs[0][i] * g * pL, yr = outs[1][i] * g * pR;
        outL[i] += yl;
        outR[i] += yr;
        if (std::fabs(yl) > rp) rp = std::fabs(yl);
        if (std::fabs(yr) > rp) rp = std::fabs(yr);
    }
}

// ---------------------------------------------------------------------------------------------
// One sub-block

void idtap_engine::renderSubBlock(float* outL, float* outR, int32_t frames,
                                  double startFrames, double sp, double cellEndFrames) {
    const double t0 = startFrames / sampleRate;
    const double t1 = (startFrames + static_cast<double>(frames) * sp) / sampleRate;
    // Continuous parameters are evaluated over the whole 32-frame musical cell, not over the
    // slice of it this call happens to render. When the caller's buffer ends inside a cell the
    // continuation recomputes the same target over the frames that remain, so the output does
    // not depend on the buffer size. Events still fire in [t0, t1) — the slice actually rendered.
    const double tCellEnd = cellEndFrames / sampleRate;
    const double tCellMid = (std::floor(startFrames / kMusicalSubBlock) * kMusicalSubBlock
                             + cellEndFrames) * 0.5 / sampleRate;
    int32_t rampFrames = static_cast<int32_t>(std::ceil((cellEndFrames - startFrames) / sp - 1e-9));
    if (rampFrames < frames) rampFrames = frames;
    const double ratio = transposeRatio.load(std::memory_order_relaxed);
    const int64_t noiseBase = static_cast<int64_t>(std::llround(startFrames));

    // ---- score voices ----
    if (program && playing) {
        Program& prog = *program;
        for (size_t ti = 0; ti < prog.tracks.size() && ti < kMaxTracks; ++ti) {
            TrackVoice& tv = prog.tracks[ti];
            const Track& track = prog.score.tracks[ti];
            const float tGain = trackGain[ti].load(std::memory_order_relaxed);
            const float pan = trackPan[ti].load(std::memory_order_relaxed);
            const float pL = pan > 0 ? 1.0f - pan : 1.0f, pR = pan < 0 ? 1.0f + pan : 1.0f;
            float& tp = trackPeakAcc[ti];

            if (tv.instrument == IDTAP_INSTRUMENT_VOCAL_MALE || tv.instrument == IDTAP_INSTRUMENT_VOCAL_FEMALE) {
                // The voice was rendered ahead for exactly this stretch of playback; what is not
                // there yet (the first few milliseconds after a jump) is silence, and the stream
                // fades back in when it arrives.
                float sG0 = tGain, sDg = 0;
                stringGlide[ti][0].advance(tGain * stringGain[ti][0].load(std::memory_order_relaxed),
                                           frames, sampleRate, sG0, sDg);
                float* v = vocalScratch.data();
                std::memset(v, 0, sizeof(float) * static_cast<size_t>(frames));
                const uint64_t tag = (static_cast<uint64_t>(vocalGen) << 32) | vocalPass;
                float fade = vocalFade[ti];
                // at a pass end a stream may be one frame short (see vocalPassEnd)
                const int32_t need = vocalPassEnd ? frames - 1 : frames;
                if (vocalOld[ti]) {
                    // New material is on its way. Stay on the old stream until the new one is far
                    // enough ahead that the writer falling a chunk behind is not a hole, or reaches
                    // the end of its pass (the next pass has begun to arrive); or until the old one
                    // runs out, or it has taken too long. Then leave the old one through its tail
                    // and fade the new one in.
                    const uint64_t oldTag = (static_cast<uint64_t>(vocalOldGen[ti]) << 32) | vocalOldPass[ti];
                    vocalOldLeft[ti] -= frames;
                    const int32_t margin = vocalHandoverFrames();
                    const int32_t ahead = vocalRing[ti].available(tag, vocalOffset, margin);
                    const bool ready = ahead >= margin ||
                        (ahead >= need && vocalRing[ti].available(tag + 1, 0, 1) > 0);
                    const bool oldThere = vocalRing[ti].available(oldTag, vocalOldOffset[ti], frames) >= need;
                    if (ready || !oldThere || vocalOldLeft[ti] <= 0) {
                        vocalKeepTail(ti);
                        vocalOld[ti] = false;
                        fade = 0;
                    }
                }
                const bool old = vocalOld[ti];
                int32_t got = old
                    ? vocalRing[ti].read((static_cast<uint64_t>(vocalOldGen[ti]) << 32) | vocalOldPass[ti], vocalOldOffset[ti], v, frames)
                    : vocalRing[ti].read(tag, vocalOffset, v, frames);
                if (vocalPassEnd && got == frames - 1) {
                    v[frames - 1] = frames > 1 ? v[frames - 2] : vocalLast[ti];
                    got = frames;
                }
                const float dFade = static_cast<float>(1.0 / (kVocalFadeIn * sampleRate));
                if (got < frames) {
                    fade = 0;
                    std::memset(v, 0, sizeof(float) * static_cast<size_t>(frames));
                }
                vocalLast[ti] = v[frames - 1];
                const int32_t tailLen = vocalTailLen[ti];
                int32_t tailPos = vocalTailPos[ti];
                if (got == frames || tailPos < tailLen) {
                    for (int32_t i = 0; i < frames; ++i) {
                        float x = 0;
                        if (got == frames) {
                            if (fade < 1.0f) { fade += dFade; if (fade > 1.0f) fade = 1.0f; }
                            x = v[i] * fade;
                        }
                        if (tailPos < tailLen) {
                            x += vocalTail[ti][tailPos] * (1.0f - static_cast<float>(tailPos + 1) / static_cast<float>(tailLen));
                            ++tailPos;
                        }
                        const float y = x * kVocalTrim * (sG0 + sDg * static_cast<float>(i));
                        outL[i] += y * pL;
                        outR[i] += y * pR;
                        if (std::fabs(y) > tp) tp = std::fabs(y);
                    }
                }
                vocalTailPos[ti] = tailPos;
                vocalFade[ti] = fade;
                continue;
            }

            for (size_t si = 0; si < tv.strings.size(); ++si) {
                StringVoice& sv = tv.strings[si];
                const StringPart& part = track.strings[si];
                if (part.segments.empty()) continue;
                float sG0 = tGain, sDg = 0;
                if (si < kMaxStrings)
                    stringGlide[ti][si].advance(tGain * stringGain[ti][si].load(std::memory_order_relaxed),
                                                frames, sampleRate, sG0, sDg);

                // Advance the cursor to the segment containing t0.
                while (sv.segCursor + 1 < part.segments.size() &&
                       part.segments[sv.segCursor + 1].start <= t0) {
                    ++sv.segCursor;
                    sv.artCursor = 0;
                }
                const Segment& seg = part.segments[sv.segCursor];
                const bool inSegment = (t0 >= seg.start && t0 < seg.end());
                const bool sounding = inSegment && !seg.silent;

                // A segment is entered in the first sub-block that starts inside it, so one that
                // starts between two grid lines is entered up to a cell after its start. Its
                // articulations from that last cell are still due (the pluck at the start of a
                // note, most of all): without this they were skipped as past, and a plucked note
                // sounded only when its start fell exactly on a 32-frame line.
                double artFrom = t0;
                if (sounding && sv.startedSegment != sv.segCursor) {
                    sv.startedSegment = sv.segCursor;
                    sv.artCursor = 0;
                    artFrom = t0 - static_cast<double>(kMusicalSubBlock) / sampleRate;
                    if (artFrom < seg.start) artFrom = seg.start;
                }

                // Articulations landing in this sub-block, at their exact sample offsets.
                int32_t evOffset[kMaxEventsPerSubBlock];
                int32_t evKind[kMaxEventsPerSubBlock];
                float evAmp[kMaxEventsPerSubBlock];
                int64_t evSeed[kMaxEventsPerSubBlock];
                int evCount = 0;
                if (sounding) {
                    while (sv.artCursor < seg.articulations.size() &&
                           seg.articulations[sv.artCursor].time < artFrom)
                        ++sv.artCursor;
                    while (evCount < kMaxEventsPerSubBlock &&
                           sv.artCursor < seg.articulations.size() &&
                           seg.articulations[sv.artCursor].time < t1) {
                        const Articulation& a = seg.articulations[sv.artCursor];
                        double off = (a.time * sampleRate - startFrames) / sp;
                        int32_t o = static_cast<int32_t>(std::floor(off + 0.5));
                        if (o < 0) o = 0;
                        if (o >= frames) o = frames - 1;
                        evOffset[evCount] = o;
                        evKind[evCount] = a.kind;
                        evAmp[evCount] = a.amplitude;
                        // Seeded from the articulation's own time, so the burst is identical on
                        // every pass and every run.
                        evSeed[evCount] = static_cast<int64_t>(std::llround(a.time * 1e6));
                        ++evCount;
                        ++sv.artCursor;
                    }
                }

                switch (tv.instrument) {
                    case IDTAP_INSTRUMENT_SITAR: {
                        // The string rings on through silence: a plucked note is never gated
                        // off, and a zero here tells the voice to hold its pitch and its filter
                        // rather than to retune. (A silent segment carries no contour at all, so
                        // asking it for one would have retuned the string to 1 Hz.)
                        const double fEnd = sounding ? log2ToHz(seg.logFreqAt(tCellEnd)) * ratio : 0.0;
                        sv.ks.beginSubBlock(fEnd, rampFrames, frames);
                        int ev = 0;
                        for (int32_t i = 0; i < frames; ++i) {
                            while (ev < evCount && evOffset[ev] == i) {
                                // Synths.vue playSitarArticulations: pluck, hammer-on,
                                // hammer-off and slide are all the same excitation burst and
                                // differ only in the amplitude Core puts in the Score (0.5,
                                // 0.3, 0.5, 0.1). Dampen dips the loop filter's cutoff instead.
                                // A consonant is a vocal boundary and has no plucked-string
                                // meaning; the web sends nothing for it, so neither do we.
                                switch (evKind[ev]) {
                                    case IDTAP_ART_DAMPEN: sv.ks.dampen(); break;
                                    case IDTAP_ART_CONSONANT: break;
                                    default: sv.ks.pluck(evSeed[ev], evAmp[ev]); break;
                                }
                                ++ev;
                            }
                            const float y = sv.ks.process() * kSitarTrim * (sG0 + sDg * static_cast<float>(i));
                            outL[i] += y * pL;
                            outR[i] += y * pR;
                            if (std::fabs(y) > tp) tp = std::fabs(y);
                        }
                        break;
                    }
                    case IDTAP_INSTRUMENT_SARANGI: {
                        const double tm = tCellMid;
                        // Like the sitar, the string rings on into silence: the web fades only
                        // the bow (Synths.vue:902-915) while the freq and gain automations hold
                        // their last values, so the 0.98-feedback loop decays at its own pitch
                        // and level. Zeroing the gain here cut the tail with a click.
                        const float env = sounding ? edgeEnvelope(seg, tm) : 0.0f;
                        const float bow = sounding ? 0.5f * env : 0.0f;
                        if (sounding) {
                            sv.sarangiHoldHz = log2ToHz(seg.logFreqAt(tm)) * ratio;
                            sv.sarangiHoldGain = seg.gainAt(tm);
                        }
                        const double f = sv.sarangiHoldHz;
                        sv.sarangi.beginSubBlock(f > 0 ? f : 110.0, bow, sv.sarangiHoldGain, rampFrames);
                        for (int32_t i = 0; i < frames; ++i) {
                            const float y = sv.sarangi.process(noiseBase + i) * kSarangiTrim * (sG0 + sDg * static_cast<float>(i));
                            outL[i] += y * pL;
                            outR[i] += y * pR;
                            if (std::fabs(y) > tp) tp = std::fabs(y);
                        }
                        break;
                    }
                    default:
                        break;
                }
            }

            // ---- chikari ----
            if (tv.hasChikari) {
                const auto& strums = track.chikari.strums;
                while (tv.strumCursor < strums.size() && strums[tv.strumCursor].time < t0)
                    ++tv.strumCursor;
                while (tv.strumCursor < strums.size() && strums[tv.strumCursor].time < t1) {
                    const Strum& st = strums[tv.strumCursor];
                    const int* order = tv.chikari.strumOrder();
                    int step = 0;
                    for (int k = 0; k < tv.chikari.stringCount(); ++k) {
                        const int s = order[k];
                        if ((st.stringMask & (1u << s)) == 0) continue;
                        if (tv.pendingCount < 16) {
                            PendingStrike& p = tv.pending[tv.pendingCount++];
                            p.time = st.time + st.strumDelay * step;
                            p.string = s;
                            p.amp = st.amplitude;
                            p.seed = static_cast<int64_t>(std::llround(st.time * 1e6)) + s * 7919;
                        }
                        ++step;
                    }
                    ++tv.strumCursor;
                }

                tv.chikari.setRatio(ratio);
                tv.chikari.beginSubBlock(frames);
                float cG0, cDg;
                chikariGlide[ti].advance(chikariGain[ti].load(std::memory_order_relaxed) * tGain,
                                         frames, sampleRate, cG0, cDg);
                for (int32_t i = 0; i < frames; ++i) {
                    const double now = (startFrames + static_cast<double>(i) * sp) / sampleRate;
                    for (int p = 0; p < tv.pendingCount;) {
                        if (tv.pending[p].time <= now) {
                            tv.chikari.strike(tv.pending[p].string, tv.pending[p].seed, tv.pending[p].amp);
                            tv.pending[p] = tv.pending[--tv.pendingCount];
                        } else {
                            ++p;
                        }
                    }
                    const float y = tv.chikari.process() * kChikariTrim * (cG0 + cDg * static_cast<float>(i));
                    outL[i] += y * pL;
                    outR[i] += y * pR;
                    if (std::fabs(y) > tp) tp = std::fabs(y);
                }
            }
        }

        // ---- metronome ----
        if (metronomeEnabled.load(std::memory_order_relaxed)) {
            const auto& pulses = program->score.pulses;
            while (pulseCursor < pulses.size() && pulses[pulseCursor].time < t0) ++pulseCursor;
            float mG0, mDg;
            metronomeGlide.advance(metronomeGain.load(std::memory_order_relaxed), frames, sampleRate, mG0, mDg);
            int32_t nextOffset = -1;
            if (pulseCursor < pulses.size() && pulses[pulseCursor].time < t1) {
                const double off = (pulses[pulseCursor].time * sampleRate - startFrames) / sp;
                nextOffset = static_cast<int32_t>(std::floor(off + 0.5));
                if (nextOffset < 0) nextOffset = 0;
                if (nextOffset >= frames) nextOffset = frames - 1;
            }
            for (int32_t i = 0; i < frames; ++i) {
                while (nextOffset == i && pulseCursor < pulses.size()) {
                    metronome.strike(pulses[pulseCursor].isVibhag,
                                     static_cast<int64_t>(std::llround(pulses[pulseCursor].time * 1e6)));
                    ++pulseCursor;
                    nextOffset = -1;
                    if (pulseCursor < pulses.size() && pulses[pulseCursor].time < t1) {
                        const double off = (pulses[pulseCursor].time * sampleRate - startFrames) / sp;
                        nextOffset = static_cast<int32_t>(std::floor(off + 0.5));
                        if (nextOffset < i) nextOffset = i;
                        if (nextOffset >= frames) nextOffset = frames - 1;
                    }
                }
                const float y = metronome.process() * (mG0 + mDg * static_cast<float>(i)) * kMetronomeTrim;
                outL[i] += y;
                outR[i] += y;
            }
        } else {
            const auto& pulses = program->score.pulses;
            while (pulseCursor < pulses.size() && pulses[pulseCursor].time < t1) ++pulseCursor;
        }
    } else if (program) {
        // Paused: strings keep ringing, nothing new is excited.
        for (size_t ti = 0; ti < program->tracks.size() && ti < kMaxTracks; ++ti) {
            TrackVoice& tv = program->tracks[ti];
            const float tGain = trackGain[ti].load(std::memory_order_relaxed);
            const float pan = trackPan[ti].load(std::memory_order_relaxed);
            const float pL = pan > 0 ? 1.0f - pan : 1.0f, pR = pan < 0 ? 1.0f + pan : 1.0f;
            float& tp = trackPeakAcc[ti];
            for (size_t si = 0; si < tv.strings.size(); ++si) {
                if (tv.instrument != IDTAP_INSTRUMENT_SITAR) continue;
                StringVoice& sv = tv.strings[si];
                float sG0 = tGain, sDg = 0;
                if (si < kMaxStrings)
                    stringGlide[ti][si].advance(tGain * stringGain[ti][si].load(std::memory_order_relaxed),
                                                frames, sampleRate, sG0, sDg);
                sv.ks.beginSubBlock(0, frames, frames);
                for (int32_t i = 0; i < frames; ++i) {
                    const float y = sv.ks.process() * kSitarTrim * (sG0 + sDg * static_cast<float>(i));
                    outL[i] += y * pL;
                    outR[i] += y * pR;
                    if (std::fabs(y) > tp) tp = std::fabs(y);
                }
            }
        }
    }

    // ---- tuning drones ----
    if (program) {
        const size_t n = program->score.tuning.size();
        for (size_t d = 0; d < n && d < kMaxTuning; ++d) {
            SineVoice& sv = tuning[d];
            sv.freq = program->score.tuning[d] * ratio;
            float tG0, tDg;
            tuningGlide[d].advance(tuningGain[d].load(std::memory_order_relaxed) * kTuningMaster,
                                   frames, sampleRate, tG0, tDg);
            if (tG0 <= 0.0f && tDg == 0.0f) continue;
            for (int32_t i = 0; i < frames; ++i) {
                const float y = sv.processAt(sampleRate, tG0 + tDg * static_cast<float>(i));
                outL[i] += y;
                outR[i] += y;
            }
        }
    }

    // ---- audition ----
    if (auditionRemaining > 0) {
        const int32_t n = auditionRemaining < frames ? auditionRemaining : frames;
        const double fadeSamples = 0.01 * sampleRate;
        switch (auditionInstrument) {
            case IDTAP_INSTRUMENT_SITAR: {
                auditionKs.beginSubBlock(auditionFreq * ratio, n, n);
                for (int32_t i = 0; i < n; ++i) {
                    const float y = auditionKs.process() * kSitarTrim;
                    outL[i] += y;
                    outR[i] += y;
                }
                break;
            }
            case IDTAP_INSTRUMENT_SARANGI: {
                const int32_t done = auditionTotal - auditionRemaining;
                float env = 1.0f;
                if (done < fadeSamples) env = static_cast<float>(done / fadeSamples);
                if (auditionRemaining < fadeSamples)
                    env = std::min(env, static_cast<float>(auditionRemaining / fadeSamples));
                auditionSarangi.beginSubBlock(auditionFreq * ratio, 0.5f * env, env, n);
                for (int32_t i = 0; i < n; ++i) {
                    const float y = auditionSarangi.process(noiseBase + i) * kSarangiTrim;
                    outL[i] += y;
                    outR[i] += y;
                }
                break;
            }
            default:
                break;
        }
        auditionRemaining -= n;
    }

    // ---- vocal audition (a clip the Swift side rendered with the voice) ----
    if (auditionClip) {
        const size_t left = auditionClip->samples.size() - auditionClipPos;
        const size_t n = left < static_cast<size_t>(frames) ? left : static_cast<size_t>(frames);
        const float* src = auditionClip->samples.data() + auditionClipPos;
        for (size_t i = 0; i < n; ++i) {
            const float y = src[i] * kVocalTrim;
            outL[i] += y;
            outR[i] += y;
        }
        auditionClipPos += n;
        if (auditionClipPos >= auditionClip->samples.size()) {
            Command back;
            back.type = CommandType::AuditionPcm;
            back.ptr = auditionClip;
            if (retired.push(back)) auditionClip = nullptr;
            else auditionClipPos = auditionClip->samples.size();   // try again next block
        }
    }

    // ---- recording ----
    if (playing) renderRecording(outL, outR, frames, startFrames, sp);
}

// ---------------------------------------------------------------------------------------------
// ABI

extern "C" {

float idtap_vocal_trim(void) { return kVocalTrim; }

idtap_engine* idtap_engine_create(double sample_rate, int32_t max_block_frames) {
    if (sample_rate < 8000 || max_block_frames < 1) return nullptr;
    auto* e = new (std::nothrow) idtap_engine();
    if (!e) return nullptr;
    e->sampleRate = sample_rate;
    e->maxBlock = max_block_frames;
    for (int i = 0; i < kMaxTracks; ++i) {
        e->trackGain[i].store(1.0f, std::memory_order_relaxed);
        e->vocalRing[i].allocate();
        e->chikariGain[i].store(1.0f, std::memory_order_relaxed);
        e->trackPan[i].store(0.0f, std::memory_order_relaxed);
        e->trackPeak[i].store(0.0f, std::memory_order_relaxed);
        for (int s = 0; s < kMaxStrings; ++s)
            e->stringGain[i][s].store(1.0f, std::memory_order_relaxed);
    }
    for (int i = 0; i < kMaxTuning; ++i) {
        e->tuningGain[i].store(0.0f, std::memory_order_relaxed);
        e->tuningGlide[i].primed = true;   // a drone fades in from silence, it never starts at full level
    }
    e->metronome.init(sample_rate);
    e->auditionKs.init(sample_rate, e->lowPassHz);
    e->auditionSarangi.init(sample_rate);
    e->recording.allocate();
    // Speed is capped at 2.0, so a sub-block never needs more than 2 input frames per output
    // frame; +8 covers the interpolator's lookahead.
    const size_t scratch = static_cast<size_t>(kMaxSubBlockFrames) * 2 + 8;
    e->recScratchL.assign(scratch, 0.0f);
    e->recScratchR.assign(scratch, 0.0f);
    e->vocalScratch.assign(static_cast<size_t>(kMaxSubBlockFrames), 0.0f);
    e->subL.assign(static_cast<size_t>(kMaxSubBlockFrames), 0.0f);
    e->subR.assign(static_cast<size_t>(kMaxSubBlockFrames), 0.0f);
    // Stretcher: the "cheaper" preset (100 ms block, 40 ms interval) with split computation so
    // the FFT work is spread across sub-blocks instead of landing in one. Priming a seek needs
    // inputLatency + 2 × outputLatency frames of input at the fastest speed; 32768 covers it.
    e->stretch.presetCheaper(2, static_cast<float>(sample_rate), true);
    e->stretchInL.assign(32768, 0.0f);
    e->stretchInR.assign(32768, 0.0f);
    e->stretchOutL.assign(static_cast<size_t>(kMaxSubBlockFrames), 0.0f);
    e->stretchOutR.assign(static_cast<size_t>(kMaxSubBlockFrames), 0.0f);
    return e;
}

void idtap_engine_destroy(idtap_engine* e) {
    if (!e) return;
    e->reclaim();
    delete e->program;
    delete e->auditionClip;
    delete e;
}

void idtap_engine_set_score(idtap_engine* e, const idtap_score* score) {
    if (!e) return;
    e->reclaim();
    auto* p = new (std::nothrow) Program();
    if (!p) return;
    copyScore(score, p->score);
    p->tracks.resize(p->score.tracks.size());
    for (size_t i = 0; i < p->score.tracks.size(); ++i) {
        const Track& t = p->score.tracks[i];
        TrackVoice& tv = p->tracks[i];
        tv.instrument = t.instrument;
        tv.strings.resize(t.strings.size());
        double lp = 1760;
        if (!p->score.tuning.empty() && p->score.tuning[0] > 20) lp = p->score.tuning[0] * 8.0;
        for (auto& s : tv.strings) {
            s.ks.init(e->sampleRate, lp);
            s.sarangi.init(e->sampleRate);
        }
        tv.hasChikari = t.hasChikari;
        if (tv.hasChikari) {
            tv.chikari.init(e->sampleRate);
            tv.chikari.setFrequencies(t.chikari.frequencies, t.chikari.frequencyCount);
        }
    }
    Command c;
    c.type = CommandType::SetProgram;
    c.ptr = p;
    if (!e->commands.push(c)) delete p;
}

int32_t idtap_engine_recording_push(idtap_engine* e, const float* interleaved_stereo,
                                    int32_t frame_count, int64_t position_frames) {
    if (!e || !interleaved_stereo || frame_count <= 0) return 0;
    return e->recording.push(interleaved_stereo, frame_count, position_frames);
}

int32_t idtap_engine_recording_writable(const idtap_engine* e) {
    return e ? e->recording.writableFrames() : 0;
}

int64_t idtap_engine_recording_wanted_position(const idtap_engine* e) {
    if (!e) return -1;
    // Consumed on read: the value is a one-shot instruction to the I/O thread to re-seek.
    return const_cast<idtap_engine*>(e)->recordingWanted.exchange(-1, std::memory_order_acq_rel);
}

void idtap_engine_recording_set_length(idtap_engine* e, int64_t total_frames) {
    if (!e) return;
    e->recordingLength.store(total_frames, std::memory_order_relaxed);
    Command c; c.type = CommandType::RecordingReset;
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_recording_clear(idtap_engine* e) {
    if (!e) return;
    e->recordingLength.store(0, std::memory_order_relaxed);
    e->recordingWanted.store(-1, std::memory_order_release);
}

void idtap_engine_play(idtap_engine* e) {
    if (!e) return;
    e->playingFlag.store(1, std::memory_order_relaxed);
    Command c; c.type = CommandType::Play;
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_pause(idtap_engine* e) {
    if (!e) return;
    e->playingFlag.store(0, std::memory_order_relaxed);
    Command c; c.type = CommandType::Pause;
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_seek(idtap_engine* e, double musical_seconds) {
    if (!e) return;
    e->musicalTimeOut.store(musical_seconds < 0 ? 0 : musical_seconds, std::memory_order_relaxed);
    Command c; c.type = CommandType::Seek; c.a = musical_seconds;
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_set_speed(idtap_engine* e, double ratio) {
    if (!e) return;
    if (ratio < 0.25) ratio = 0.25;
    if (ratio > 2.0) ratio = 2.0;
    e->speed.store(ratio, std::memory_order_relaxed);
    e->reclaim();
}

void idtap_engine_set_transposition(idtap_engine* e, double cents) {
    if (!e) return;
    e->transposeRatio.store(centsToRatio(cents), std::memory_order_relaxed);
    e->reclaim();
}

void idtap_engine_set_loop(idtap_engine* e, int32_t enabled, double start, double end) {
    if (!e) return;
    Command c; c.type = CommandType::SetLoop; c.i = enabled; c.a = start; c.b = end;
    e->commands.push(c);
    e->reclaim();
}

int32_t idtap_engine_is_playing(const idtap_engine* e) {
    return e ? e->playingFlag.load(std::memory_order_relaxed) : 0;
}

double idtap_engine_musical_time(const idtap_engine* e) {
    return e ? e->musicalTimeOut.load(std::memory_order_relaxed) : 0.0;
}

void idtap_engine_set_track_gain(idtap_engine* e, int32_t track, int32_t string_index, float gain) {
    if (!e || track < 0 || track >= kMaxTracks) return;
    if (string_index < 0) e->trackGain[track].store(gain, std::memory_order_relaxed);
    else if (string_index < kMaxStrings) e->stringGain[track][string_index].store(gain, std::memory_order_relaxed);
}

void idtap_engine_set_chikari_gain(idtap_engine* e, int32_t track, float gain) {
    if (!e || track < 0 || track >= kMaxTracks) return;
    e->chikariGain[track].store(gain, std::memory_order_relaxed);
}

void idtap_engine_set_recording_gain(idtap_engine* e, float gain) {
    if (e) e->recordingGain.store(gain, std::memory_order_relaxed);
}

void idtap_engine_set_track_pan(idtap_engine* e, int32_t track, float pan) {
    if (!e || track < 0 || track >= kMaxTracks || !std::isfinite(pan)) return;
    e->trackPan[track].store(pan < -1 ? -1.0f : pan > 1 ? 1.0f : pan, std::memory_order_relaxed);
}

void idtap_engine_set_recording_pan(idtap_engine* e, float pan) {
    if (!e || !std::isfinite(pan)) return;
    e->recordingPan.store(pan < -1 ? -1.0f : pan > 1 ? 1.0f : pan, std::memory_order_relaxed);
}

void idtap_engine_take_peaks(idtap_engine* e, float* tracks, int32_t track_count, float* recording) {
    if (!e) return;
    for (int32_t i = 0; i < track_count && i < kMaxTracks; ++i)
        if (tracks) tracks[i] = e->trackPeak[i].exchange(0.0f, std::memory_order_relaxed);
    if (recording) *recording = e->recordingPeak.exchange(0.0f, std::memory_order_relaxed);
}

void idtap_engine_set_metronome_enabled(idtap_engine* e, int32_t enabled) {
    if (e) e->metronomeEnabled.store(enabled, std::memory_order_relaxed);
}

void idtap_engine_set_metronome_gain(idtap_engine* e, float gain) {
    if (e) e->metronomeGain.store(gain, std::memory_order_relaxed);
}

void idtap_engine_set_tuning_gain(idtap_engine* e, int32_t degree, float gain) {
    if (!e || degree < 0 || degree >= kMaxTuning) return;
    e->tuningGain[degree].store(gain, std::memory_order_relaxed);
}

void idtap_engine_set_master_gain(idtap_engine* e, float gain) {
    if (e) e->masterGain.store(gain, std::memory_order_relaxed);
}

void idtap_engine_audition(idtap_engine* e, int32_t instrument, double frequency_hz, double duration) {
    if (!e) return;
    Command c;
    c.type = CommandType::Audition;
    c.i = instrument;
    c.a = frequency_hz;
    c.b = duration > 0 ? duration : 0.5;
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_audition_pcm(idtap_engine* e, const float* mono, int32_t frame_count) {
    if (!e || !mono || frame_count <= 0) return;
    e->reclaim();
    auto* clip = new (std::nothrow) AuditionClip();
    if (!clip) return;
    clip->samples.assign(mono, mono + frame_count);
    Command c;
    c.type = CommandType::AuditionPcm;
    c.ptr = clip;
    if (!e->commands.push(c)) delete clip;
}

void idtap_engine_vocal_state(const idtap_engine* e, idtap_vocal_state* out) {
    if (!e || !out) return;
    // Read between two equal, even sequence counts: the audio thread was not writing. A write is
    // a dozen stores, so this ends after a try or two.
    for (;; std::this_thread::yield()) {
        const uint32_t a = e->vocalSeq.load();
        if (a & 1u) continue;
        idtap_vocal_state copy;
        copy.generation = e->vocalPub.generation.load();
        copy.serial = e->vocalPub.serial.load();
        copy.start = e->vocalPub.start.load();
        copy.speed = e->vocalPub.speed.load();
        copy.ratio = e->vocalPub.ratio.load();
        copy.loop_enabled = e->vocalPub.loopEnabled.load();
        copy.loop_start = e->vocalPub.loopStart.load();
        copy.loop_end = e->vocalPub.loopEnd.load();
        if (e->vocalSeq.load() == a) { *out = copy; return; }
    }
}

void idtap_engine_vocal_restart(idtap_engine* e, uint32_t serial) {
    if (!e) return;
    Command c; c.type = CommandType::VocalRestart; c.i = static_cast<int32_t>(serial);
    e->commands.push(c);
    e->reclaim();
}

void idtap_engine_vocal_reset(idtap_engine* e, uint32_t serial) {
    if (!e) return;
    Command c; c.type = CommandType::VocalRestart; c.i = static_cast<int32_t>(serial); c.a = 1;
    e->commands.push(c);
    e->reclaim();
}

int32_t idtap_engine_vocal_writable(const idtap_engine* e, int32_t track, uint32_t generation) {
    if (!e || track < 0 || track >= kMaxTracks) return 0;
    const int32_t room = e->vocalRing[track].writableFrames();
    const int32_t ahead = VocalRing::kAheadChunks * VocalRing::kChunkFrames - e->vocalRing[track].queuedFrames(generation);
    return room < ahead ? room : (ahead < 0 ? 0 : ahead);
}

int32_t idtap_engine_vocal_push(idtap_engine* e, int32_t track, const float* mono, int32_t frame_count,
                                uint32_t generation, uint32_t pass, int64_t position_frames) {
    if (!e || track < 0 || track >= kMaxTracks || !mono || frame_count <= 0) return 0;
    return e->vocalRing[track].push(mono, frame_count, (static_cast<uint64_t>(generation) << 32) | pass,
                                    position_frames);
}

void idtap_engine_process_commands(idtap_engine* e) {
    if (!e) return;
    e->processCommands();
    e->vocalSyncRate();
}

void idtap_engine_render(idtap_engine* e, float* out_left, float* out_right, int32_t frame_count) {
    if (!e || !out_left || !out_right || frame_count <= 0) return;
    e->processCommands();
    std::memset(out_left, 0, sizeof(float) * static_cast<size_t>(frame_count));
    std::memset(out_right, 0, sizeof(float) * static_cast<size_t>(frame_count));

    const double sp = e->speed.load(std::memory_order_relaxed);
    e->vocalSyncRate();
    int32_t done = 0;
    while (done < frame_count) {
        int32_t sub = frame_count - done;
        if (sub > kMaxSubBlockFrames) sub = kMaxSubBlockFrames;

        bool wrap = false;
        if (e->playing) {
            // End the sub-block at the next multiple of 32 musical frames, so the carve-up is a
            // function of musical time rather than of the caller's buffer size.
            const double phase = e->musicalFrames -
                std::floor(e->musicalFrames / kMusicalSubBlock) * kMusicalSubBlock;
            const double toGrid = (static_cast<double>(kMusicalSubBlock) - phase) / sp;
            int32_t gridSub = static_cast<int32_t>(std::ceil(toGrid - 1e-9));
            if (gridSub < 1) gridSub = 1;
            if (gridSub < sub) sub = gridSub;

            if (e->loopEnabled && e->musicalFrames < e->loopEndFrames) {
                const double toEnd = (e->loopEndFrames - e->musicalFrames) / sp;
                int32_t endSub = static_cast<int32_t>(std::ceil(toEnd - 1e-9));
                if (endSub < 1) endSub = 1;
                if (endSub <= sub) { sub = endSub; wrap = true; }
            }
        }

        // The musical grid cell this slice belongs to: parameters are evaluated over it, so a
        // slice truncated by the caller's buffer produces the same samples as a whole cell.
        double cellEnd = (std::floor(e->musicalFrames / kMusicalSubBlock) + 1.0) * kMusicalSubBlock;
        if (e->loopEnabled && cellEnd > e->loopEndFrames) cellEnd = e->loopEndFrames;
        if (!e->playing) cellEnd = e->musicalFrames + static_cast<double>(sub) * sp;
        e->vocalPassEnd = wrap;
        e->renderSubBlock(out_left + done, out_right + done, sub, e->musicalFrames, sp, cellEnd);

        if (e->playing) {
            e->musicalFrames += static_cast<double>(sub) * sp;
            e->vocalOffset += sub;
            for (size_t ti = 0; ti < kMaxTracks; ++ti) if (e->vocalOld[ti]) e->vocalOldOffset[ti] += sub;
            if (wrap) {
                const double over = e->musicalFrames - e->loopEndFrames;
                e->musicalFrames = e->loopStartFrames + (over > 0 ? over : 0);
                e->resetVoices();
                e->resetCursors();
                e->recordingJump(static_cast<int64_t>(e->musicalFrames));
                // the next pass of the loop: the voice's writer rendered it before we got here
                ++e->vocalPass;
                e->vocalOffset = 0;
                for (size_t ti = 0; ti < kMaxTracks; ++ti)
                    if (e->vocalOld[ti]) { ++e->vocalOldPass[ti]; e->vocalOldOffset[ti] = 0; }
            } else if (e->loopEnabled && e->musicalFrames > e->loopEndFrames) {
                // The loop was enabled or moved with the playhead already past its end: a jump
                // back to the start, which the recording has to be told about like a wrap.
                e->musicalFrames = e->loopStartFrames;
                e->resetVoices();
                e->resetCursors();
                e->recordingJump(static_cast<int64_t>(e->musicalFrames));
                e->vocalJump();
            }
        }
        done += sub;
    }

    float mg0, mdg;
    e->masterGlide.advance(e->masterGain.load(std::memory_order_relaxed), frame_count, e->sampleRate, mg0, mdg);
    float peak = 0;
    for (int32_t i = 0; i < frame_count; ++i) {
        const float master = mg0 + mdg * static_cast<float>(i);
        float l = out_left[i] * master;
        float r = out_right[i] * master;
        if (!std::isfinite(l)) l = 0;
        if (!std::isfinite(r)) r = 0;
        out_left[i] = l;
        out_right[i] = r;
        const float a = std::fabs(l) > std::fabs(r) ? std::fabs(l) : std::fabs(r);
        if (a > peak) peak = a;
    }
    e->peak.store(peak, std::memory_order_relaxed);
    for (int i = 0; i < kMaxTracks; ++i) {
        const float acc = e->trackPeakAcc[i];
        if (acc <= 0) continue;
        if (acc > e->trackPeak[i].load(std::memory_order_relaxed)) e->trackPeak[i].store(acc, std::memory_order_relaxed);
        e->trackPeakAcc[i] = 0;
    }
    if (e->recordingPeakAcc > 0) {
        if (e->recordingPeakAcc > e->recordingPeak.load(std::memory_order_relaxed))
            e->recordingPeak.store(e->recordingPeakAcc, std::memory_order_relaxed);
        e->recordingPeakAcc = 0;
    }
    e->musicalTimeOut.store(e->musicalFrames / e->sampleRate, std::memory_order_relaxed);
}

float idtap_engine_peak_level(const idtap_engine* e) {
    return e ? e->peak.load(std::memory_order_relaxed) : 0.0f;
}

int32_t idtap_dsp_abi_version(void) { return IDTAP_DSP_ABI_VERSION; }

} // extern "C"
