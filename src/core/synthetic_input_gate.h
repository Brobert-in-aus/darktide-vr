#pragma once

#include "core/input_source.h"

#include <atomic>
#include <cstdint>

namespace darktidevr::core {

// Lock between synthetic (test) input and the game. It is closed by default.
// Lua opens it for one read, after checking the game mode and the session in
// the same call; a read that nobody opened it for gets neutral input. Live
// samples pass without touching it.
class SyntheticInputGate {
 public:
  static constexpr std::uint64_t kPermitLifetimeNs = 100'000'000ULL;

  void permit(bool allowed, std::uint64_t now_ns) {
    permitted_until_ns_.store(allowed ? now_ns + kPermitLifetimeNs : 0,
                              std::memory_order_release);
  }

  bool admit(InputSource source, std::uint64_t now_ns) {
    if (source == InputSource::live) {
      return true;
    }
    return permitted_until_ns_.exchange(0, std::memory_order_acq_rel) > now_ns;
  }

 private:
  std::atomic<std::uint64_t> permitted_until_ns_{};
};

}  // namespace darktidevr::core
