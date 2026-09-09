// RecordingStreamer — decodes the transcribed recording and feeds it to the engine.
//
// The engine never touches the filesystem: it reads PCM out of a lock-free ring that this class
// fills from a dedicated thread. Decoding runs ahead of playback by whatever the ring holds
// (1.37 s at 48 kHz). The engine says where it wants data from through
// idtap_engine_recording_wanted_position — at load, after a seek, at a loop wrap, whenever its
// read position jumps — and the streamer seeks the file and pushes from there; it pushes
// nothing until it has been told a position once. Chunks carry their own musical position, so
// the engine drops whatever is stale without either side taking a lock.
//
// Formats: AVAudioFile opens everything the server serves, Ogg Opus included — verified against
// real .opus transcriptions on macOS 15, so libopus does not need vendoring (see
// Sources/IDTAPAudio/HANDOFF.md). Anything AVAudioFile can read is converted to the engine's
// sample rate as interleaved stereo float by AVAudioConverter.

import AVFoundation
import Foundation
import IDTAPDSP
import os

final class RecordingStreamer {
    /// Frames per push. The ring's chunk is 1024; pushing that much at a time keeps the ring's
    /// bookkeeping to one entry per read.
    private static let chunkFrames: AVAudioFrameCount = 1024

    private let handle: OpaquePointer
    private let engineRate: Double
    private let file: AVAudioFile
    private let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter
    private let inputBuffer: AVAudioPCMBuffer
    private let outputBuffer: AVAudioPCMBuffer
    /// File frames per engine frame; 1 for the 48 kHz files the server serves.
    private let rateRatio: Double

    private var thread: Thread?
    private let stopped = ManagedAtomicFlag()
    /// Signalled when the streaming thread has left `run`, so `stop` can wait for it.
    private let finished = DispatchSemaphore(value: 0)

    /// Position, in engine frames, of the next frame to be pushed. Streaming thread only.
    private var pushPosition: Int64 = 0
    private var atEnd = false

    let lengthFrames: Int64
    let sourceFormat: AVAudioFormat
    /// Musical frame 0 maps to this file position (engine frames): the piece's excerpt start.
    private let offsetFrames: Int64

    init(url: URL, handle: OpaquePointer, engineRate: Double, offsetSeconds: Double = 0, lengthSeconds: Double? = nil) throws {
        self.handle = handle
        self.engineRate = engineRate
        self.offsetFrames = Int64((max(0, offsetSeconds) * engineRate).rounded())
        do {
            self.file = try AVAudioFile(forReading: url)
        } catch {
            throw AudioEngineError.unsupportedFile("\(url.lastPathComponent): \(error.localizedDescription)")
        }
        self.sourceFormat = file.fileFormat
        guard let out = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: engineRate, channels: 2, interleaved: true),
              let conv = AVAudioConverter(from: file.processingFormat, to: out),
              let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: Self.chunkFrames * 2),
              let outBuf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: Self.chunkFrames)
        else {
            throw AudioEngineError.unsupportedFile("\(url.lastPathComponent): cannot convert \(file.processingFormat)")
        }
        self.outputFormat = out
        self.converter = conv
        self.inputBuffer = inBuf
        self.outputBuffer = outBuf
        self.rateRatio = file.processingFormat.sampleRate / engineRate
        let fileEngineFrames = Int64((Double(file.length) / rateRatio).rounded())
        var length = max(0, fileEngineFrames - offsetFrames)
        if let l = lengthSeconds { length = min(length, Int64((l * engineRate).rounded())) }
        self.lengthFrames = length
    }

    func start() {
        idtap_engine_recording_set_length(handle, lengthFrames)
        let done = finished
        let t = Thread { [weak self] in
            self?.run()
            done.signal()
        }
        t.name = "idtap.recording"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    /// Stops the thread and waits for it to leave, so that no push of this recording can land
    /// after the engine has been told the recording is gone — or after the next streamer has
    /// started pushing its own, which would make two writers on a single-writer ring.
    func stop() {
        stopped.set()
        if thread != nil { _ = finished.wait(timeout: .now() + 2.0) }
        thread = nil
        idtap_engine_recording_clear(handle)
    }

    // MARK: - The streaming thread

    private func run() {
        // Nothing is pushed until the engine has said where to start: it publishes the transport
        // position after `recording_set_length`, once the ring has been cleared of the previous
        // recording. Starting at 0 on our own filled the ring with the top of the file whatever
        // the transport was doing.
        var positioned = false
        while !stopped.isSet {
            let wanted = idtap_engine_recording_wanted_position(handle)
            if wanted >= 0 {
                seek(to: wanted)
                positioned = true
            }

            var pushedAnything = false
            while positioned, !stopped.isSet, !atEnd, pushPosition < lengthFrames,
                  idtap_engine_recording_writable(handle) >= Int32(Self.chunkFrames) {
                if !pushNextChunk() { break }
                pushedAnything = true
                // The position is consumed by reading it, so it has to be acted on here and not
                // left for the next turn of the outer loop, or a seek would be dropped.
                let next = idtap_engine_recording_wanted_position(handle)
                if next >= 0 {
                    seek(to: next)
                    break
                }
            }
            if !pushedAnything { Thread.sleep(forTimeInterval: 0.004) }
        }
    }

    private func seek(to engineFrame: Int64) {
        let fileFrame = Int64((Double(engineFrame + offsetFrames) * rateRatio).rounded())
        file.framePosition = max(0, min(fileFrame, file.length))
        // Rebuilt rather than reset: once AVAudioConverter has been handed .endOfStream it can
        // keep reporting it, and then every seek after the first time the file runs out produces
        // silence. Building one costs microseconds on a thread that is about to do file I/O.
        if let fresh = AVAudioConverter(from: file.processingFormat, to: outputFormat) {
            converter = fresh
        } else {
            converter.reset()
        }
        pushPosition = engineFrame
        atEnd = file.framePosition >= file.length || engineFrame >= lengthFrames
    }

    /// Returns false when there is nothing more to read.
    private func pushNextChunk() -> Bool {
        var error: NSError?
        var readFailed = false
        let status = converter.convert(to: outputBuffer, error: &error) { [self] wanted, outStatus in
            inputBuffer.frameLength = min(wanted, inputBuffer.frameCapacity)
            do {
                try file.read(into: inputBuffer, frameCount: inputBuffer.frameLength)
            } catch {
                readFailed = true
                outStatus.pointee = .endOfStream
                return nil
            }
            if inputBuffer.frameLength == 0 {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status == .error || readFailed {
            atEnd = true
            return false
        }
        let frames = Int32(outputBuffer.frameLength)
        if frames > 0, let data = outputBuffer.floatChannelData?[0] {
            // The converter has already consumed the input for these frames, so they cannot be
            // handed back: push until the ring takes all of them. The caller only gets here with
            // a whole chunk free, so the retry is a safety net rather than the usual path.
            var offset: Int32 = 0
            var attempts = 0
            while offset < frames, !stopped.isSet, attempts < 500 {
                let accepted = idtap_engine_recording_push(handle, data + Int(offset) * 2,
                                                           frames - offset, pushPosition)
                if accepted <= 0 {
                    attempts += 1
                    Thread.sleep(forTimeInterval: 0.002)
                    continue
                }
                offset += accepted
                pushPosition += Int64(accepted)
            }
        }
        if status == .endOfStream || frames == 0 {
            atEnd = true
            return false
        }
        return true
    }
}

/// A one-shot stop flag for the streaming thread. `Thread` offers no cancellation of its own.
/// Only the control thread and the streaming thread touch it — never the audio thread — so a
/// lock is the right tool and there is no reason to pull in swift-atomics for one bit.
final class ManagedAtomicFlag {
    private var lock = os_unfair_lock_s()
    private var value = false
    func set() {
        os_unfair_lock_lock(&lock)
        value = true
        os_unfair_lock_unlock(&lock)
    }
    var isSet: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return value
    }
}
