// vocal_ring.h — the SPSC ring that carries a vocal track's rendered voice to the audio thread.
//
// The voice (IDTAP's Klatt voice, a Rust library the Swift side drives) is rendered ahead of the
// playhead on a thread of its own, at the transport's speed and transposition, so what the ring holds
// is output samples, not musical ones. Every chunk says which stretch of playback it belongs to (its
// `tag`: the engine's vocal generation and loop pass) and where in that stretch it starts (output frames
// from the stretch's first). The reader asks for (tag, position): chunks of an earlier stretch, or behind
// the position, are released; chunks of a later stretch (the next loop pass, rendered before the wrap) wait.
// A jump of the transport is a new generation; the reader drops what is queued (`drop`), no lock needed.

#ifndef IDTAP_VOCAL_RING_H
#define IDTAP_VOCAL_RING_H

#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

namespace idtap {

class VocalRing {
public:
    static constexpr int32_t kChunkFrames = 512;
    // 31 chunks. The writer keeps one stream at most kAheadChunks ahead, so that when the material changes
    // under a sounding note there is room for the new stream beside the old one it is still playing.
    static constexpr int32_t kChunks = 32;
    static constexpr int32_t kAheadChunks = 15;  // 15 * 512 / 48000 = 0.16 s ahead of the playhead

    /// Control thread, before the engine renders.
    void allocate() {
        data_.assign(static_cast<size_t>(kChunks) * kChunkFrames, 0.0f);
        tag_.assign(static_cast<size_t>(kChunks), 0);
        pos_.assign(static_cast<size_t>(kChunks), 0);
        count_.assign(static_cast<size_t>(kChunks), 0);
    }

    // ---- writer side (the voice's render thread) ----

    int32_t writableFrames() const {
        const int64_t w = writeIdx_.load(std::memory_order_relaxed);
        const int64_t r = readIdx_.load(std::memory_order_acquire);
        const int64_t freeChunks = kChunks - (w - r) - 1;
        return freeChunks <= 0 ? 0 : static_cast<int32_t>(freeChunks) * kChunkFrames;
    }

    /// Frames queued for generation `generation` (the high half of a tag), all its passes.
    int32_t queuedFrames(uint32_t generation) const {
        const int64_t w = writeIdx_.load(std::memory_order_relaxed);
        const int64_t r = readIdx_.load(std::memory_order_acquire);
        int32_t n = 0;
        for (int64_t k = r; k < w; ++k) {
            const size_t slot = static_cast<size_t>(k % kChunks);
            if (static_cast<uint32_t>(tag_[slot] >> 32) == generation) n += count_[slot];
        }
        return n;
    }

    /// Pushes up to `frames` mono frames as chunks. Returns the frames accepted.
    int32_t push(const float* mono, int32_t frames, uint64_t tag, int64_t position) {
        if (data_.empty() || frames <= 0) return 0;
        int32_t done = 0;
        while (done < frames) {
            const int64_t w = writeIdx_.load(std::memory_order_relaxed);
            const int64_t r = readIdx_.load(std::memory_order_acquire);
            if (w - r >= kChunks - 1) break;
            const int32_t n = (frames - done) < kChunkFrames ? (frames - done) : kChunkFrames;
            const size_t slot = static_cast<size_t>(w % kChunks);
            std::memcpy(&data_[slot * static_cast<size_t>(kChunkFrames)], mono + done,
                        sizeof(float) * static_cast<size_t>(n));
            tag_[slot] = tag;
            pos_[slot] = position + done;
            count_[slot] = n;
            writeIdx_.store(w + 1, std::memory_order_release);
            done += n;
        }
        return done;
    }

    // ---- reader side (audio thread) ----

    /// Copies the frames of stretch `tag` from `position` on into `out` (which the caller has zeroed).
    /// Returns how many of the `frames` asked for were there.
    int32_t read(uint64_t tag, int64_t position, float* out, int32_t frames) {
        if (data_.empty() || frames <= 0) return 0;
        const int64_t end = position + frames;
        int64_t r = readIdx_.load(std::memory_order_relaxed);
        const int64_t w = writeIdx_.load(std::memory_order_acquire);
        while (r < w) {                                   // release earlier stretches and what is behind us
            const size_t slot = static_cast<size_t>(r % kChunks);
            if (tag_[slot] > tag || (tag_[slot] == tag && pos_[slot] + count_[slot] > position)) break;
            ++r;
            readIdx_.store(r, std::memory_order_release);
        }
        int32_t filled = 0;
        for (int64_t k = r; k < w; ++k) {
            const size_t slot = static_cast<size_t>(k % kChunks);
            if (tag_[slot] != tag) break;                 // a later stretch: not yet
            const int64_t chunkPos = pos_[slot];
            if (chunkPos >= end) break;
            const int64_t from = chunkPos > position ? chunkPos : position;
            const int64_t chunkEnd = chunkPos + count_[slot];
            const int64_t to = chunkEnd < end ? chunkEnd : end;
            if (to <= from) continue;
            std::memcpy(out + (from - position),
                        &data_[slot * static_cast<size_t>(kChunkFrames) + static_cast<size_t>(from - chunkPos)],
                        sizeof(float) * static_cast<size_t>(to - from));
            filled += static_cast<int32_t>(to - from);
        }
        return filled;
    }

    /// How many of the `frames` from `position` of stretch `tag` are in the ring, in one run from
    /// `position`. Releases nothing: a later stretch can be looked for while an earlier one still plays.
    int32_t available(uint64_t tag, int64_t position, int32_t frames) const {
        if (data_.empty() || frames <= 0) return 0;
        const int64_t r = readIdx_.load(std::memory_order_relaxed);
        const int64_t w = writeIdx_.load(std::memory_order_acquire);
        int64_t have = position;
        const int64_t end = position + frames;
        for (int64_t k = r; k < w && have < end; ++k) {
            const size_t slot = static_cast<size_t>(k % kChunks);
            if (tag_[slot] != tag) continue;
            const int64_t chunkEnd = pos_[slot] + count_[slot];
            if (pos_[slot] <= have && chunkEnd > have) have = chunkEnd;
        }
        return static_cast<int32_t>((have < end ? have : end) - position);
    }

    /// Releases everything queued, so the writer has the whole ring for what comes next (after a jump
    /// nothing queued will be played, and while paused nothing would otherwise read it out).
    void drop() { readIdx_.store(writeIdx_.load(std::memory_order_acquire), std::memory_order_release); }

private:
    std::vector<float> data_;
    std::vector<uint64_t> tag_;
    std::vector<int64_t> pos_;
    std::vector<int32_t> count_;
    std::atomic<int64_t> writeIdx_{0};
    std::atomic<int64_t> readIdx_{0};
};

} // namespace idtap

#endif // IDTAP_VOCAL_RING_H
