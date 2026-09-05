// TestSupport — analysis helpers and score builders for the engine tests.
//
// The pitch tests need real measurements, not eyeballing: a windowed FFT with parabolic peak
// interpolation for steady tones, and an autocorrelation estimator for the glides, where the
// pitch moves across the analysis window and an FFT peak smears.

import Foundation
import IDTAPScore

// MARK: - FFT

/// In-place iterative radix-2 FFT. `n` must be a power of two.
func fft(real: inout [Double], imag: inout [Double]) {
    let n = real.count
    precondition(n > 0 && (n & (n - 1)) == 0, "FFT length must be a power of two")
    var j = 0
    for i in 0..<(n - 1) {
        if i < j {
            real.swapAt(i, j)
            imag.swapAt(i, j)
        }
        var k = n >> 1
        while k <= j {
            j -= k
            k >>= 1
        }
        j += k
    }
    var len = 2
    while len <= n {
        let ang = -2.0 * Double.pi / Double(len)
        let wr = cos(ang), wi = sin(ang)
        var i = 0
        while i < n {
            var cr = 1.0, ci = 0.0
            for k in 0..<(len / 2) {
                let ur = real[i + k], ui = imag[i + k]
                let vr = real[i + k + len / 2] * cr - imag[i + k + len / 2] * ci
                let vi = real[i + k + len / 2] * ci + imag[i + k + len / 2] * cr
                real[i + k] = ur + vr
                imag[i + k] = ui + vi
                real[i + k + len / 2] = ur - vr
                imag[i + k + len / 2] = ui - vi
                let nr = cr * wr - ci * wi
                ci = cr * wi + ci * wr
                cr = nr
            }
            i += len
        }
        len <<= 1
    }
}

/// Frequency of the strongest spectral peak in `samples[range]`, Hann-windowed, with parabolic
/// interpolation of the log magnitudes. `minHz` skips the DC skirt.
func spectralPeakHz(_ samples: [Float], sampleRate: Double, from start: Int, count: Int,
                    minHz: Double = 40, maxHz: Double = 8000) -> Double {
    var n = 1
    while n < count { n <<= 1 }
    var re = [Double](repeating: 0, count: n)
    var im = [Double](repeating: 0, count: n)
    for i in 0..<count {
        let idx = start + i
        guard idx < samples.count else { break }
        let w = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(count - 1))
        re[i] = Double(samples[idx]) * w
    }
    fft(real: &re, imag: &im)

    let binHz = sampleRate / Double(n)
    let lo = max(1, Int(minHz / binHz))
    let hi = min(n / 2 - 2, Int(maxHz / binHz))
    guard hi > lo else { return 0 }
    var best = lo
    var bestMag = 0.0
    for k in lo...hi {
        let m = re[k] * re[k] + im[k] * im[k]
        if m > bestMag { bestMag = m; best = k }
    }
    guard bestMag > 0 else { return 0 }
    func logMag(_ k: Int) -> Double {
        let m = re[k] * re[k] + im[k] * im[k]
        return 0.5 * log(max(m, 1e-300))
    }
    let a = logMag(best - 1), b = logMag(best), c = logMag(best + 1)
    let denom = a - 2 * b + c
    let delta = denom != 0 ? 0.5 * (a - c) / denom : 0
    return (Double(best) + delta) * binHz
}

/// Instantaneous pitch by normalised autocorrelation over a short window; robust while the pitch
/// is gliding, where a spectral peak smears across several bins.
func autocorrelationHz(_ samples: [Float], sampleRate: Double, centerSeconds: Double,
                       windowSeconds: Double = 0.06,
                       minHz: Double = 80, maxHz: Double = 1600) -> Double {
    let win = Int(windowSeconds * sampleRate)
    let start = max(0, Int(centerSeconds * sampleRate) - win / 2)
    let maxLag = min(Int(sampleRate / minHz), win - 1)
    let minLag = max(2, Int(sampleRate / maxHz))
    guard start + win + maxLag < samples.count, maxLag > minLag else { return 0 }

    var x = [Double](repeating: 0, count: win)
    for i in 0..<win { x[i] = Double(samples[start + i]) }
    let mean = x.reduce(0, +) / Double(win)
    for i in 0..<win { x[i] -= mean }

    func corr(_ lag: Int) -> Double {
        var num = 0.0, e1 = 0.0, e2 = 0.0
        for i in 0..<win {
            let a = x[i]
            let b = Double(samples[start + i + lag])
            num += a * b
            e1 += a * a
            e2 += b * b
        }
        let d = (e1 * e2).squareRoot()
        return d > 0 ? num / d : 0
    }

    var bestLag = minLag
    var bestVal = -2.0
    for lag in minLag...maxLag {
        let c = corr(lag)
        if c > bestVal { bestVal = c; bestLag = lag }
    }
    guard bestLag > minLag, bestLag < maxLag else { return sampleRate / Double(bestLag) }
    let cm = corr(bestLag - 1), c0 = bestVal, cp = corr(bestLag + 1)
    let denom = cm - 2 * c0 + cp
    let delta = denom != 0 ? 0.5 * (cm - cp) / denom : 0
    return sampleRate / (Double(bestLag) + delta)
}

/// Cents between two frequencies.
func cents(_ a: Double, _ b: Double) -> Double { 1200.0 * log2(a / b) }

/// Time of the first sample whose magnitude exceeds `relative` × the signal's peak.
func firstOnsetSeconds(_ samples: [Float], sampleRate: Double, relative: Double = 0.01) -> Double? {
    var peak: Float = 0
    for s in samples { peak = max(peak, abs(s)) }
    guard peak > 0 else { return nil }
    let threshold = Float(relative) * peak
    for (i, s) in samples.enumerated() where abs(s) > threshold {
        return Double(i) / sampleRate
    }
    return nil
}

/// Times of every onset: the start of each run where the signal rises above the threshold after
/// at least `gapSeconds` below it.
func onsetTimes(_ samples: [Float], sampleRate: Double, relative: Double = 0.05,
                gapSeconds: Double = 0.03) -> [Double] {
    var peak: Float = 0
    for s in samples { peak = max(peak, abs(s)) }
    guard peak > 0 else { return [] }
    let threshold = Float(relative) * peak
    let gap = Int(gapSeconds * sampleRate)
    var times: [Double] = []
    var belowFor = gap
    for (i, s) in samples.enumerated() {
        if abs(s) > threshold {
            if belowFor >= gap { times.append(Double(i) / sampleRate) }
            belowFor = 0
        } else {
            belowFor += 1
        }
    }
    return times
}

func rms(_ samples: ArraySlice<Float>) -> Double {
    guard !samples.isEmpty else { return 0 }
    var sum = 0.0
    for s in samples { sum += Double(s) * Double(s) }
    return (sum / Double(samples.count)).squareRoot()
}

func allFinite(_ samples: [Float]) -> Bool { samples.allSatisfy { $0.isFinite } }

func peakLevel(_ samples: [Float]) -> Float { samples.reduce(0) { max($0, abs($1)) } }

// MARK: - Score builders

func lg(_ hz: Double) -> Float { Float(log2(hz)) }

/// A steady tone on one string, with a single articulation at `pluckAt` when given.
func steadyScore(instrument: ScoreInstrument, hz: Double, duration: Double,
                 pluckAt: Double? = nil, points: Int = 2,
                 vowel: Int32? = nil) -> Score {
    let arts = pluckAt.map { [ScoreArticulation(time: $0, kind: .pluck, amplitude: 0.5)] } ?? []
    let seg = ScoreSegment(start: 0, duration: duration,
                           logFreq: [Float](repeating: lg(hz), count: points),
                           articulations: arts,
                           vowel: vowel,
                           fromSilence: true, toSilence: true)
    return Score(duration: duration,
                 tracks: [ScoreTrack(instrument: instrument,
                                     instrumentationName: "\(instrument)",
                                     strings: [ScoreString(segments: [seg])])])
}

/// A glide from `fromHz` to `toHz`, sampled every 5 ms as Core would.
func glideScore(instrument: ScoreInstrument, fromHz: Double, toHz: Double, duration: Double,
                pluckAt: Double? = nil, vowel: Int32? = nil) -> Score {
    let count = max(2, Int(duration / 0.005) + 1)
    var points = [Float](repeating: 0, count: count)
    for i in 0..<count {
        let x = Double(i) / Double(count - 1)
        points[i] = Float(log2(fromHz) + (log2(toHz) - log2(fromHz)) * x)
    }
    let arts = pluckAt.map { [ScoreArticulation(time: $0, kind: .pluck, amplitude: 0.5)] } ?? []
    let seg = ScoreSegment(start: 0, duration: duration, logFreq: points,
                           articulations: arts, vowel: vowel,
                           fromSilence: true, toSilence: true)
    return Score(duration: duration,
                 tracks: [ScoreTrack(instrument: instrument,
                                     instrumentationName: "\(instrument)",
                                     strings: [ScoreString(segments: [seg])])])
}

/// Formant frequencies read out of a rendered vowel.
///
/// A voiced spectrum peaks at harmonics of f0, not at formants, so a bare peak-pick is quantised
/// to the fundamental — up to 18 % of F1 at 110 Hz. The fix is on the synthesis side rather than
/// the analysis side: render the vowel over a slow pitch glide so that every harmonic sweeps a
/// band, which fills the comb in while leaving the (fixed) formant envelope alone. What is left
/// only needs a light smoothing and a +6 dB/octave pre-emphasis to undo the glottal pulse's own
/// spectral tilt, which otherwise drags every peak estimate downwards.
///
/// Returns the peak frequencies in ascending order.
func formantPeaks(_ samples: [Float], sampleRate: Double, from start: Int, count: Int,
                  smoothHz: Double = 120, minHz: Double = 150, maxHz: Double = 3500) -> [Double] {
    var n = 1
    while n < count { n <<= 1 }
    var re = [Double](repeating: 0, count: n)
    var im = [Double](repeating: 0, count: n)
    for i in 0..<count {
        let idx = start + i
        guard idx < samples.count else { break }
        let w = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(count - 1))
        re[i] = Double(samples[idx]) * w
    }
    fft(real: &re, imag: &im)

    let binHz = sampleRate / Double(n)
    let half = n / 2
    var mag = [Double](repeating: 0, count: half)
    for k in 0..<half {
        mag[k] = (re[k] * re[k] + im[k] * im[k]).squareRoot() * Double(max(1, k))
    }

    let width = max(3, Int(smoothHz / binHz) | 1)
    var kernel = [Double](repeating: 0, count: width)
    var kSum = 0.0
    for i in 0..<width {
        kernel[i] = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(width - 1))
        kSum += kernel[i]
    }
    let lo = max(1, Int(minHz / binHz))
    let hi = min(half - 2, Int(maxHz / binHz))
    guard hi > lo + 1 else { return [] }

    // Only the search band needs smoothing; above `maxHz` there is nothing to find, and the
    // convolution is the expensive part of this function.
    var envelope = [Double](repeating: 0, count: half)
    let radius = width / 2
    for k in max(0, lo - 1)...min(half - 1, hi + 1) {
        var acc = 0.0
        for j in 0..<width {
            let idx = k + j - radius
            if idx >= 0 && idx < half { acc += mag[idx] * kernel[j] }
        }
        envelope[k] = acc / kSum
    }
    var peaks: [Double] = []
    for k in (lo + 1)...(hi - 1) where envelope[k] > envelope[k - 1] && envelope[k] >= envelope[k + 1] {
        let a = envelope[k - 1], b = envelope[k], c = envelope[k + 1]
        let denom = a - 2 * b + c
        let delta = denom != 0 ? 0.5 * (a - c) / denom : 0
        peaks.append((Double(k) + delta) * binHz)
    }
    return peaks
}

/// The engine's vowel table, mirrored for the tests: kVowelParams[kVowelRowForVowel[v]][1].
/// Rows 1 and 3 hold their start set, which is why the second entry repeats there.
let vowelEndFormants: [[Double]] = {
    let params: [[[Double]]] = [
        [[310, 2020, 2960], [290, 2070, 2960]],
        [[400, 1800, 2570], [400, 1800, 2570]],
        [[480, 1720, 2520], [330, 2020, 2600]],
        [[530, 1680, 2500], [530, 1680, 2500]],
        [[620, 1660, 2430], [650, 1490, 2470]],
        [[700, 1220, 2600], [700, 1220, 2600]],
        [[600,  990, 2570], [630, 1040, 2600]],
        [[620, 1220, 2550], [620, 1220, 2550]],
        [[540, 1100, 2300], [450,  900, 2300]],
        [[450, 1100, 2350], [500, 1180, 2390]],
        [[350, 1250, 2200], [320,  900, 2200]],
        [[470, 1270, 1540], [420, 1310, 1540]],
        [[660, 1200, 2550], [400, 1880, 2500]],
        [[640, 1230, 2550], [420,  940, 2350]],
        [[550,  960, 2400], [360, 1820, 2450]],
    ]
    let rowForVowel = [7, 6, 1, 0, 9, 10, 2, 3, 8, 5, 7]
    return rowForVowel.map { params[$0][1] }
}()
