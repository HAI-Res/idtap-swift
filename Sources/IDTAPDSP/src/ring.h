// ring.h — the SPSC ring that carries decoded recording PCM from Swift's I/O thread to the
// audio thread.
//
// Chunked rather than sample-granular on purpose. Every chunk carries the musical-time frame
// position of its first frame, so the reader can resynchronise by itself: it drops chunks that
// are behind the position it wants and outputs silence while the writer catches up. Chunks
// ahead of the reader are left where they are — the reader will get to them — so the only thing
// that ever throws data away deliberately is a transport jump (`dropStale`), which the engine
// pairs with a re-seek request to the writer. Nothing has to be reset under a lock, and neither
// side ever blocks the other.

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

    /// Fills `outL`/`outR` with `frames` frames starting at musical frame `position`. Returns the
    /// number of frames actually copied; the rest of the buffer is left untouched by this call.
    ///
    /// Chunks entirely behind `position` are released. Nothing else is: a chunk the request only
    /// reaches into (the interpolator reads two frames past its sub-block) stays for the next
    /// call, and a chunk that starts ahead of the request is left for a later one. Dropping
    /// "ahead" chunks here used to be how a backwards seek was survived, but the same rule fired
    /// whenever the reader legitimately moved back — the stretcher runs ahead of the transport and
    /// falls back to it when the speed returns to 1 — and threw the whole ring away for good.
    int32_t read(int64_t position, float* outL, float* outR, int32_t frames) {
        if (data_.empty() || frames <= 0) return 0;
        const int64_t end = position + frames;
        int64_t r = readIdx_.load(std::memory_order_relaxed);
        const int64_t w = writeIdx_.load(std::memory_order_acquire);
        while (r < w) {                                     // release what is entirely behind us
            const size_t slot = static_cast<size_t>(r % kChunks);
            if (pos_[slot] + count_[slot] > position) break;
            ++r;
            readIdx_.store(r, std::memory_order_release);
        }
        int32_t filled = 0;
        for (int64_t k = r; k < w; ++k) {                   // walk forward without releasing
            const size_t slot = static_cast<size_t>(k % kChunks);
            const int64_t chunkPos = pos_[slot];
            if (chunkPos >= end) break;                     // ahead of the whole request
            const int64_t from = chunkPos > position ? chunkPos : position;
            const int64_t chunkEnd = chunkPos + count_[slot];
            const int64_t to = chunkEnd < end ? chunkEnd : end;
            if (to <= from) continue;
            const float* src = &data_[slot * static_cast<size_t>(kChunkFrames) * 2 +
                                      static_cast<size_t>(from - chunkPos) * 2];
            float* dl = outL + (from - position);
            float* dr = outR + (from - position);
            const int32_t n = static_cast<int32_t>(to - from);
            for (int32_t i = 0; i < n; ++i) {
                dl[i] = src[i * 2];
                dr[i] = src[i * 2 + 1];
            }
            filled += n;
        }
        return filled;
    }

    /// Drops every chunk at the front that cannot serve `position` — behind it or ahead of it.
    ///
    /// Reader thread, at a transport jump only. After a jump the ring is full of what was
    /// buffered for the old position; the writer has nowhere to put the new data until that is
    /// gone, and `read` never drops what is ahead of it. The engine publishes the new position to
    /// the writer at the same moment, so what is dropped here is about to be replaced.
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

    /// Drops everything. Reader thread, when the recording behind the chunks has been replaced.
    void dropAll() {
        readIdx_.store(writeIdx_.load(std::memory_order_acquire), std::memory_order_release);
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
