// score.h — the engine's owned copy of a Score, plus the per-string playback cursor.
//
// idtap_engine_set_score deep-copies the caller's arrays into this on the control thread. The
// audio thread only ever reads it, through a pointer swapped in at block start. Nothing here is
// ever constructed or destroyed on the audio thread.

#ifndef IDTAP_SCORE_H
#define IDTAP_SCORE_H

#include <algorithm>
#include <cstdint>
#include <vector>

#include "idtap_dsp.h"

namespace idtap {

struct Articulation {
    double time;
    int32_t kind;
    float amplitude;
};

struct Segment {
    double start = 0;
    double duration = 0;
    bool silent = true;
    std::vector<float> logFreq;
    std::vector<float> gain;      // empty = unity
    std::vector<Articulation> articulations;
    int32_t vowel = -1;
    bool fromSilence = false;
    bool toSilence = false;
    int32_t trajectoryID = 0;
    std::vector<float> formants;  // 3 per point (F1,F2,F3), uniform across the segment; empty = vowel table
    idtap_consonant onset{};
    idtap_consonant coda{};
    double syllableBefore = 0, syllableAfter = 0;
    bool onsetAnticipated = false;
    idtap_consonant nextOnset{};

    double end() const { return start + duration; }

    /// F1..F3 at absolute time `t`, linear between the points. False when the segment has none.
    bool formantsAt(double t, double out[3]) const {
        const size_t n = formants.size() / 3;
        if (n == 0) return false;
        double x = (n == 1 || duration <= 0) ? 0.0 : (t - start) / duration * static_cast<double>(n - 1);
        if (x < 0) x = 0;
        if (x > static_cast<double>(n - 1)) x = static_cast<double>(n - 1);
        const size_t i = static_cast<size_t>(x);
        const size_t j = i + 1 < n ? i + 1 : i;
        const double f = x - static_cast<double>(i);
        for (int k = 0; k < 3; ++k)
            out[k] = formants[i * 3 + k] * (1.0 - f) + formants[j * 3 + k] * f;
        return true;
    }

    /// Linear interpolation of the log2(Hz) control points at absolute time `t`, clamped to the
    /// segment. Mirrors ScoreSegment.logFreq(at:) in Score.swift.
    float logFreqAt(double t) const {
        const size_t n = logFreq.size();
        if (n == 0) return 0;
        if (n == 1 || duration <= 0) return logFreq[0];
        double x = (t - start) / duration * static_cast<double>(n - 1);
        if (x < 0) x = 0;
        const double maxX = static_cast<double>(n - 1);
        if (x > maxX) x = maxX;
        size_t i = static_cast<size_t>(x);
        if (i > n - 2) i = n - 2;
        const float f = static_cast<float>(x - static_cast<double>(i));
        return logFreq[i] * (1.0f - f) + logFreq[i + 1] * f;
    }

    /// Same shape for the optional gain curve; 1 when there is none.
    float gainAt(double t) const {
        const size_t n = gain.size();
        if (n == 0) return 1.0f;
        if (n == 1 || duration <= 0) return gain[0];
        double x = (t - start) / duration * static_cast<double>(n - 1);
        if (x < 0) x = 0;
        const double maxX = static_cast<double>(n - 1);
        if (x > maxX) x = maxX;
        size_t i = static_cast<size_t>(x);
        if (i > n - 2) i = n - 2;
        const float f = static_cast<float>(x - static_cast<double>(i));
        return gain[i] * (1.0f - f) + gain[i + 1] * f;
    }
};

struct StringPart {
    std::vector<Segment> segments;

    /// Index of the last segment starting at or before `t`, or 0. Used on seek; the render loop
    /// then walks the cursor forward one segment at a time.
    size_t indexAt(double t) const {
        if (segments.empty()) return 0;
        size_t lo = 0, hi = segments.size();
        while (lo < hi) {
            const size_t mid = (lo + hi) / 2;
            if (segments[mid].start <= t) lo = mid + 1; else hi = mid;
        }
        return lo == 0 ? 0 : lo - 1;
    }
};

struct Strum {
    double time;
    uint8_t stringMask;
    double strumDelay;
    float amplitude;
};

struct ChikariPart {
    double frequencies[4] = {0, 0, 0, 0};
    int32_t frequencyCount = 0;
    std::vector<Strum> strums;
};

struct Track {
    int32_t instrument = IDTAP_INSTRUMENT_SITAR;
    std::vector<StringPart> strings;
    bool hasChikari = false;
    ChikariPart chikari;
};

struct MeterPulse {
    double time;
    bool isVibhag;
};

struct ScoreData {
    double duration = 0;
    std::vector<Track> tracks;
    std::vector<MeterPulse> pulses;
    std::vector<double> tuning;

    size_t pulseIndexAt(double t) const {
        size_t lo = 0, hi = pulses.size();
        while (lo < hi) {
            const size_t mid = (lo + hi) / 2;
            if (pulses[mid].time < t) lo = mid + 1; else hi = mid;
        }
        return lo;
    }
};

/// Copy a C score into owned storage. Control thread only; allocates.
void copyScore(const idtap_score* src, ScoreData& dst);

} // namespace idtap

#endif // IDTAP_SCORE_H
