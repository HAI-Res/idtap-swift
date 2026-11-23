#include "score.h"

namespace idtap {

static void copySegment(const idtap_segment& s, Segment& out) {
    out.start = s.start;
    out.duration = s.duration;
    out.silent = s.silent != 0;
    out.logFreq.clear();
    if (s.log_freq && s.log_freq_count > 0)
        out.logFreq.assign(s.log_freq, s.log_freq + s.log_freq_count);
    out.gain.clear();
    if (s.gain && s.gain_count > 0)
        out.gain.assign(s.gain, s.gain + s.gain_count);
    out.articulations.clear();
    if (s.articulations && s.articulation_count > 0) {
        out.articulations.reserve(static_cast<size_t>(s.articulation_count));
        for (int32_t i = 0; i < s.articulation_count; ++i) {
            const idtap_articulation& a = s.articulations[i];
            out.articulations.push_back(Articulation{a.time, a.kind, a.amplitude});
        }
        std::stable_sort(out.articulations.begin(), out.articulations.end(),
                         [](const Articulation& a, const Articulation& b) { return a.time < b.time; });
    }
    out.vowel = s.vowel;
    out.fromSilence = s.from_silence != 0;
    out.toSilence = s.to_silence != 0;
    out.trajectoryID = s.trajectory_id;
    out.formants.clear();
    if (s.formants && s.formant_count > 0)
        out.formants.assign(s.formants, s.formants + static_cast<size_t>(s.formant_count) * 3);
    out.onset = s.onset;
    out.coda = s.coda;
    out.syllableBefore = s.syllable_before;
    out.syllableAfter = s.syllable_after;
    out.onsetAnticipated = s.onset_anticipated != 0;
    out.nextOnset = s.next_onset;
}

void copyScore(const idtap_score* src, ScoreData& dst) {
    dst = ScoreData{};
    if (!src) return;
    dst.duration = src->duration;

    if (src->tracks && src->track_count > 0) {
        dst.tracks.resize(static_cast<size_t>(src->track_count));
        for (int32_t t = 0; t < src->track_count; ++t) {
            const idtap_track& ct = src->tracks[t];
            Track& track = dst.tracks[static_cast<size_t>(t)];
            track.instrument = ct.instrument;
            if (ct.strings && ct.string_count > 0) {
                track.strings.resize(static_cast<size_t>(ct.string_count));
                for (int32_t s = 0; s < ct.string_count; ++s) {
                    const idtap_string& cs = ct.strings[s];
                    StringPart& part = track.strings[static_cast<size_t>(s)];
                    if (cs.segments && cs.segment_count > 0) {
                        part.segments.resize(static_cast<size_t>(cs.segment_count));
                        for (int32_t i = 0; i < cs.segment_count; ++i)
                            copySegment(cs.segments[i], part.segments[static_cast<size_t>(i)]);
                        std::stable_sort(part.segments.begin(), part.segments.end(),
                                         [](const Segment& a, const Segment& b) { return a.start < b.start; });
                    }
                }
            }
            if (ct.chikari) {
                track.hasChikari = true;
                ChikariPart& ch = track.chikari;
                ch.frequencyCount = std::min(ct.chikari->frequency_count, 4);
                for (int32_t i = 0; i < 4; ++i) ch.frequencies[i] = ct.chikari->frequencies[i];
                if (ct.chikari->strums && ct.chikari->strum_count > 0) {
                    ch.strums.reserve(static_cast<size_t>(ct.chikari->strum_count));
                    for (int32_t i = 0; i < ct.chikari->strum_count; ++i) {
                        const idtap_chikari_strum& cs = ct.chikari->strums[i];
                        ch.strums.push_back(Strum{cs.time, cs.string_mask, cs.strum_delay, cs.amplitude});
                    }
                    std::stable_sort(ch.strums.begin(), ch.strums.end(),
                                     [](const Strum& a, const Strum& b) { return a.time < b.time; });
                }
            }
        }
    }

    if (src->meter_pulses && src->meter_pulse_count > 0) {
        dst.pulses.reserve(static_cast<size_t>(src->meter_pulse_count));
        for (int32_t i = 0; i < src->meter_pulse_count; ++i)
            dst.pulses.push_back(MeterPulse{src->meter_pulses[i].time, src->meter_pulses[i].is_vibhag != 0});
        std::stable_sort(dst.pulses.begin(), dst.pulses.end(),
                         [](const MeterPulse& a, const MeterPulse& b) { return a.time < b.time; });
    }

    if (src->tuning_hz && src->tuning_count > 0)
        dst.tuning.assign(src->tuning_hz, src->tuning_hz + src->tuning_count);
}

} // namespace idtap
