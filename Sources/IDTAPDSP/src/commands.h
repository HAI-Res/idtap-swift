// commands.h — the SPSC command queue between the control thread and the audio thread.
//
// Anything that has to take effect at a block boundary, in order, goes through here: transport
// jumps, score swaps, auditions. Continuous values that can simply be read (gains, speed) are
// plain atomics on the engine instead. The queue never allocates and never blocks; if it
// overflows the control thread drops the command and says so, which in practice cannot happen
// because the queue holds far more than a UI can generate in one buffer period.

#ifndef IDTAP_COMMANDS_H
#define IDTAP_COMMANDS_H

#include <atomic>
#include <cstdint>

namespace idtap {

enum class CommandType : int32_t {
    None = 0,
    SetProgram,     // ptr = Program*
    Seek,           // a = musical seconds
    Play,
    Pause,
    SetLoop,        // i = enabled, a = start, b = end
    Audition,       // i = instrument, a = frequency, b = duration
    RecordingReset, // a new recording is behind the ring: drop what is held, ask for the transport
    VocalRestart,   // i = serial: the vocal tracks have new material, start a new generation
    AuditionPcm,    // ptr = AuditionClip*: play it once
};

struct Command {
    CommandType type = CommandType::None;
    int32_t i = 0;
    double a = 0;
    double b = 0;
    void* ptr = nullptr;
};

template <int Capacity>
class CommandQueue {
public:
    bool push(const Command& c) {
        const uint32_t w = write_.load(std::memory_order_relaxed);
        const uint32_t r = read_.load(std::memory_order_acquire);
        if (w - r >= static_cast<uint32_t>(Capacity)) return false;
        slots_[w % Capacity] = c;
        write_.store(w + 1, std::memory_order_release);
        return true;
    }
    bool pop(Command& out) {
        const uint32_t r = read_.load(std::memory_order_relaxed);
        const uint32_t w = write_.load(std::memory_order_acquire);
        if (r == w) return false;
        out = slots_[r % Capacity];
        read_.store(r + 1, std::memory_order_release);
        return true;
    }

private:
    Command slots_[Capacity];
    std::atomic<uint32_t> write_{0};
    std::atomic<uint32_t> read_{0};
};

} // namespace idtap

#endif // IDTAP_COMMANDS_H
