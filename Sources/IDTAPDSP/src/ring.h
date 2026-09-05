// ring.h — the SPSC ring that carries decoded recording PCM from Swift's I/O thread to the
// audio thread.
//
// Chunked rather than sample-granular on purpose. Every chunk carries the musical-time frame
// position of its first frame, so the reader can resynchronise by itself after a seek: it drops
// chunks that are behind the position it wants and outputs silence while the writer catches up.
// Nothing has to be reset under a lock, and neither side ever blocks the other.

#ifndef IDTAP_RING_H
#define IDTAP_RING_H

#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

namespace idtap {

class RecordingRing {
public:
    static constexpr int32_t kChunkFrames = 1024;   // stereo frames per chunk
    static constexpr int32_t kChunks = 64;          // 64 * 1024 / 48000 ≈ 1.37 s of lookahead

    RecordingRing() { reset(); }

    /// Control thread, before streaming starts.
    void allocate() {
        data_.assign(static_cast<size_t>(kChunks) * kChunkFrames * 2, 0.0f);
        pos_.assign(static_cast<size_t>(kChunks), -1);
        count_.assign(static_cast<size_t>(kChunks), 0);
        reset();
    }

    void reset() {
        writeIdx_.store(0, std::memory_order_relaxed);
        readIdx_.store(0, std::memory_order_relaxed);
    }

    // ---- writer side (Swift I/O thread) ----

    int32_t writableFrames() const {
        const int64_t w = writeIdx_.load(std::memory_order_relaxed);
        const int64_t r = readIdx_.load(std::memory_order_acquire);
        const int64_t freeChunks = kChunks - (w - r) - 1;
        return freeChunks <= 0 ? 0 : static_cast<int32_t>(freeChunks) * kChunkFrames;
    }

    /// Pushes up to `frames` interleaved stereo frames as whole chunks. Returns frames accepted.
    int32_t push(const float* interleaved, int32_t frames, int64_t positionFrames) {
        if (data_.empty() || frames <= 0) return 0;
        int32_t done = 0;
        while (done < frames) {
            const int64_t w = writeIdx_.load(std::memory_order_relaxed);
            const int64_t r = readIdx_.load(std::memory_order_acquire);
            if (w - r >= kChunks - 1) break;
            const int32_t n = (frames - done) < kChunkFrames ? (frames - done) : kChunkFrames;
            const size_t slot = static_cast<size_t>(w % kChunks);
            float* dst = &data_[slot * static_cast<size_t>(kChunkFrames) * 2];
            std::memcpy(dst, interleaved + static_cast<size_t>(done) * 2,
                        sizeof(float) * static_cast<size_t>(n) * 2);
            pos_[slot] = positionFrames + done;
            count_[slot] = n;
            writeIdx_.store(w + 1, std::memory_order_release);
            done += n;
        }
        return done;
    }

    // ---- reader side (audio thread) ----

    /// Fills `outL`/`outR` with `frames` frames starting at musical frame `position`, advancing
    /// the ring past chunks that are entirely behind it. Returns the number of frames actually
    /// filled from the ring; the rest of the buffer is left untouched by this call.
    int32_t read(int64_t position, float* outL, float* outR, int32_t frames) {
        if (data_.empty() || frames <= 0) return 0;
        int32_t filled = 0;
        while (filled < frames) {
            const int64_t r = readIdx_.load(std::memory_order_relaxed);
            const int64_t w = writeIdx_.load(std::memory_order_acquire);
            if (r >= w) break;                              // starved
            const size_t slot = static_cast<size_t>(r % kChunks);
            const int64_t chunkPos = pos_[slot];
            const int32_t chunkLen = count_[slot];
            const int64_t want = position + filled;
            if (chunkPos + chunkLen <= want) {              // stale: entirely behind us
                readIdx_.store(r + 1, std::memory_order_release);
                continue;
            }
            if (chunkPos > want) {
                // Only a seek can leave the ring holding data from ahead of where we now are —
                // in normal running the writer trails the reader — so this chunk belongs to the
                // position we jumped away from. Drop it and wait for the writer to re-seek.
                readIdx_.store(r + 1, std::memory_order_release);
                continue;
            }
            const int32_t offset = static_cast<int32_t>(want - chunkPos);
            int32_t n = chunkLen - offset;
            if (n > frames - filled) n = frames - filled;
            const float* src = &data_[slot * static_cast<size_t>(kChunkFrames) * 2 +
                                      static_cast<size_t>(offset) * 2];
            for (int32_t i = 0; i < n; ++i) {
                outL[filled + i] = src[i * 2];
                outR[filled + i] = src[i * 2 + 1];
            }
            filled += n;
            if (offset + n >= chunkLen) readIdx_.store(r + 1, std::memory_order_release);
            else break;                                     // partially consumed; keep the chunk
        }
        return filled;
    }

    /// Drops every chunk at the front that cannot serve `position`.
    ///
    /// Reader thread. `read` already does this as it goes, but only while playback is running;
    /// after a seek with the transport stopped the ring stays full of what was buffered for the
    /// old position, the writer has nowhere to put the new data, and playback then starts with a
    /// gap while the reader drains the stale chunks one block at a time. Calling this once per
    /// render callback frees the space immediately, whether or not anything is playing.
    void dropStale(int64_t position) {
        while (true) {
            const int64_t r = readIdx_.load(std::memory_order_relaxed);
            const int64_t w = writeIdx_.load(std::memory_order_acquire);
            if (r >= w) return;
            const size_t slot = static_cast<size_t>(r % kChunks);
            const int64_t chunkPos = pos_[slot];
            const int32_t chunkLen = count_[slot];
            if (chunkPos + chunkLen <= position || chunkPos > position) {
                readIdx_.store(r + 1, std::memory_order_release);
                continue;
            }
            return;
        }
    }

    /// Musical frame position of the first frame still held, or -1 when empty. Reader thread.
    int64_t frontPosition() const {
        const int64_t r = readIdx_.load(std::memory_order_relaxed);
        const int64_t w = writeIdx_.load(std::memory_order_acquire);
        if (r >= w) return -1;
        return pos_[static_cast<size_t>(r % kChunks)];
    }

    bool allocated() const { return !data_.empty(); }

private:
    std::vector<float> data_;
    std::vector<int64_t> pos_;
    std::vector<int32_t> count_;
    std::atomic<int64_t> writeIdx_{0};
    std::atomic<int64_t> readIdx_{0};
};

} // namespace idtap

#endif // IDTAP_RING_H
