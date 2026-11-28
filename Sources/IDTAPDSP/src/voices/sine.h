// sine.h — the tuning drones: one sine per sargam degree, gated by a per-degree gain, with the
// master 0.25 the web applies to the tuning bus. Gains are ramped over 10 ms so toggling a
// degree does not click.

#ifndef IDTAP_VOICE_SINE_H
#define IDTAP_VOICE_SINE_H

#include "../dsp_util.h"

namespace idtap {

struct SineVoice {
    double phase = 0;
    double freq = 440;
    float gain = 0;
    float targetGain = 0;

    inline float process(double sr, float gainStep) {
        if (gain < targetGain) gain = std::min(targetGain, gain + gainStep);
        else if (gain > targetGain) gain = std::max(targetGain, gain - gainStep);
        if (gain <= 0.0f) return 0.0f;
        const double out = std::sin(phase) * static_cast<double>(gain);
        phase += 2.0 * M_PI * freq / sr;
        if (phase > 2.0 * M_PI) phase -= 2.0 * M_PI;
        return static_cast<float>(out);
    }
    /// One sample at a gain the caller ramps itself (the engine's Glide).
    inline float processAt(double sr, float g) {
        gain = targetGain = g;
        if (g <= 0.0f) return 0.0f;
        const double out = std::sin(phase) * static_cast<double>(g);
        phase += 2.0 * M_PI * freq / sr;
        if (phase > 2.0 * M_PI) phase -= 2.0 * M_PI;
        return static_cast<float>(out);
    }
    void reset() { phase = 0; gain = 0; }
};

} // namespace idtap

#endif // IDTAP_VOICE_SINE_H
