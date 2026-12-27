#pragma once
#include <d3d12.h>
#include <array>
#include <cstdint>
namespace darktidevr::producer {
// The engine's clustered-light raster pass. Both stages read one 84-byte c0:
// proj 0, render_target_offset 64, aspect 68, fov 72, vb_offset 76,
// ib_offset 80. The pixel shader rebuilds its view ray from tan(fov / 2) and
// aspect, which is why the visibility fix must restore fov there.
inline constexpr std::uint64_t kClusterLightRasterVertexShader =
    0x5c6cd369626f261aULL;
inline constexpr std::uint64_t kClusterLightRasterPixelShader =
    0xbe559cb63c32aa02ULL;
// Game 1.14 recompiled the pixel shader only. Reflection of the shipped
// library: cluster_cb is b0, c0 is b1, and c0 has the layout above.
inline constexpr std::uint64_t kClusterLightRasterPixelShader114 =
    0x85789bcdb5887d7dULL;

inline constexpr bool is_cluster_light_raster(std::uint64_t vertex_shader,
                                              std::uint64_t pixel_shader) {
  return vertex_shader == kClusterLightRasterVertexShader &&
         (pixel_shader == kClusterLightRasterPixelShader ||
          pixel_shader == kClusterLightRasterPixelShader114);
}

using ClusterFovRoots = std::array<UINT, 2>;
inline constexpr ClusterFovRoots kNoClusterFovRoots{UINT_MAX, UINT_MAX};

// The root parameters that hold c0 for the vertex and the pixel stage. For
// the older pixel shader they were measured as roots 0 and 2. For 1.14 they
// come from the live root signature by shader register; if either stage cannot
// be placed exactly there are no roots, and nothing is patched.
template <typename Parameters>
ClusterFovRoots cluster_fov_roots(std::uint64_t pixel_shader,
                                  const Parameters& parameters,
                                  UINT parameter_count) {
  if (pixel_shader == kClusterLightRasterPixelShader) return {0, 2};
  if (pixel_shader != kClusterLightRasterPixelShader114) {
    return kNoClusterFovRoots;
  }
  const auto find = [&](UINT shader_register, UINT stage) {
    for (UINT i = 0; i < parameter_count && i < parameters.size(); ++i) {
      const auto& parameter = parameters[i];
      if (parameter.type == D3D12_ROOT_PARAMETER_TYPE_CBV &&
          parameter.shader_register == shader_register &&
          parameter.register_space == 0 &&
          (parameter.visibility == D3D12_SHADER_VISIBILITY_ALL ||
           parameter.visibility == stage)) {
        return i;
      }
    }
    return UINT_MAX;
  };
  const ClusterFovRoots roots{find(0, D3D12_SHADER_VISIBILITY_VERTEX),
                              find(1, D3D12_SHADER_VISIBILITY_PIXEL)};
  return roots[0] == UINT_MAX || roots[1] == UINT_MAX ? kNoClusterFovRoots
                                                      : roots;
}

// Whether the correction reaches the frames being rendered. Lua may widen the
// light frustum only while this holds: a widened eye whose raster constants
// were not corrected shows hard-edged light tiles. Hooks being installed does
// not answer it: a recompiled shader matches no draw, and with Agility SDK
// 1.619 a command list calls the graphics driver directly after its first
// Reset, past every hook taken from a fresh list. So count: one corrected
// raster pass for each eye Lua asked for, over a window that forgives the few
// still in flight. More passes than eyes is not understood, so not covered.
class ClusterFixCoverage {
 public:
  static constexpr std::uint64_t kWindowEyes = 64;
  static constexpr std::uint64_t kInFlight = 4;

  bool sample(std::uint64_t eyes, std::uint64_t passes,
              std::uint64_t rejects) {
    const bool restarted = !started_ || eyes < eyes_ || passes < passes_ ||
                           rejects != rejects_;
    if (!restarted && eyes - eyes_ < kWindowEyes) return covered_;
    const auto rendered = eyes - eyes_;
    const auto corrected = passes - passes_;
    covered_ = !restarted && corrected + kInFlight >= rendered &&
               corrected <= rendered + kInFlight;
    started_ = true;
    eyes_ = eyes;
    passes_ = passes;
    rejects_ = rejects;
    return covered_;
  }

 private:
  bool started_{};
  bool covered_{};
  std::uint64_t eyes_{};
  std::uint64_t passes_{};
  std::uint64_t rejects_{};
};
}  // namespace darktidevr::producer
