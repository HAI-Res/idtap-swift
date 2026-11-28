// dsp_util.h — small real-time DSP primitives shared by the voices.
//
// Everything here is header-only, allocation-free once sized, and free of exceptions. The
// filter formulas are the ones the web app uses (src/synths/woodblock.ts BiquadFilter for the
// sarangi, the Web Audio cookbook for the sitar's DC blocker and tracking low-pass) so the two
// implementations can be compared sample for sample.

#ifndef IDTAP_DSP_UTIL_H
#define IDTAP_DSP_UTIL_H

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace idtap {

// ---- Deterministic noise ---------------------------------------------------------------------
// Counter-based, not stateful: noise(n) depends only on the sample index and a stream id, so a
// render is bit-identical however the caller carves it into blocks, and a loop pass reproduces
// the pass before it exactly. That is what makes the determinism test in the brief meaningful.

inline uint64_t splitmix64(uint64_t x) {
    x += 0x9E3779B97F4A7C15ull;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ull;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EBull;
    return x ^ (x >> 31);
}

/// Uniform in [-1, 1).
inline float hashNoise(int64_t index, uint64_t stream) {
    const uint64_t h = splitmix64(static_cast<uint64_t>(index) ^ splitmix64(stream));
    const uint32_t u = static_cast<uint32_t>(h >> 32);
    return static_cast<float>(u) * (2.0f / 4294967296.0f) - 1.0f;
}

/// A stateful xorshift for places where a per-object stream is more natural than an index.
struct Rng {
    uint64_t s = 0x853c49e6748fea9bull;
    void seed(uint64_t v) { s = splitmix64(v ? v : 1); }
    inline float next() {
        s = splitmix64(s);
        const uint32_t u = static_cast<uint32_t>(s >> 32);
        return static_cast<float>(u) * (2.0f / 4294967296.0f) - 1.0f;
    }
};

// ---- One-pole -------------------------------------------------------------------------------
// y = c*x + (1-c)*y1. This is the loop filter in every one of the web's waveguides, with `c`
// exposed as `Cutoff` (sitar, chikari) or fixed at 0.4 (sarangi).

struct OnePole {
    float y1 = 0;
    inline float process(float x, float c) {
        y1 = c * x + (1.0f - c) * y1;
        return y1;
    }
    void reset() { y1 = 0; }
};

/// Phase delay in samples that `OnePole` adds at frequency `f`. The web app ignores this and is
/// therefore flat by about a sample — 30 cents at 900 Hz. Subtracting it from the delay-line
/// length is half of what makes the pitch tests pass; the other half is fractional delay.
inline double onePolePhaseDelay(double c, double f, double sr) {
    if (f <= 0 || sr <= 0) return 0;
    const double w = 2.0 * M_PI * f / sr;
    if (w < 1e-9) return c > 0 ? (1.0 - c) / c : 0.0;
    const double a = 1.0 - c;
    const double num = a * std::sin(w);
    const double den = 1.0 - a * std::cos(w);
    return std::atan2(num, den) / w;
}

// ---- Biquad ---------------------------------------------------------------------------------

struct Biquad {
    double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
    double x1 = 0, x2 = 0, y1 = 0, y2 = 0;

    inline double process(double x) {
        const double y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2;
        x2 = x1; x1 = x;
        y2 = y1; y1 = y;
        return y;
    }
    void resetState() { x1 = x2 = y1 = y2 = 0; }

    // woodblock.ts BiquadFilter.bandPass — the sarangi's bow filter and body resonators.
    void setBandPass(double sr, double f, double q) {
        const double omega = 2.0 * M_PI * f / sr;
        const double beta = std::sin(omega) / (2.0 * q);
        b0 = (std::sin(omega) / 2.0) / (1.0 + beta);
        b1 = 0;
        b2 = -b0;
        a1 = -2.0 * std::cos(omega) / (1.0 + beta);
        a2 = (1.0 - beta) / (1.0 + beta);
    }
    // woodblock.ts BiquadFilter.notch — the sarangi's 10 kHz notch.
    void setNotch(double sr, double f, double bw) {
        const double w0 = 2.0 * M_PI * f / sr;
        const double sw = std::sin(w0);
        const double alpha = sw * std::sinh(std::log(2.0) / 2.0 * bw * w0 / sw);
        const double a0 = 1.0 + alpha;
        b0 = 1.0 / a0;
        b1 = -2.0 * std::cos(w0) / a0;
        b2 = 1.0 / a0;
        a1 = -2.0 * std::cos(w0) / a0;
        a2 = (1.0 - alpha) / a0;
    }
    // Web Audio BiquadFilterNode 'lowpass' (RBJ cookbook, default Q = 1) — the sitar's
    // fundamental-tracking low-pass.
    void setLowPassRBJ(double sr, double f, double q) {
        f = std::min(f, sr * 0.45);
        const double w0 = 2.0 * M_PI * f / sr;
        const double alpha = std::sin(w0) / (2.0 * q);
        const double cw = std::cos(w0);
        const double a0 = 1.0 + alpha;
        b0 = (1.0 - cw) / 2.0 / a0;
        b1 = (1.0 - cw) / a0;
        b2 = b0;
        a1 = -2.0 * cw / a0;
        a2 = (1.0 - alpha) / a0;
    }
    // Web Audio BiquadFilterNode 'highpass' — the 5 Hz DC blocker.
    void setHighPassRBJ(double sr, double f, double q) {
        const double w0 = 2.0 * M_PI * f / sr;
        const double alpha = std::sin(w0) / (2.0 * q);
        const double cw = std::cos(w0);
        const double a0 = 1.0 + alpha;
        b0 = (1.0 + cw) / 2.0 / a0;
        b1 = -(1.0 + cw) / a0;
        b2 = b0;
        a1 = -2.0 * cw / a0;
        a2 = (1.0 - alpha) / a0;
    }
};

// ---- Klatt two-pole resonator -----------------------------------------------------------------
// klatt-syn's Resonator: unity gain at DC, poles at radius exp(-pi*bw/sr).

struct Resonator {
    double a = 1, b = 0, c = 0;
    double y1 = 0, y2 = 0;
    void set(double f, double bw, double sr) {
        const double r = std::exp(-M_PI * bw / sr);
        c = -(r * r);
        b = 2.0 * r * std::cos(2.0 * M_PI * f / sr);
        a = 1.0 - b - c;
    }
    inline double process(double x) {
        const double y = a * x + b * y1 + c * y2;
        y2 = y1;
        y1 = y;
        return y;
    }
    void resetState() { y1 = y2 = 0; }
};

// ---- Fractional delay line --------------------------------------------------------------------
// Third-order Lagrange interpolation. Linear interpolation would colour the loop and, worse,
// its group delay drifts with frequency; cubic keeps the delay accurate to ~1e-5 samples over
// the range the strings use, which is what holds the 880 Hz pitch test inside 2 cents.

struct FracDelay {
    std::vector<float> buf;
    int mask = 0;
    int writeIdx = 0;

    /// `capacity` is rounded up to a power of two and must exceed the longest delay by 4.
    void init(int capacity) {
        int n = 8;
        while (n < capacity) n <<= 1;
        buf.assign(static_cast<size_t>(n), 0.0f);
        mask = n - 1;
        writeIdx = 0;
    }
    void reset() {
        std::fill(buf.begin(), buf.end(), 0.0f);
        writeIdx = 0;
    }
    inline void write(float x) {
        buf[static_cast<size_t>(writeIdx)] = x;
        writeIdx = (writeIdx + 1) & mask;
    }
    /// The sample written `d` samples ago (d >= 1). Call before `write` for the current sample.
    inline float read(double d) const {
        const double maxD = static_cast<double>(mask) - 3.0;
        if (d < 1.0) d = 1.0;
        if (d > maxD) d = maxD;
        // Centre the cubic kernel: taps at n-1, n, n+1, n+2 around the fractional position.
        const double pos = static_cast<double>(writeIdx) - d;
        const int i1 = static_cast<int>(std::floor(pos));
        const double frac = pos - static_cast<double>(i1);
        const int size = mask + 1;
        const int base = i1 + size * 4;   // keep the indices positive before masking
        const float xm1 = buf[static_cast<size_t>((base - 1) & mask)];
        const float x0  = buf[static_cast<size_t>((base) & mask)];
        const float x1  = buf[static_cast<size_t>((base + 1) & mask)];
        const float x2  = buf[static_cast<size_t>((base + 2) & mask)];
        // Lagrange cubic through (-1, 0, 1, 2) evaluated at `frac`.
        const double c0 = -frac * (frac - 1.0) * (frac - 2.0) / 6.0;
        const double c1 = (frac + 1.0) * (frac - 1.0) * (frac - 2.0) / 2.0;
        const double c2 = -(frac + 1.0) * frac * (frac - 2.0) / 2.0;
        const double c3 = (frac + 1.0) * frac * (frac - 1.0) / 6.0;
        return static_cast<float>(c0 * xm1 + c1 * x0 + c2 * x1 + c3 * x2);
    }
};

// ---- Helpers -----------------------------------------------------------------------------------

inline bool finite(float x) { return std::isfinite(x); }

inline float flushDenormal(float x) {
    return (std::fabs(x) < 1e-25f) ? 0.0f : x;
}

inline double centsToRatio(double cents) { return std::exp2(cents / 1200.0); }

// ---- Gain glide -------------------------------------------------------------------------------
// A mixer gain set from the UI jumps; multiplied into the signal as is, the jump is a click, and
// a click on a slider track (which moves the knob all at once) is a loud one (#25). The glide
// ramps from where it is to each new target in a straight line over kGlideTime, restarting the
// ramp when the target moves again (a drag). Each block it hands back a start and a per-sample
// increment. A line, not a one-pole curve, so it lands exactly: a mute is silent 50 ms later.
// The first call snaps to the target, so a gain that never moves is applied exactly as before.

constexpr double kGlideTime = 0.05;   // seconds

struct Glide {
    float cur = 0;
    bool primed = false;
    float target = 0;
    float step = 0;
    int32_t remaining = 0;

    /// Advance over `frames` samples toward `to`. Sample i of the block gets g0 + dg * i.
    inline void advance(float to, int32_t frames, double sr, float& g0, float& dg) {
        if (!primed) { cur = target = to; primed = true; remaining = 0; }
        if (to != target) {
            target = to;
            remaining = static_cast<int32_t>(kGlideTime * sr + 0.5);
            if (remaining < 1) remaining = 1;
            step = (target - cur) / static_cast<float>(remaining);
        }
        g0 = cur;
        if (remaining <= 0 || frames <= 0) { dg = 0; return; }
        if (frames < remaining) {
            dg = step;
            cur += step * static_cast<float>(frames);
            remaining -= frames;
        } else {
            // The ramp ends inside this block: finish it over the block.
            dg = (target - cur) / static_cast<float>(frames);
            cur = target;
            remaining = 0;
        }
    }
};

} // namespace idtap

#endif // IDTAP_DSP_UTIL_H
