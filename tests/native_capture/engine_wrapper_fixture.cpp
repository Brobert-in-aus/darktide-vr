#include <d3d12.h>
#include <dxgi1_4.h>

// Built under the FidelityFX frame generation DLL's file name, so calls issued
// here look to the producer like those of the engine's own wrapper. It is never
// packaged. Results are kept in locals to rule out tail calls.
extern "C" __declspec(dllexport) HRESULT
fixture_resize_buffers(IDXGISwapChain* swapchain, UINT width, UINT height) {
  const auto result = swapchain->ResizeBuffers(0, width, height,
                                               DXGI_FORMAT_UNKNOWN, 0);
  return result;
}

extern "C" __declspec(dllexport) HRESULT
fixture_describe(IDXGISwapChain1* swapchain) {
  DXGI_SWAP_CHAIN_DESC description{};
  DXGI_SWAP_CHAIN_DESC1 description1{};
  const auto result = swapchain->GetDesc(&description);
  const auto result1 = swapchain->GetDesc1(&description1);
  return FAILED(result) ? result : result1;
}

extern "C" __declspec(dllexport) UINT
fixture_buffer_width(IDXGISwapChain* swapchain) {
  ID3D12Resource* buffer{};
  if (FAILED(swapchain->GetBuffer(0, IID_PPV_ARGS(&buffer)))) return 0;
  const auto width = static_cast<UINT>(buffer->GetDesc().Width);
  buffer->Release();
  return width;
}
