#include <dxgi1_4.h>

// Built under the FidelityFX frame generation DLL's file name, so a resize
// issued here looks to the producer like one from the engine's own wrapper.
// It is never packaged.
extern "C" __declspec(dllexport) HRESULT
fixture_resize_buffers(IDXGISwapChain* swapchain, UINT width, UINT height) {
  const auto result = swapchain->ResizeBuffers(0, width, height,
                                               DXGI_FORMAT_UNKNOWN, 0);
  return result;
}
