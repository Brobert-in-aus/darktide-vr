#include "producer/buffer_registry.h"
#include "producer/pipeline_identity.h"
#include "producer/object_lifetime.h"
#include "producer/shader_pair_snapshot.h"
#include "../isolated_transports.h"
#include <Windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <wrl/client.h>

#include "core/shared_controller_state.h"
#include "core/shared_head_pose.h"
#include "core/shared_menu_pointer_state.h"
#include "core/shared_gameplay_aim_state.h"

#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string_view>
#include <stdexcept>

using Microsoft::WRL::ComPtr;

namespace {
// Loads and installs a private copy, so its flag files are the test's own.
int install_copy(const std::filesystem::path& library, const wchar_t* name,
                 const wchar_t* flag_name, const char* flag, HMODULE* loaded) {
  const auto root = std::filesystem::temp_directory_path() /
      (L"darktidevr-native-capture-" + std::to_wstring(GetCurrentProcessId())) /
      name;
  std::filesystem::create_directories(root / L"bin");
  const auto copy = root / L"bin" / library.filename();
  std::filesystem::copy_file(library, copy,
      std::filesystem::copy_options::overwrite_existing);
  if (flag) std::ofstream(root / flag_name) << flag;
  const auto module = LoadLibraryW(copy.c_str());
  const auto install = module ? reinterpret_cast<int (*)()>(
                                    GetProcAddress(module, "dtvr_install"))
                              : nullptr;
  if (!install) throw std::runtime_error("Could not load the isolated DLL");
  if (loaded) *loaded = module;
  return install();
}

// The engine must never see a packed width. It is hidden only in a GetBuffer
// call from its FidelityFX wrapper, and only generated stereo needs it. The
// forced mode has the flag file that stands in for generated stereo.
void check_present_packing(const std::filesystem::path& library,
                           const wchar_t* wrapper_path, bool forced) {
  HMODULE module{};
  if (install_copy(library, forced ? L"forced" : L"default",
                   L"darktidevr_streamline_stereo_swapchain_probe.flag",
                   forced ? "enabled" : nullptr, &module) != 0) {
    throw std::runtime_error("The packing test could not install the hooks");
  }
  const auto set_render_extent =
      reinterpret_cast<int (*)(unsigned long long, unsigned int)>(
          GetProcAddress(module, "dtvr_set_swapchain_render_extent"));
  const auto wrapper = LoadLibraryW(wrapper_path);
  if (!set_render_extent || !wrapper) {
    throw std::runtime_error("Could not load the packing test modules");
  }
  const auto wrapped_resize =
      reinterpret_cast<HRESULT (*)(IDXGISwapChain*, UINT, UINT)>(
          GetProcAddress(wrapper, "fixture_resize_buffers"));
  const auto wrapped_describe = reinterpret_cast<HRESULT (*)(IDXGISwapChain1*)>(
      GetProcAddress(wrapper, "fixture_describe"));
  const auto wrapped_buffer_width = reinterpret_cast<UINT (*)(IDXGISwapChain*)>(
      GetProcAddress(wrapper, "fixture_buffer_width"));
  const auto window =
      CreateWindowExW(0, L"STATIC", L"", WS_POPUP, 0, 0, 640, 640, nullptr,
                      nullptr, GetModuleHandleW(nullptr), nullptr);
  D3D12_COMMAND_QUEUE_DESC queue_description{};
  ComPtr<ID3D12Device> device;
  ComPtr<ID3D12CommandQueue> queue;
  ComPtr<IDXGIFactory4> factory;
  ComPtr<IDXGISwapChain1> swapchain;
  DXGI_SWAP_CHAIN_DESC1 description{};
  description.Width = description.Height = 640;
  description.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
  description.SampleDesc.Count = 1;
  description.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  description.BufferCount = 2;
  description.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
  if (!wrapped_resize || !wrapped_describe || !wrapped_buffer_width || !window ||
      FAILED(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_11_0,
                               IID_PPV_ARGS(&device))) ||
      FAILED(device->CreateCommandQueue(&queue_description,
                                        IID_PPV_ARGS(&queue))) ||
      FAILED(CreateDXGIFactory2(0, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateSwapChainForHwnd(queue.Get(), window, &description,
                                             nullptr, nullptr, &swapchain))) {
    throw std::runtime_error("Could not create the packing test swapchain");
  }
  const auto expect_width = [&](HRESULT result, UINT expected, const char* what) {
    DXGI_SWAP_CHAIN_DESC1 current{};
    if (FAILED(result) || FAILED(swapchain->GetDesc1(&current)) ||
        current.Width != expected) {
      std::cerr << "resize result=0x" << std::hex << result << std::dec
                << " width=" << current.Width << '\n';
      throw std::runtime_error(what);
    }
  };
  if (set_render_extent(1000, 800) != 0) {
    throw std::runtime_error("Could not set the render extent");
  }
  expect_width(swapchain->ResizeBuffers(0, 1000, 800, DXGI_FORMAT_UNKNOWN, 0),
               1000, "A present the engine reads back must stay one eye wide");
  // In the live game the wrapper's DLL was found without a single GetBuffer.
  if (FAILED(wrapped_describe(swapchain.Get()))) {
    throw std::runtime_error("The wrapper fixture could not describe");
  }
  expect_width(wrapped_resize(swapchain.Get(), 1000, 800), 1000,
               "A wrapper that never fetches a buffer hides nothing");
  if (wrapped_buffer_width(swapchain.Get()) != 1000) {
    throw std::runtime_error("The wrapper fixture could not fetch a buffer");
  }
  if (forced) {
    expect_width(wrapped_resize(swapchain.Get(), 1000, 800), 2000,
                 "A wrapper that fetches buffers must still pack both eyes");
    if (wrapped_buffer_width(swapchain.Get()) != 1000) {
      throw std::runtime_error("The engine must receive an eye-sized buffer");
    }
  } else {
    expect_width(wrapped_resize(swapchain.Get(), 1000, 800), 1000,
                 "Without generated stereo the present must stay one eye wide");
  }
  if (set_render_extent(0, 0) != 0) {
    throw std::runtime_error("Could not restore the render extent");
  }
  swapchain.Reset();
  DestroyWindow(window);
}

// The launcher writes this file for every run without generated stereo. It asks
// for nothing, so a driver the generated path does not know must not stop the
// remaining hooks. The first case shows the strict contract still holds.
void check_idle_ngx_flag(const std::filesystem::path& library) {
  const auto installs = [&](const wchar_t* name, const char* flag) {
    return install_copy(library, name, L"darktidevr_ngx_output_probe.flag", flag,
                        nullptr);
  };
  if (installs(L"strict", "[probe]\ngenerated_stereo=1\n") == 0) {
    throw std::runtime_error("A requested probe must require its NGX runtime");
  }
  if (installs(L"idle", "[probe]\nwait_for_stereo=0\ncopy_output=0\n"
                        "generated_stereo=0\nobserve_sr_inputs=0\n") != 0) {
    throw std::runtime_error("An idle NGX flag must not stop the install");
  }
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  try {
    darktidevr::tests::isolate_transports();
    if (argc < 2 || argc > 4) {
      throw std::invalid_argument("Expected native capture DLL path");
    }
    if (argc == 3 && std::wstring_view(argv[2]) == L"--idle-ngx-flag") {
      check_idle_ngx_flag(argv[1]);
      std::cout << "native_capture.idle_ngx_flag=pass\n";
      return 0;
    }
    if (argc == 4) {
      check_present_packing(argv[1], argv[3],
                            std::wstring_view(argv[2]) == L"--packing-forced");
      std::cout << "native_capture.present_packing=pass\n";
      return 0;
    }
    const auto module = LoadLibraryW(argv[1]);
    if (!module) {
      throw std::runtime_error("LoadLibraryW failed");
    }
    using darktidevr::producer::ShaderPairSample;
    using darktidevr::producer::ShaderSample;
    const auto copy_shaders = reinterpret_cast<unsigned int (*)(ShaderSample*, unsigned int)>(
        GetProcAddress(module, "dtvr_copy_billboard_candidate_shaders"));
    std::array<ShaderSample, 3> shader_samples{};
    shader_samples[2].count = 777;
    if (!copy_shaders || copy_shaders(nullptr, 1) != 0 ||
        copy_shaders(shader_samples.data(), 0) != 0 ||
        copy_shaders(shader_samples.data(), 257) != 0 ||
        copy_shaders(shader_samples.data(), 3) != 0 || shader_samples[2].count != 777) {
      throw std::runtime_error("Shader snapshot must reject invalid capacity and preserve empty output");
    }
    using darktidevr::producer::ShaderPairCounts;
    using darktidevr::producer::copy_shader_pair_snapshot;
    const auto copy_pairs = reinterpret_cast<unsigned int (*)(ShaderPairSample*, unsigned int)>(
        GetProcAddress(module, "dtvr_copy_billboard_candidate_pairs"));
    std::array<ShaderPairSample, 3> samples{};
    samples[2].count = 777;
    if (!copy_pairs || copy_pairs(nullptr, 1) != 0 ||
        copy_pairs(samples.data(), 0) != 0 || copy_pairs(samples.data(), 257) != 0 ||
        copy_pairs(samples.data(), 3) != 0 || samples[2].count != 777) {
      throw std::runtime_error("Shader-pair snapshot must reject invalid capacity and preserve empty output");
    }
    ShaderPairCounts pair_counts{
        {{0x123456789abcdef0ULL, 0xfedcba9876543210ULL}, 10},
        {{0x23456789abcdef01ULL, 0xedcba9876543210fULL}, 10},
        {{0x3456789abcdef012ULL, 0xdcba9876543210feULL}, 20}};
    if (copy_shader_pair_snapshot(pair_counts, std::span(samples).first(2)) != 2 ||
        samples[0].vertex_high != 0x3456789aU || samples[0].vertex_low != 0xbcdef012U ||
        samples[0].pixel_high != 0xdcba9876U || samples[0].pixel_low != 0x543210feU ||
        samples[0].count != 20 || samples[1].vertex_high != 0x12345678U ||
        samples[1].pixel_low != 0x76543210U || samples[1].count != 10 ||
        samples[2].count != 777) {
      throw std::runtime_error("Shader-pair snapshot lost tuple identity, ranking, ties or capacity");
    }
    pair_counts.begin()->second = 30;
    if (copy_shader_pair_snapshot(pair_counts, samples) != 3 ||
        samples[0].vertex_high != 0x12345678U || samples[0].count != 30 ||
        samples[1].vertex_high != 0x3456789aU || samples[1].count != 20 ||
        samples[2].vertex_high != 0x23456789U || samples[2].count != 10) {
      throw std::runtime_error("Shader-pair snapshot did not follow changed ranking coherently");
    }
    const auto install = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_install"));
    const auto begin_billboard_readback = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_begin_billboard_draw_readback"));
    if (!begin_billboard_readback || begin_billboard_readback() != 2) {
      throw std::runtime_error("Billboard readback must reject missing census/hooks before allocation");
    }
    const auto set_diagnostic_hooks = reinterpret_cast<int (*)(int)>(
        GetProcAddress(module, "dtvr_set_diagnostic_render_hooks"));
    const auto take_gpu_stage_profile = reinterpret_cast<int (*)(
        int, unsigned long long*)>(
        GetProcAddress(module, "dtvr_take_gpu_stage_profile"));
    const auto capture = reinterpret_cast<int (*)(int)>(
        GetProcAddress(module, "dtvr_capture_eye"));
    const auto arm_pose = reinterpret_cast<int (*)(int, unsigned long long)>(
        GetProcAddress(module, "dtvr_arm_eye_capture_pose"));
    const auto set_render_extent =
        reinterpret_cast<int (*)(unsigned long long, unsigned int)>(
            GetProcAddress(module, "dtvr_set_swapchain_render_extent"));
    const auto lock_client_extent = reinterpret_cast<int (*)(int)>(
        GetProcAddress(module, "dtvr_lock_swapchain_client_extent"));
    const auto set_render_projection = reinterpret_cast<int (*)(float, float)>(
        GetProcAddress(module, "dtvr_set_render_projection"));
    const auto tag_queue_depth = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_boundary_tag_queue_depth"));
    const auto tag_reset_count = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_boundary_tag_reset_count"));
    const auto reset_tags = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_reset_eye_capture_tags"));
    const auto wait_eye_capture =
        reinterpret_cast<int (*)(int, unsigned long long, unsigned int)>(
            GetProcAddress(module, "dtvr_wait_eye_capture_count"));
    const auto ready = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_ready_value"));
    const auto execute_count = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_execute_call_count"));
    const auto present_count = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_present_count"));
    const auto capture_stage = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_capture_stage"));
    const auto enable_present_capture = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_enable_present_capture"));
    const auto disable_present_capture = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_disable_present_capture"));
    const auto enable_marker_log =
        reinterpret_cast<int (*)()>(GetProcAddress(module,
                                                   "dtvr_enable_marker_log"));
    const auto read_head_pose = reinterpret_cast<int (*)(
        float*, unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_head_pose"));
    const auto read_head_pose_v2 = reinterpret_cast<int (*)(
        float*, unsigned long long*, unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_head_pose_v2"));
    const auto read_controller_state = reinterpret_cast<int (*)(
        float*, unsigned int*, unsigned int*, unsigned long long*,
        unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_controller_state"));
    const auto read_controller_state_v2 = reinterpret_cast<int (*)(
        float*, unsigned int*, unsigned int*, unsigned long long*,
        unsigned long long*, unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_controller_state_v2"));
    const auto read_menu_pointer_state = reinterpret_cast<int (*)(
        unsigned int*, unsigned long long*, unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_menu_pointer_state"));
    const auto read_menu_pointer_state_v2 = reinterpret_cast<int (*)(
        unsigned int*, unsigned long long*, unsigned long long*,
        unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_menu_pointer_state_v2"));
    const auto read_gameplay_input = reinterpret_cast<int (*)(
        int, unsigned long long*, unsigned long long*, unsigned long long*,
        unsigned long long*, float*)>(
        GetProcAddress(module, "dtvr_read_gameplay_input"));
    const auto read_spectator_input = reinterpret_cast<int (*)(
        int, unsigned long long*, unsigned long long*, unsigned long long*,
        unsigned long long*, float*, unsigned long long*, float*)>(
        GetProcAddress(module, "dtvr_read_spectator_input"));
    if (!read_spectator_input) throw std::runtime_error("Missing spectator input export");
    const auto publish_aim_target = reinterpret_cast<int (*)(int, float, float, float,
        float, unsigned long long, unsigned long long, unsigned int)>(
        GetProcAddress(module, "dtvr_set_gameplay_aim_target"));
    const auto publish_aim_state = reinterpret_cast<int (*)(int, int, float)>(
        GetProcAddress(module, "dtvr_set_gameplay_aim_state"));
    if (!publish_aim_target || !publish_aim_state) {
      throw std::runtime_error("Missing gameplay target exports");
    }
    darktidevr::core::SharedGameplayAimStateReader target_reader;
    darktidevr::core::SharedGameplayAimState target_sample{};
    if (publish_aim_target(1, 12.5F, .4F, -.2F, -12.5F, 42, 3, 8) != 0 ||
        !target_reader.read(target_sample) || !target_sample.target_point_valid ||
        target_sample.target_point.x != .4F || target_sample.target_point.y != -.2F ||
        target_sample.target_point.z != -12.5F || target_sample.head_pose_sequence != 42 ||
        target_sample.head_transport_generation != 3 || target_sample.recenter_generation != 8) {
      throw std::runtime_error("Gameplay target export lost point/reference fields");
    }
    if (publish_aim_target(2, 12, 0, 0, -12, 42, 3, 8) != 2 ||
        publish_aim_target(1, 300, 0, 0, -12, 42, 3, 8) != 3 ||
        publish_aim_target(1, 12, 0, 0, -12, 0, 3, 8) != 3 ||
        publish_aim_state(0, 0, 0) != 0 || !target_reader.read(target_sample) ||
        target_sample.active || target_sample.target_point_valid) {
      throw std::runtime_error("Gameplay target validation/clear failed");
    }
    const auto read_menu_pointer_state_v3 = reinterpret_cast<int (*)(
        unsigned int*, unsigned int, unsigned long long*, unsigned long long*,
        unsigned long long*)>(
        GetProcAddress(module, "dtvr_read_menu_pointer_state_v3"));
    const auto qpc_ticks = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_qpc_ticks"));
    const auto qpc_frequency = reinterpret_cast<unsigned long long (*)()>(
        GetProcAddress(module, "dtvr_qpc_frequency"));
    const auto arm_options_menu_capture = reinterpret_cast<int (*)()>(
        GetProcAddress(module, "dtvr_arm_options_menu_capture"));
    const auto set_billboard_view_basis = reinterpret_cast<int (*)(
        float, float, float, float, float, float, int)>(
        GetProcAddress(module, "dtvr_set_billboard_view_basis"));
    const auto set_billboard_staging_view_basis = reinterpret_cast<int (*)(
        float, float, float, float, float, float, int)>(
        GetProcAddress(module, "dtvr_set_billboard_staging_view_basis"));
    const auto set_billboard_direct_view_direction =
        reinterpret_cast<int (*)(float, float, int)>(GetProcAddress(
            module, "dtvr_set_billboard_direct_view_direction"));
    const auto billboard_resource_map_count =
        reinterpret_cast<unsigned long long (*)()>(GetProcAddress(
            module, "dtvr_billboard_resource_map_count"));
    const auto billboard_resource_map_match_count =
        reinterpret_cast<unsigned long long (*)()>(GetProcAddress(
            module, "dtvr_billboard_resource_map_match_count"));
    const auto billboard_resource_unmap_count =
        reinterpret_cast<unsigned long long (*)()>(GetProcAddress(
            module, "dtvr_billboard_resource_unmap_count"));
    const auto solve_two_bone_ik = reinterpret_cast<int (*)(
        const float*, unsigned int, float*, unsigned int, unsigned int*)>(
        GetProcAddress(module, "dtvr_solve_two_bone_ik"));
    if (!install || !set_diagnostic_hooks || !take_gpu_stage_profile ||
        !capture || !arm_pose ||
        !set_render_extent ||
        !lock_client_extent || !set_render_projection ||
        !tag_queue_depth || !reset_tags || !wait_eye_capture ||
        !tag_reset_count || !ready || !execute_count || !present_count ||
        !capture_stage || !enable_present_capture || !disable_present_capture ||
        !enable_marker_log || !read_head_pose || !read_head_pose_v2 ||
        !read_controller_state ||
        !read_controller_state_v2 ||
        !read_menu_pointer_state || !read_menu_pointer_state_v2 || !read_menu_pointer_state_v3 ||
        !read_gameplay_input ||
        !qpc_ticks || !qpc_frequency || !arm_options_menu_capture ||
        !set_billboard_view_basis || !set_billboard_staging_view_basis ||
        !set_billboard_direct_view_direction ||
        !billboard_resource_map_count ||
        !billboard_resource_map_match_count ||
        !billboard_resource_unmap_count || !solve_two_bone_ik) {
      throw std::runtime_error("Native capture export contract is incomplete");
    }
    // The mod calls this when the game starts to quit (shutdown fault fix).
    // Not called here: it disables every hook this process installed.
    if (!GetProcAddress(module, "dtvr_prepare_process_exit")) {
      throw std::runtime_error("Missing process-exit preparation export");
    }
    if (arm_options_menu_capture() != 1) {
      throw std::runtime_error("Options menu capture arm export failed");
    }
    const auto steady_ns = static_cast<double>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now().time_since_epoch())
            .count());
    const auto frequency = qpc_frequency();
    const auto qpc_ns = static_cast<double>(qpc_ticks()) * 1'000'000'000.0 /
                        static_cast<double>(frequency);
    if (frequency == 0 || std::abs(steady_ns - qpc_ns) > 50'000'000.0) {
      throw std::runtime_error(
          "Controller timestamp and native QPC clocks do not share an epoch");
    }
    if (set_billboard_view_basis(1.0F, 0.0F, 0.0F, 0.0F, 0.0F,
                                 1.0F, -1) != 1 ||
        set_billboard_view_basis(1.0F, 0.0F, 0.0F, 0.0F, 0.0F,
                                 1.0F, 1) != 2) {
      throw std::runtime_error(
          "Retired billboard descriptor writes must remain fail-closed");
    }
    if (set_billboard_staging_view_basis(1.0F, 0.0F, 0.0F, 0.0F,
                                         0.0F, 1.0F, 1) != 4 ||
        set_billboard_direct_view_direction(1.0F, 0.0F, 1) != 3) {
      throw std::runtime_error(
          "Billboard writes must fail closed before diagnostic selection");
    }
    if (read_head_pose(nullptr, nullptr) != 1) {
      throw std::runtime_error("Head-pose export must reject null output");
    }
    if (read_head_pose_v2(nullptr, nullptr, nullptr) != 1) {
      throw std::runtime_error(
          "Versioned head-pose export must reject null output");
    }
    if (read_controller_state(nullptr, nullptr, nullptr, nullptr, nullptr) !=
        1) {
      throw std::runtime_error(
          "Controller-state export must reject null output");
    }
    if (read_controller_state_v2(nullptr, nullptr, nullptr, nullptr, nullptr,
                                 nullptr) != 1) {
      throw std::runtime_error(
          "Versioned controller-state export must reject null output");
    }
    darktidevr::core::SharedControllerState controller_sample{};
    controller_sample.source = darktidevr::core::InputSource::live;
    controller_sample.sequence = 42;
    controller_sample.timestamp_ns = 123456789;
    for (auto& hand : controller_sample.hands) {
      hand.aim_pose.orientation.w = 1.0F;
      hand.grip_pose.orientation.w = 1.0F;
      hand.body_aim_pose.orientation.w = 1.0F;
      hand.body_grip_pose.orientation.w = 1.0F;
      hand.body_aim_tracking_flags =
          darktidevr::core::controller_orientation_valid |
          darktidevr::core::controller_position_valid;
      hand.body_grip_tracking_flags = hand.body_aim_tracking_flags;
    }
    controller_sample.hands[0].body_aim_pose.position =
        {0.1F, 0.2F, 0.3F};
    controller_sample.hands[0].thumbstick_x = 0.625F;
    controller_sample.hands[0].thumbstick_y = -0.75F;
    controller_sample.hands[0].buttons =
        darktidevr::core::controller_stick_click;
    controller_sample.hands[1].body_grip_pose.position =
        {-0.4F, 0.5F, 0.6F};
    controller_sample.hands[1].thumbstick_x = -0.875F;
    controller_sample.hands[1].thumbstick_y = 1.0F;
    controller_sample.hands[1].trigger = 0.9F;
    darktidevr::core::SharedControllerStateWriter controller_writer;
    if (!controller_writer.publish(controller_sample)) {
      throw std::runtime_error(
          "Controller-state export fixture could not be published");
    }
    float controller_values[36]{};
    unsigned int controller_tracking_flags[4]{};
    unsigned int controller_buttons[2]{};
    unsigned long long controller_sequence{};
    unsigned long long controller_timestamp_ns{};
    unsigned long long controller_transport_generation{};
    if (read_controller_state_v2(
            controller_values, controller_tracking_flags,
            controller_buttons, &controller_sequence,
            &controller_timestamp_ns, &controller_transport_generation) != 0 ||
        controller_sequence != controller_sample.sequence ||
        controller_timestamp_ns != controller_sample.timestamp_ns ||
        controller_transport_generation == 0 ||
        std::abs(controller_values[16] - 0.625F) > 0.0001F ||
        std::abs(controller_values[17] + 0.75F) > 0.0001F ||
        std::abs(controller_values[34] + 0.875F) > 0.0001F ||
        std::abs(controller_values[35] - 1.0F) > 0.0001F ||
        controller_buttons[0] != controller_sample.hands[0].buttons ||
        controller_tracking_flags[0] !=
            controller_sample.hands[0].body_aim_tracking_flags) {
      throw std::runtime_error(
          "Controller-state export changed the Lua-facing transport layout");
    }
    if (read_menu_pointer_state(nullptr, nullptr, nullptr) != 1) {
      throw std::runtime_error(
          "Menu-pointer-state export must reject null output");
    }
    darktidevr::core::SharedMenuPointerState menu_sample{};
    menu_sample.source = darktidevr::core::InputSource::live;
    menu_sample.sequence = 8;
    menu_sample.timestamp_ns = 456789;
    menu_sample.active = true;
    menu_sample.source_width = menu_sample.source_height = 100;
    menu_sample.secondary_down = true;
    menu_sample.secondary_press_sequence = 23;
    darktidevr::core::SharedMenuPointerStateWriter menu_writer;
    unsigned int menu_values[14]{};
    menu_values[11] = menu_values[12] = menu_values[13] = 0xabcdefU;
    unsigned long long menu_sequence{}, menu_timestamp{}, menu_generation{};
    if (!menu_writer.publish(menu_sample) ||
        read_menu_pointer_state(menu_values, &menu_sequence, &menu_timestamp) != 0 ||
        read_menu_pointer_state_v2(menu_values, &menu_sequence, &menu_timestamp, &menu_generation) != 0 ||
        menu_values[11] != 0xabcdefU || menu_values[12] != 0xabcdefU || menu_values[13] != 0xabcdefU) {
      throw std::runtime_error("Legacy menu exports wrote beyond their eleven-value ABI");
    }
    if (read_menu_pointer_state_v3(menu_values, 12, &menu_sequence, &menu_timestamp, &menu_generation) != 1 ||
        read_menu_pointer_state_v3(menu_values, 13, &menu_sequence, &menu_timestamp, nullptr) != 1 ||
        read_menu_pointer_state_v3(nullptr, 13, &menu_sequence, &menu_timestamp, &menu_generation) != 1 ||
        menu_values[11] != 0xabcdefU) {
      throw std::runtime_error("Secondary menu export accepted invalid output capacity/pointers");
    }
    if (read_menu_pointer_state_v3(menu_values, 13, &menu_sequence, &menu_timestamp, &menu_generation) != 0 ||
        menu_values[11] != 1 || menu_values[12] != 23 || menu_values[13] != 0xabcdefU ||
        menu_sequence != 8 || menu_timestamp != 456789 || menu_generation == 0) {
      throw std::runtime_error("Secondary menu export changed the Lua-facing transport layout");
    }
    if (read_menu_pointer_state_v2(nullptr, nullptr, nullptr, nullptr) != 1) {
      throw std::runtime_error(
          "Versioned menu-pointer export must reject null output");
    }
    unsigned long long gameplay_pressed{};
    unsigned long long gameplay_held{};
    unsigned long long gameplay_released{};
    unsigned long long gameplay_sequence{};
    float gameplay_movement[2]{};
    if (read_gameplay_input(
            1, &gameplay_pressed, &gameplay_held, &gameplay_released,
            &gameplay_sequence, gameplay_movement) != 2 ||
        gameplay_pressed != 0 || gameplay_held != 0 ||
        gameplay_released != 0 || gameplay_sequence != 0 ||
        gameplay_movement[0] != 0.0F || gameplay_movement[1] != 0.0F) {
      throw std::runtime_error(
          "Stale controller transport must not drive gameplay input: pressed=" +
          std::to_string(gameplay_pressed) +
          " held=" + std::to_string(gameplay_held) +
          " released=" + std::to_string(gameplay_released) +
          " sequence=" + std::to_string(gameplay_sequence) +
          " movement=" + std::to_string(gameplay_movement[0]) + "," +
          std::to_string(gameplay_movement[1]));
    }
    controller_sample.sequence = 43;
    controller_sample.timestamp_ns = static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(
            std::chrono::steady_clock::now().time_since_epoch())
            .count());
    controller_sample.hands[1].trigger = 1.0F;
    if (!controller_writer.publish(controller_sample) ||
        read_gameplay_input(
            1, &gameplay_pressed, &gameplay_held, &gameplay_released,
            &gameplay_sequence, gameplay_movement) != 0 ||
        gameplay_pressed != 0 || gameplay_held != 0 || gameplay_sequence != 43) {
      throw std::runtime_error(
          "Fresh reconnect inherited held gameplay input without release");
    }
    controller_sample.sequence = 44;
    controller_sample.hands[1].trigger = 0.0F;
    if (!controller_writer.publish(controller_sample) ||
        read_gameplay_input(1, &gameplay_pressed, &gameplay_held, &gameplay_released,
                            &gameplay_sequence, gameplay_movement) != 0 || gameplay_held != 0) {
      throw std::runtime_error("Released reconnect failed to rearm gameplay input");
    }
    controller_sample.sequence = 45;
    controller_sample.hands[1].trigger = 1.0F;
    if (!controller_writer.publish(controller_sample) ||
        read_gameplay_input(1, &gameplay_pressed, &gameplay_held, &gameplay_released,
                            &gameplay_sequence, gameplay_movement) != 0 ||
        (gameplay_pressed & 1ULL) == 0 || (gameplay_held & 1ULL) == 0) {
      throw std::runtime_error("Fresh press after reconnect release did not drive gameplay input");
    }
    controller_sample.sequence = 46;
    controller_sample.timestamp_ns -= 200'000'000ULL;
    if (!controller_writer.publish(controller_sample) ||
        read_gameplay_input(
            1, &gameplay_pressed, &gameplay_held, &gameplay_released,
            &gameplay_sequence, gameplay_movement) != 2 ||
        gameplay_held != 0 || (gameplay_released & 1ULL) == 0 ||
        gameplay_sequence != 0) {
      throw std::runtime_error(
          "Expired controller transport did not release gameplay input");
    }
    // Detect a writer restart solely through gameplay input: no intervening
    // pose read may be required for Lua to discard a synthetic charge release.
    const auto publish_gameplay = [&](darktidevr::core::SharedControllerStateWriter& writer,
                                      std::uint64_t sequence, float trigger) {
      controller_sample.sequence = sequence;
      controller_sample.timestamp_ns = static_cast<std::uint64_t>(
          std::chrono::duration_cast<std::chrono::nanoseconds>(
              std::chrono::steady_clock::now().time_since_epoch()).count());
      controller_sample.hands[1].trigger = trigger;
      if (!writer.publish(controller_sample)) throw std::runtime_error("Controller fixture publish failed");
      return read_gameplay_input(1, &gameplay_pressed, &gameplay_held, &gameplay_released,
                                 &gameplay_sequence, gameplay_movement);
    };
    if (publish_gameplay(controller_writer, 47, 0) != 0 ||
        publish_gameplay(controller_writer, 48, 1) != 0 || !(gameplay_held & 1ULL)) {
      throw std::runtime_error("Could not establish held action before publisher replacement");
    }
    darktidevr::core::SharedControllerStateWriter replacement_controller_writer;
    if (publish_gameplay(replacement_controller_writer, 1, 1) != 3 ||
        gameplay_held != 0 || !(gameplay_released & 1ULL) || gameplay_sequence != 1) {
      throw std::runtime_error("Publisher replacement was not signalled independently of pose observation");
    }
    if (publish_gameplay(replacement_controller_writer, 2, 1) != 0 ||
        gameplay_held != 0 || gameplay_pressed != 0 || gameplay_released != 0 ||
        publish_gameplay(replacement_controller_writer, 3, 0) != 0 ||
        publish_gameplay(replacement_controller_writer, 4, 1) != 0 || !(gameplay_pressed & 1ULL) ||
        publish_gameplay(replacement_controller_writer, 5, 0) != 0 || !(gameplay_released & 1ULL)) {
      throw std::runtime_error("Publisher replacement did not retain neutral rearming and ordinary release");
    }
    {
      unsigned long long camera_pressed{}, camera_held{}, camera_released{},
          camera_sequence{}, camera_generation{};
      float camera_movement[2]{}, camera_stick[3]{};
      const auto read_camera = [&](int active) {
        return read_spectator_input(active, &camera_pressed, &camera_held,
                                    &camera_released, &camera_sequence,
                                    camera_movement, &camera_generation, camera_stick);
      };
      if (read_camera(1) != 0 || camera_held != 0 || camera_generation == 0) {
        throw std::runtime_error("Spectator reader did not initialize independently");
      }
      controller_sample.hands[1].buttons = darktidevr::core::controller_primary;
      controller_sample.hands[1].thumbstick_x = .75F;
      controller_sample.hands[1].thumbstick_y = -.5F;
      controller_sample.hands[1].aim_tracking_flags =
          darktidevr::core::controller_orientation_valid | darktidevr::core::controller_position_valid;
      if (publish_gameplay(replacement_controller_writer, 6, 0) != 0 || read_camera(1) != 0 ||
          !(camera_pressed & 32ULL) || !(gameplay_pressed & 32ULL) || camera_sequence != 6 ||
          camera_stick[0] != .75F || camera_stick[1] != -.5F || camera_stick[2] != 1.0F) {
        throw std::runtime_error("Camera/combat readers consumed each other's edge or lost sample metadata");
      }
      if (read_camera(0) != 0 || camera_held != 0 ||
          read_gameplay_input(1, &gameplay_pressed, &gameplay_held, &gameplay_released,
                              &gameplay_sequence, gameplay_movement) != 0 || !(gameplay_held & 32ULL) ||
          read_camera(1) != 0 || camera_held != 0) {
        throw std::runtime_error("Spectator cancellation changed combat or failed neutral rearming");
      }
      controller_sample.hands[1].buttons = 0;
      if (publish_gameplay(replacement_controller_writer, 7, 0) != 0 || read_camera(1) != 0) {
        throw std::runtime_error("Spectator neutral sample failed");
      }
      controller_sample.hands[1].buttons = darktidevr::core::controller_primary;
      if (publish_gameplay(replacement_controller_writer, 8, 0) != 0 || read_camera(1) != 0 ||
          !(camera_pressed & 32ULL)) throw std::runtime_error("Spectator fresh press did not rearm");
      const auto old_generation = camera_generation;
      darktidevr::core::SharedControllerStateWriter spectator_replacement;
      if (publish_gameplay(spectator_replacement, 1, 0) != 3 || read_camera(1) != 3 ||
          camera_held != 0 || camera_generation == old_generation) {
        throw std::runtime_error("Spectator publisher replacement was not independently cancelled");
      }
      controller_sample.timestamp_ns -= 200'000'000ULL;
      controller_sample.sequence = 2;
      if (!spectator_replacement.publish(controller_sample) || read_camera(1) != 2 ||
          camera_held != 0 || camera_sequence != 0 || camera_generation != 0 || camera_stick[2] != 0) {
        throw std::runtime_error("Spectator reader admitted expired input");
      }
    }
    // Synthetic (test) input: every reader answers 4 with neutral input unless
    // Lua permitted that one read.
    {
      const auto permit = reinterpret_cast<int (*)(int)>(
          GetProcAddress(module, "dtvr_permit_synthetic_input"));
      if (!permit) throw std::runtime_error("Missing synthetic input permit export");
      const auto check = [](bool condition, const char* message) {
        if (!condition) throw std::runtime_error(message);
      };
      using darktidevr::core::InputSource;
      constexpr int blocked = 4;
      darktidevr::core::SharedControllerStateWriter writer;
      controller_sample.source = InputSource::synthetic;
      controller_sample.hands[1].buttons = 0;
      // Settles the publisher change, then rearms on a released trigger.
      permit(1);
      publish_gameplay(writer, 1, 0);
      permit(1);
      check(publish_gameplay(writer, 2, 0) == 0, "Permitted synthetic input was refused");
      check(publish_gameplay(writer, 3, 1) == blocked && gameplay_pressed == 0 &&
                gameplay_held == 0 && gameplay_sequence == 0,
            "One permit admitted a second synthetic read");
      permit(1);
      publish_gameplay(writer, 4, 0);
      controller_sample.hands[0].thumbstick_y = 1.0F;
      permit(1);
      check(publish_gameplay(writer, 5, 1) == 0 && (gameplay_pressed & 1ULL) &&
                (gameplay_held & 1ULL) && gameplay_movement[1] > 0.5F,
            "Permitted synthetic press did not arrive");
      permit(0);
      check(publish_gameplay(writer, 6, 1) == blocked && gameplay_held == 0 &&
                gameplay_pressed == 0 && (gameplay_released & 1ULL) &&
                gameplay_movement[0] == 0.0F && gameplay_movement[1] == 0.0F,
            "A closed lock left a synthetic button or stick held");
      permit(1);
      check(publish_gameplay(writer, 7, 1) == 0 && gameplay_held == 0 &&
                gameplay_pressed == 0,
            "A button held through the lock fired when it opened again");
      const auto read_poses = [&] {
        return read_controller_state_v2(
            controller_values, controller_tracking_flags, controller_buttons,
            &controller_sequence, &controller_timestamp_ns,
            &controller_transport_generation);
      };
      controller_sample.hands[1].buttons = darktidevr::core::controller_primary;
      publish_gameplay(writer, 8, 1);
      check(read_poses() == blocked && controller_sequence == 8,
            "Synthetic controller poses were not blocked");
      for (int hand = 0; hand < 2; ++hand) {
        check(controller_buttons[hand] == 0 &&
                  controller_tracking_flags[hand * 2] == 0 &&
                  controller_tracking_flags[hand * 2 + 1] == 0,
              "Blocked synthetic hands kept a button or tracking");
        for (int i = 0; i < 18; ++i) {
          const float neutral = i == 6 || i == 13 ? 1.0F : 0.0F;
          check(controller_values[hand * 18 + i] == neutral,
                "Blocked synthetic hands kept a pose, trigger, grip or stick");
        }
      }
      permit(1);
      check(read_poses() == 0 && controller_buttons[1] != 0 &&
                controller_values[34] != 0.0F,
            "Permitted synthetic controller poses were changed");
      unsigned long long camera[4]{}, camera_generation{};
      float camera_movement[2]{}, camera_stick[3]{};
      check(read_spectator_input(1, &camera[0], &camera[1], &camera[2], &camera[3],
                                 camera_movement, &camera_generation,
                                 camera_stick) == blocked &&
                camera[1] == 0 && camera_stick[0] == 0.0F && camera_stick[2] == 0.0F,
            "Synthetic input reached the spectator camera");

      menu_sample.source = InputSource::synthetic;
      menu_sample.sequence = 9;
      menu_sample.primary_press_sequence = 77;
      menu_values[8] = 0xabcdefU;
      check(menu_writer.publish(menu_sample) &&
                read_menu_pointer_state_v3(menu_values, 13, &menu_sequence,
                                           &menu_timestamp, &menu_generation) == blocked &&
                menu_values[8] == 0xabcdefU,
            "Synthetic menu pointer was not blocked");
      permit(1);
      check(read_menu_pointer_state_v3(menu_values, 13, &menu_sequence,
                                       &menu_timestamp, &menu_generation) == 0 &&
                menu_values[8] == 77,
            "Permitted synthetic menu pointer was refused");

      darktidevr::core::SharedHeadPoseWriter head_writer;
      darktidevr::core::SharedHeadPoseSample head{};
      head.sequence = 1;
      head.recenter_generation = 1;
      head.pose = {{0.0F, 0.38268343F, 0.0F, 0.92387953F}, {0.1F, -0.2F, 0.3F}};
      head.body_follow_offset = {0.75F, 0.0F, -0.25F};
      head.render_vertical_fov_radians = 1.7F;
      head.render_aspect_ratio = 0.8888889F;
      head.render_width = 2112;
      head.render_height = 2304;
      head.render_frusta[0] = {-0.94F, 0.70F, -0.96F, 0.77F};
      head.render_frusta[1] = {-0.70F, 0.94F, -0.96F, 0.77F};
      head.floor_eye_height_metres = 1.68F;
      float head_values[25]{};
      unsigned long long head_sequence{};
      check(head_writer.publish(head) &&
                read_head_pose(head_values, &head_sequence) == blocked &&
                head_sequence == 1 && head_values[0] == 0.0F &&
                head_values[2] == 0.0F && head_values[4] == 0.0F &&
                head_values[6] == 1.0F && head_values[20] == 0.0F &&
                head_values[7] > 1.0F && head_values[24] == 1.68F,
            "A blocked synthetic head must be still and keep its projection");
      permit(1);
      check(read_head_pose(head_values, &head_sequence) == 0 &&
                head_values[4] > 0.38F && head_values[20] == 0.75F,
            "Permitted synthetic head pose was changed");
      check(read_head_pose(head_values, &head_sequence) == blocked &&
                head_values[4] == 0.0F && head_values[20] == 0.75F,
            "The body offset jumped when the lock closed");

      // Live input never needs a permit and never spends one.
      permit(0);
      head.source = controller_sample.source = menu_sample.source = InputSource::live;
      head.sequence = 2;
      menu_sample.sequence = 10;
      check(head_writer.publish(head) && read_head_pose(head_values, &head_sequence) == 0 &&
                head_values[4] > 0.38F,
            "A closed lock changed a live head pose");
      check(menu_writer.publish(menu_sample) &&
                read_menu_pointer_state_v3(menu_values, 13, &menu_sequence,
                                           &menu_timestamp, &menu_generation) == 0,
            "A closed lock refused a live menu pointer");
      check(publish_gameplay(writer, 9, 0) == 0 && publish_gameplay(writer, 10, 1) == 0 &&
                (gameplay_pressed & 1ULL) && read_poses() == 0 && controller_buttons[1] != 0,
            "A closed lock changed live controller input");
    }
    float ik_input[17]{0.0F, 0.0F, 1.5F, 0.45F, 0.35F, 1.25F,
                       0.25F, 0.1F, 0.8F, 0.0F, 1.0F, 0.0F,
                       0.0F, 0.0F, -1.0F, 0.36F, 0.34F};
    float ik_output[14]{};
    unsigned int ik_flags{};
    if (solve_two_bone_ik(nullptr, 17, ik_output, 14, &ik_flags) != 1 ||
        solve_two_bone_ik(ik_input, 16, ik_output, 14, &ik_flags) != 2 ||
        solve_two_bone_ik(ik_input, 17, ik_output, 14, &ik_flags) != 0 ||
        ik_flags != 0 || std::abs(ik_output[3] - ik_input[3]) > 1.0e-4F ||
        std::abs(ik_output[4] - ik_input[4]) > 1.0e-4F ||
        std::abs(ik_output[5] - ik_input[5]) > 1.0e-4F) {
      throw std::runtime_error("Native two-bone IK export contract failed");
    }
    ik_input[3] = 2.0F;
    ik_input[4] = 0.0F;
    ik_input[5] = 1.5F;
    if (solve_two_bone_ik(ik_input, 17, ik_output, 14, &ik_flags) != 0 ||
        (ik_flags & 2U) == 0U || ik_output[13] >= 0.70F) {
      throw std::runtime_error("Native two-bone IK reach clamp failed");
    }
    if (arm_pose(-1, 1) != 60) {
      throw std::runtime_error("Pose-tagged capture must reject invalid eyes");
    }
    if (set_render_extent(639, 2160) != 1 ||
        set_render_extent(1920, 2160) != 0 ||
        set_render_extent(0, 0) != 0) {
      throw std::runtime_error("Swapchain render-extent override contract failed");
    }
    if (lock_client_extent(0) != 0) {
      throw std::runtime_error("Swapchain client-extent lock contract failed");
    }
    if (set_render_projection(0.0F, 1.0F) != 1 ||
        set_render_projection(1.6F, 0.8888889F) != 0) {
      throw std::runtime_error("Render projection contract failed");
    }
    for (unsigned long long sequence = 1; sequence <= 9; ++sequence) {
      if (arm_pose(0, sequence) != 0) {
        throw std::runtime_error("A stale eye-tag queue must recover silently");
      }
    }
    if (tag_queue_depth() > 8 || tag_reset_count() == 0) {
      throw std::runtime_error("Eye-tag queue did not perform bounded recovery");
    }
    if (wait_eye_capture(-1, 0, 0) != 70 ||
        wait_eye_capture(0, 0, 0) != 0 || reset_tags() != 0 ||
        tag_queue_depth() != 0) {
      throw std::runtime_error("Synchronized eye wait/reset contract failed");
    }
    if (set_diagnostic_hooks(1) != 0 ||
        set_billboard_direct_view_direction(0.0F, 0.0F, 1) != 2 ||
        set_billboard_direct_view_direction(3.0F, 4.0F, 1) != 0 ||
        set_billboard_direct_view_direction(0.0F, 0.0F, 0) != 0 ||
        install() != 0 || install() != 0) {
      throw std::runtime_error("Hook installation must succeed and be idempotent");
    }
    if (set_diagnostic_hooks(0) != 1) {
      throw std::runtime_error(
          "Diagnostic hook selection must be immutable after installation");
    }
    ComPtr<ID3D12Device> device;
    if (FAILED(D3D12CreateDevice(nullptr, D3D_FEATURE_LEVEL_12_0,
                                 IID_PPV_ARGS(&device)))) {
      throw std::runtime_error("Failed to create the map-tracking test device");
    }
    // Private identity survives metadata refresh, but belongs only to its owner.
    ComPtr<ID3D12Fence> identity_owner;
    ComPtr<ID3D12Fence> unrelated_owner;
    if (FAILED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE,
                                  IID_PPV_ARGS(&identity_owner))) ||
        FAILED(device->CreateFence(0, D3D12_FENCE_FLAG_NONE,
                                  IID_PPV_ARGS(&unrelated_owner)))) {
      throw std::runtime_error("Could not create identity fixtures");
    }
    bool expired = false;
    if (!darktidevr::producer::mark_billboard_pipeline(identity_owner.Get()) ||
        !darktidevr::producer::is_billboard_pipeline(identity_owner.Get()) ||
        darktidevr::producer::is_billboard_pipeline(unrelated_owner.Get()) ||
        !darktidevr::producer::observe_lifetime(identity_owner.Get(),
            __uuidof(ID3D12Fence), [&expired] { expired = true; })) {
      throw std::runtime_error("Object identity must be private to its owner");
    }
    identity_owner.Reset();
    if (!expired || darktidevr::producer::is_billboard_pipeline(unrelated_owner.Get())) {
      throw std::runtime_error("Object release must retire its lifetime and identity");
    }

    D3D12_HEAP_PROPERTIES upload_properties{};
    upload_properties.Type = D3D12_HEAP_TYPE_UPLOAD;
    D3D12_RESOURCE_DESC buffer_description{};
    buffer_description.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
    buffer_description.Width = 256;
    buffer_description.Height = 1;
    buffer_description.DepthOrArraySize = 1;
    buffer_description.MipLevels = 1;
    buffer_description.SampleDesc.Count = 1;
    buffer_description.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
    ComPtr<ID3D12Resource> upload_buffer;
    if (FAILED(device->CreateCommittedResource(
            &upload_properties, D3D12_HEAP_FLAG_NONE, &buffer_description,
            D3D12_RESOURCE_STATE_GENERIC_READ, nullptr,
            IID_PPV_ARGS(&upload_buffer)))) {
      throw std::runtime_error("Failed to create the map-tracking test buffer");
    }
    const auto maps_before = billboard_resource_map_count();
    const auto matches_before = billboard_resource_map_match_count();
    const auto unmaps_before = billboard_resource_unmap_count();
    void* mapped{};
    const D3D12_RANGE no_cpu_reads{0, 0};
    if (FAILED(upload_buffer->Map(0, &no_cpu_reads, &mapped)) || !mapped) {
      throw std::runtime_error("Failed to map the map-tracking test buffer");
    }
    const D3D12_RANGE no_cpu_writes{0, 0};
    upload_buffer->Unmap(0, &no_cpu_writes);
    if (billboard_resource_map_count() != maps_before + 1 ||
        billboard_resource_map_match_count() != matches_before + 1 ||
        billboard_resource_unmap_count() != unmaps_before + 1) {
      throw std::runtime_error("Mapped upload tracking did not observe Map/Unmap");
    }
    const auto registry = std::make_shared<darktidevr::producer::BufferRegistry>();
    for (int refresh = 0; refresh < 2; ++refresh) {
      registry->track(upload_buffer.Get(), upload_buffer->GetGPUVirtualAddress(),
                      upload_buffer->GetDesc().Width, D3D12_HEAP_TYPE_UPLOAD);
      if (registry->records_locked().size() != 1) {
        throw std::runtime_error("Refreshing a buffer must replace its old registry record");
      }
    }
    upload_buffer.Reset();
    if (!registry->records_locked().empty()) {
      throw std::runtime_error("Destroyed buffers must leave no registry records");
    }
    unsigned long long stage_values[6]{};
    if (take_gpu_stage_profile(-1, stage_values) != 1 ||
        take_gpu_stage_profile(0, nullptr) != 1) {
      throw std::runtime_error("GPU stage profile argument validation failed");
    }
    if (enable_marker_log() != 0 || enable_marker_log() != 0) {
      throw std::runtime_error("Marker logging must enable idempotently");
    }
    if (enable_present_capture() != 0 || enable_present_capture() != 0) {
      throw std::runtime_error("Present capture must enable idempotently");
    }
    if (disable_present_capture() != 0 || disable_present_capture() != 0) {
      throw std::runtime_error("Present capture must disable idempotently");
    }
    if (capture(-1) != 30 || capture(2) != 30) {
      throw std::runtime_error("Invalid eye indices must be rejected");
    }
    if (capture(0) != 31 || capture_stage() != 1 || ready() != 0 || execute_count() != 0 ||
        present_count() != 0) {
      throw std::runtime_error(
          "Capture without an observed game queue/swapchain must remain inert");
    }
    std::cout << "native_capture.result=pass\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "native_capture: " << error.what() << '\n';
    return 1;
  }
}
