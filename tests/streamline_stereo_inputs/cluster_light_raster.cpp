#include "producer/cluster_light_raster.h"
#include <stdexcept>
#include <vector>
using namespace darktidevr::producer;
struct Parameter {
  UINT type{};
  UINT visibility{};
  UINT shader_register{};
  UINT register_space{};
};
void check(bool value) { if(!value) throw std::runtime_error("cluster light raster mismatch"); }
int main() {
  constexpr auto vs = kClusterLightRasterVertexShader;
  constexpr auto old_ps = kClusterLightRasterPixelShader;
  constexpr auto new_ps = kClusterLightRasterPixelShader114;
  check(is_cluster_light_raster(vs, old_ps));
  check(is_cluster_light_raster(vs, new_ps));
  check(!is_cluster_light_raster(vs, new_ps + 1));
  check(!is_cluster_light_raster(vs + 1, new_ps));

  constexpr UINT cbv = D3D12_ROOT_PARAMETER_TYPE_CBV;
  constexpr UINT vertex = D3D12_SHADER_VISIBILITY_VERTEX;
  constexpr UINT pixel = D3D12_SHADER_VISIBILITY_PIXEL;
  constexpr UINT all = D3D12_SHADER_VISIBILITY_ALL;
  const auto roots = [](std::uint64_t ps, const std::vector<Parameter>& p) {
    return cluster_fov_roots(ps, p, static_cast<UINT>(p.size()));
  };
  // Vertex c0, pixel cluster_cb, pixel c0.
  const std::vector<Parameter> separate{
      {cbv, vertex, 0, 0}, {cbv, pixel, 0, 0}, {cbv, pixel, 1, 0}};
  check(roots(new_ps, separate) == ClusterFovRoots{0, 2});
  // Placed by register, not by position.
  check(roots(new_ps, {{cbv, pixel, 1, 0}, {cbv, pixel, 0, 0},
                       {cbv, vertex, 0, 0}}) == ClusterFovRoots{2, 0});
  check(roots(new_ps, {{cbv, all, 0, 0}, {cbv, all, 1, 0}}) ==
        ClusterFovRoots{0, 1});
  // Nothing is patched unless both stages are placed.
  check(roots(new_ps, {}) == kNoClusterFovRoots);
  check(roots(new_ps, {{cbv, vertex, 0, 0}, {cbv, pixel, 0, 0}}) ==
        kNoClusterFovRoots);
  check(roots(new_ps, {{cbv, vertex, 0, 0}, {cbv, pixel, 1, 7}}) ==
        kNoClusterFovRoots);
  check(roots(new_ps, {{cbv, vertex, 0, 0}, {cbv, vertex, 1, 0}}) ==
        kNoClusterFovRoots);
  check(roots(new_ps, {{cbv, vertex, 0, 0},
                       {D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE, pixel, 1,
                        0}}) == kNoClusterFovRoots);
  // The earlier shader keeps its measured roots without a known signature.
  check(roots(old_ps, {}) == ClusterFovRoots{0, 2});
  check(roots(new_ps + 1, separate) == kNoClusterFovRoots);

  // One corrected pass per eye: widening is allowed after one full window.
  ClusterFixCoverage full;
  for (std::uint64_t eye = 0; eye < 64; ++eye) check(!full.sample(eye, eye, 0));
  check(full.sample(64, 61, 0));  // Three eyes still in flight.
  check(full.sample(127, 125, 0));
  check(!full.sample(127, 125, 1));  // Any reject ends it at once.
  // 1.14 live: three passes, then none for hundreds of eyes.
  ClusterFixCoverage bypassed;
  for (std::uint64_t eye = 0; eye < 800; ++eye) {
    check(!bypassed.sample(eye, eye < 3 ? eye : 3, 0));
  }
  ClusterFixCoverage one_eye;
  check(!one_eye.sample(0, 0, 0));
  check(!one_eye.sample(64, 32, 0));
  ClusterFixCoverage too_many;
  check(!too_many.sample(0, 0, 0));
  check(!too_many.sample(64, 128, 0));
  // Correction lost after it had worked.
  ClusterFixCoverage lost;
  check(!lost.sample(0, 0, 0));
  check(lost.sample(64, 64, 0));
  check(!lost.sample(128, 64, 0));
}
