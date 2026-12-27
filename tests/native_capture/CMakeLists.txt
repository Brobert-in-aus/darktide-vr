add_executable(darktidevr-native-capture-tests main.cpp)
add_executable(darktidevr-cascade-stage-forwarding-tests cascade_stage_forwarding.cpp)
target_compile_options(darktidevr-cascade-stage-forwarding-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-cascade-stage-forwarding-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-cascade-stage-forwarding-tests PRIVATE minhook darktidevr_core)
add_test(NAME cascade_stage_forwarding COMMAND darktidevr-cascade-stage-forwarding-tests)
add_executable(darktidevr-compute-dispatch-forwarding-tests compute_dispatch_forwarding.cpp)
add_executable(darktidevr-engine-preparation-forwarding-tests engine_preparation_forwarding.cpp)
target_compile_options(darktidevr-engine-preparation-forwarding-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-engine-preparation-forwarding-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-engine-preparation-forwarding-tests PRIVATE minhook darktidevr_core)
add_test(NAME engine_preparation_forwarding COMMAND darktidevr-engine-preparation-forwarding-tests)
target_include_directories(darktidevr-compute-dispatch-forwarding-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_definitions(darktidevr-compute-dispatch-forwarding-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_compile_options(darktidevr-compute-dispatch-forwarding-tests PRIVATE /W4 /WX /permissive-)
target_link_libraries(darktidevr-compute-dispatch-forwarding-tests PRIVATE minhook darktidevr_core)
add_test(NAME compute_dispatch_forwarding COMMAND darktidevr-compute-dispatch-forwarding-tests)
add_executable(darktidevr-particle-submission-snapshot-tests particle_submission_snapshot.cpp)
target_include_directories(darktidevr-particle-submission-snapshot-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-particle-submission-snapshot-tests PRIVATE /W4 /WX /permissive-)
add_test(NAME particle_submission_snapshot COMMAND darktidevr-particle-submission-snapshot-tests)
add_executable(darktidevr-particle-submission-forwarding-tests particle_submission_forwarding.cpp)
target_include_directories(darktidevr-particle-submission-forwarding-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_definitions(darktidevr-particle-submission-forwarding-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_compile_options(darktidevr-particle-submission-forwarding-tests PRIVATE /W4 /WX /permissive-)
target_link_libraries(darktidevr-particle-submission-forwarding-tests PRIVATE minhook darktidevr_core)
add_test(NAME particle_submission_forwarding COMMAND darktidevr-particle-submission-forwarding-tests)
add_executable(darktidevr-thread-residency "${PROJECT_SOURCE_DIR}/tools/renderer_probe/thread-residency.cpp")
add_executable(darktidevr-dispatch-bundle-probe-tests dispatch_bundle_probe.cpp)
target_compile_options(darktidevr-dispatch-bundle-probe-tests PRIVATE /W4 /WX /permissive-)
add_test(NAME dispatch_bundle_probe COMMAND darktidevr-dispatch-bundle-probe-tests)
target_compile_options(darktidevr-thread-residency PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-thread-residency PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
if(BUILD_TESTING)
  add_test(NAME thread_residency_self COMMAND darktidevr-thread-residency --self-test)
  set_tests_properties(thread_residency_self PROPERTIES TIMEOUT 10)
endif()
add_executable(darktidevr-render-api-cpu-tests render_api_cpu_profile.cpp)
target_include_directories(darktidevr-render-api-cpu-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-render-api-cpu-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-render-api-cpu-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
if(BUILD_TESTING)
  add_test(NAME render_api_cpu_off COMMAND darktidevr-render-api-cpu-tests)
  add_test(NAME render_api_cpu_on COMMAND darktidevr-render-api-cpu-tests on)
  set_tests_properties(render_api_cpu_off render_api_cpu_on PROPERTIES RUN_SERIAL TRUE)
endif()
add_executable(darktidevr-deferred-function-lookup-tests deferred_function_lookup.cpp)
target_include_directories(darktidevr-deferred-function-lookup-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-deferred-function-lookup-tests PRIVATE /W4 /WX /permissive-)
if(BUILD_TESTING)
  add_test(NAME deferred_function_lookup COMMAND darktidevr-deferred-function-lookup-tests)
endif()
add_executable(darktidevr-guarded-copy-tests guarded_copy.cpp)
target_include_directories(darktidevr-guarded-copy-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-guarded-copy-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-guarded-copy-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
add_executable(darktidevr-billboard-equivalence-tests billboard_shader_equivalence.cpp)
target_compile_options(darktidevr-billboard-equivalence-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-billboard-equivalence-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-billboard-equivalence-tests PRIVATE d3d12 dxgi dxguid)
add_executable(darktidevr-bootstrap-selection-tests bootstrap_selection.cpp)
target_compile_options(darktidevr-bootstrap-selection-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-bootstrap-selection-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-bootstrap-selection-tests PRIVATE d3d12)
add_executable(darktidevr-pipeline-probe-tests pipeline_probe.cpp)
target_compile_options(darktidevr-pipeline-probe-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-pipeline-probe-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-pipeline-probe-tests PRIVATE d3d12 d3dcompiler)
add_executable(darktidevr-billboard-basis-tests billboard_basis.cpp)
add_executable(darktidevr-billboard-readback-tests billboard_draw_readback.cpp
  "${PROJECT_SOURCE_DIR}/src/producer/billboard_draw_readback.cpp")
target_include_directories(darktidevr-billboard-readback-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-billboard-readback-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-billboard-readback-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-billboard-readback-tests PRIVATE d3d12 dxgi dxguid)
target_compile_options(darktidevr-billboard-basis-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-billboard-basis-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-billboard-basis-tests PRIVATE d3d11 d3dcompiler)
add_executable(darktidevr-diagnostic-append-tests diagnostic_append_log.cpp)
target_include_directories(darktidevr-diagnostic-append-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-diagnostic-append-tests PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-diagnostic-append-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_compile_options(darktidevr-native-capture-tests PRIVATE
  /W4 /WX /permissive-)
target_compile_definitions(darktidevr-native-capture-tests PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN UNICODE _UNICODE)
target_link_libraries(darktidevr-native-capture-tests PRIVATE
  darktidevr_core
  d3d12
  dxgi)
# Its own directory: this file name must never sit beside a shipped binary.
add_library(darktidevr_engine_wrapper_fixture SHARED engine_wrapper_fixture.cpp)
target_compile_options(darktidevr_engine_wrapper_fixture PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr_engine_wrapper_fixture PRIVATE
  NOMINMAX WIN32_LEAN_AND_MEAN)
set_target_properties(darktidevr_engine_wrapper_fixture PROPERTIES
  OUTPUT_NAME amd_fidelityfx_framegeneration_dx12
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/engine_wrapper_fixture")
add_dependencies(darktidevr-native-capture-tests darktidevr_engine_wrapper_fixture)

if(BUILD_TESTING)
  add_test(NAME billboard_draw_readback COMMAND darktidevr-billboard-readback-tests)
  set_tests_properties(billboard_draw_readback PROPERTIES TIMEOUT 60 LABELS "billboard;offline;d3d12")
  add_test(NAME billboard_compiled_basis COMMAND darktidevr-billboard-basis-tests
    "${CMAKE_CURRENT_SOURCE_DIR}/billboard_basis.cs.hlsl")
  set_tests_properties(billboard_compiled_basis PROPERTIES TIMEOUT 30 LABELS "billboard;offline")
  add_test(NAME bootstrap_selection COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File
    "${CMAKE_CURRENT_SOURCE_DIR}/test-bootstrap-selection.ps1"
    -Executable $<TARGET_FILE:darktidevr-bootstrap-selection-tests>
    -CaptureLibrary $<TARGET_FILE:darktidevr_native_capture>
    -BootstrapLibrary $<TARGET_FILE:darktidevr_d3d12_bootstrap>)
  set_tests_properties(bootstrap_selection PROPERTIES TIMEOUT 60 LABELS "native;d3d12;offline")
  foreach(mode IN ITEMS apply fallback)
    add_test(NAME pipeline_probe_${mode} COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File
      "${CMAKE_CURRENT_SOURCE_DIR}/test-pipeline-probe.ps1"
      -Executable $<TARGET_FILE:darktidevr-pipeline-probe-tests>
      -CaptureLibrary $<TARGET_FILE:darktidevr_native_capture>
      -ReflectionLibrary "${PROJECT_SOURCE_DIR}/build/dependencies/dxc-runtime/dxcompiler.dll" -Mode ${mode})
    set_tests_properties(pipeline_probe_${mode} PROPERTIES TIMEOUT 45 LABELS "native;d3d12;offline")
  endforeach()
  add_test(NAME diagnostic_append_log COMMAND darktidevr-diagnostic-append-tests)
  set_tests_properties(diagnostic_append_log PROPERTIES TIMEOUT 30 LABELS "native;offline")
  add_test(NAME native_capture_hooks
    COMMAND darktidevr-native-capture-tests
      $<TARGET_FILE:darktidevr_native_capture>)
  foreach(mode forced default)
    add_test(NAME native_capture_packing_${mode}
      COMMAND darktidevr-native-capture-tests
        $<TARGET_FILE:darktidevr_native_capture> --packing-${mode}
        $<TARGET_FILE:darktidevr_engine_wrapper_fixture>)
    set_tests_properties(native_capture_packing_${mode} PROPERTIES
      TIMEOUT 60 LABELS "native;d3d12;present;offline")
  endforeach()
  add_test(NAME native_capture_idle_ngx_flag
    COMMAND darktidevr-native-capture-tests
      $<TARGET_FILE:darktidevr_native_capture> --idle-ngx-flag)
  set_tests_properties(native_capture_idle_ngx_flag PROPERTIES
    TIMEOUT 60 LABELS "native;d3d12;offline")
  set_tests_properties(native_capture_hooks PROPERTIES
    LABELS "phase1;d3d12;native")
  # The producer's probe logs have fixed names. A process that finds one held
  # by another leaves its probes off, so each test gets its own directory.
  foreach(test native_capture_hooks native_capture_idle_ngx_flag
          native_capture_packing_forced native_capture_packing_default)
    set(test_temporary "${CMAKE_CURRENT_BINARY_DIR}/temporary/${test}")
    file(MAKE_DIRECTORY "${test_temporary}")
    set_tests_properties(${test} PROPERTIES
      ENVIRONMENT "TEMP=${test_temporary};TMP=${test_temporary}")
  endforeach()
endif()

# Explicit offline benchmark; requires a copied DLL and isolated TEMP per run.
# Not registered as a CTest because baseline/candidate selection is external.
add_executable(darktidevr-hook-performance hook_performance.cpp)
add_executable(darktidevr-descriptor-copy-performance descriptor_copy_performance.cpp)
target_compile_options(darktidevr-descriptor-copy-performance PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-descriptor-copy-performance PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_link_libraries(darktidevr-descriptor-copy-performance PRIVATE d3d12)
target_compile_options(darktidevr-hook-performance PRIVATE /W4 /WX /permissive-)
target_compile_definitions(darktidevr-hook-performance PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_link_libraries(darktidevr-hook-performance PRIVATE d3d12 dxgi)

add_executable(darktidevr-shader-pair-performance-tests shader_pair_performance.cpp)
add_executable(darktidevr-profile-percentile-tests profile_percentiles.cpp)
target_include_directories(darktidevr-profile-percentile-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-profile-percentile-tests PRIVATE /W4 /WX /permissive-)
target_include_directories(darktidevr-shader-pair-performance-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_options(darktidevr-shader-pair-performance-tests PRIVATE /W4 /WX /permissive-)
if(BUILD_TESTING)
  add_test(NAME guarded_diagnostic_copy COMMAND darktidevr-guarded-copy-tests)
  add_test(NAME profile_percentiles COMMAND darktidevr-profile-percentile-tests)
  set_tests_properties(guarded_diagnostic_copy PROPERTIES TIMEOUT 30 LABELS "native;offline")
  add_test(NAME shader_pair_snapshot_performance COMMAND darktidevr-shader-pair-performance-tests)
endif()
add_executable(darktidevr-enhanced-barrier-interest-tests enhanced_barrier_interest.cpp)
target_include_directories(darktidevr-enhanced-barrier-interest-tests PRIVATE "${PROJECT_SOURCE_DIR}/src")
target_compile_definitions(darktidevr-enhanced-barrier-interest-tests PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN)
target_compile_options(darktidevr-enhanced-barrier-interest-tests PRIVATE /W4 /WX /permissive-)
add_test(NAME enhanced_barrier_interest COMMAND darktidevr-enhanced-barrier-interest-tests)
