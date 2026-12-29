#pragma once

#include <cctype>
#include <cstdint>
#include <string>
#include <string_view>

namespace darktidevr::core {

// Who produced a shared input sample. Synthetic is the zero value on purpose:
// a writer that forgets to declare itself, and a zeroed mapping, count as test
// input and stay locked out of play. Only the viewer's tracked OpenXR path may
// declare a sample live.
enum class InputSource : std::uint32_t {
  synthetic = 0,
  live = 1,
};

constexpr bool valid_input_source(InputSource source) {
  return source == InputSource::synthetic || source == InputSource::live;
}

// A simulated OpenXR runtime has no person behind its head and controllers.
inline bool simulated_runtime_name(std::string_view name) {
  std::string lower;
  for (const char c : name) {
    lower.push_back(
        static_cast<char>(std::tolower(static_cast<unsigned char>(c))));
  }
  return lower.find("simulat") != std::string::npos;
}

}  // namespace darktidevr::core
