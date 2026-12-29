#include "core/streamline_stereo_inputs.h"
#include "core/streamline_render_extent.h"
#include "producer/streamline_eye_tags.h"

#include <cstdint>
#include <iostream>
#include <stdexcept>

namespace {

using darktidevr::core::StreamlineEyeInputSet;
using darktidevr::core::StreamlineStereoPresentationStatus;
using darktidevr::core::StreamlineStereoPresentationTransaction;
using darktidevr::core::StreamlineStereoPresentTarget;
using darktidevr::core::StreamlineStereoInputStatus;
using darktidevr::core::StreamlineStereoResource;

void expect(bool condition, const char* message) {
  if (!condition) {
    throw std::runtime_error(message);
  }
}

void fill(StreamlineEyeInputSet& inputs, std::uint32_t frame,
          std::uintptr_t base) {
  darktidevr::core::begin_streamline_eye_frame(inputs, frame);
  for (std::uint8_t value = 0;
       value < static_cast<std::uint8_t>(StreamlineStereoResource::count);
       ++value) {
    expect(darktidevr::core::observe_streamline_eye_resource(
               inputs, static_cast<StreamlineStereoResource>(value),
               base + value),
           "complete resource observation rejected");
  }
}

StreamlineStereoPresentationTransaction ready_transaction() {
  StreamlineStereoPresentationTransaction transaction{};
  transaction.snapshot_ready = true;
  transaction.source_frame_indices = {42, 43};
  transaction.source_token_calls = {100, 101};
  transaction.source_viewports = {7, 8};
  transaction.target_frame_token = 900;
  transaction.target_frame_index = 44;
  transaction.stereo_backbuffer = 1000;
  transaction.stereo_width = 4992;
  transaction.stereo_height = 2688;
  transaction.eye_width = 2496;
  transaction.format = 28;
  transaction.resource_state = 0;
  transaction.consumer_slot_reserved = true;
  return transaction;
}

StreamlineStereoPresentTarget matching_present_target() {
  return {1000, 2000, 4992, 4992, 2688, 2688, 28, 28, 0, 0};
}

}  // namespace

int main() {
  try {
    int depth{}, motion{}, color{};
    std::array<darktidevr::producer::StreamlineTagInput, 3> tag_inputs{{
        {&depth, 1664, 1792, 64, 41}, {&motion, 1664, 1792, 64, 34},
        {&color, 2496, 2688, 64, 28}}};
    darktidevr::producer::StreamlineEyeTags left_tags, right_tags;
    expect(left_tags.data() == nullptr && left_tags.count() == 0,
           "unprepared tags must not be exposed");
    expect(left_tags.prepare(0, 2496, 2688, tag_inputs) &&
               right_tags.prepare(1, 2496, 2688, tag_inputs),
           "valid individual eye tag preparation failed");
    expect(left_tags.data()[3].extent.left == 0 &&
               right_tags.data()[3].extent.left == 2496 &&
               right_tags.data()[3].resource == nullptr,
           "packed backbuffer subrects must preserve eye identity");
    expect(right_tags.data()[2].extent.left == 0 &&
               right_tags.data()[2].resource->native == &color &&
               right_tags.data()[2].lifecycle == 1,
           "per-eye color input must retain its own extent and lifetime");
    tag_inputs[1].native = &depth;
    expect(!right_tags.prepare(1, 2496, 2688, tag_inputs) &&
               right_tags.data() == nullptr && right_tags.count() == 0,
           "failed prepare must invalidate previously ready tags");
    tag_inputs[1].native = &motion;
    tag_inputs[2].width = 4992;
    expect(!right_tags.prepare(1, 2496, 2688, tag_inputs),
           "packed color cannot masquerade as an individual-eye input");
    tag_inputs[2].width = 2496;
    expect(!right_tags.prepare(2, 2496, 2688, tag_inputs) &&
               !right_tags.prepare(1, ~0U, 2688, tag_inputs),
           "invalid eye or overflowing packed width must fail");
    // Actual engine buffer sizes, not a baked-in Quality-mode fraction, select
    // depth/motion extents. Keep final colour at the runtime's recommended size.
    for (const auto input_width : {1500U, 1764U, 2000U, 3000U}) {
      auto varied_inputs = tag_inputs;
      varied_inputs[0].width = varied_inputs[1].width = input_width;
      varied_inputs[0].height = varied_inputs[1].height = input_width * 2 / 3;
      varied_inputs[2].width = 3000;
      varied_inputs[2].height = 2000;
      expect(right_tags.prepare(1, 3000, 2000, varied_inputs) &&
                 right_tags.data()[0].extent.width == input_width &&
                 right_tags.data()[1].extent.height == input_width * 2 / 3 &&
                 right_tags.data()[2].extent.width == 3000 &&
                 right_tags.data()[3].extent.left == 3000,
             "input quality changes must preserve runtime-sized final and eye offset");
    }
    StreamlineEyeInputSet eye0{};
    StreamlineEyeInputSet eye1{};
    expect(darktidevr::core::evaluate_streamline_stereo_inputs(eye0, eye1)
               .status == StreamlineStereoInputStatus::incomplete,
           "empty inputs must fail closed");
    expect(!darktidevr::core::observe_streamline_eye_resource(
               eye0, StreamlineStereoResource::depth, 1),
           "resource observation without frame identity must fail");

    fill(eye0, 42, 100);
    fill(eye1, 42, 200);
    expect(darktidevr::core::evaluate_streamline_stereo_inputs(eye0, eye1)
               .status == StreamlineStereoInputStatus::ready,
           "complete distinct same-frame inputs must pass");

    fill(eye1, 43, 200);
    expect(darktidevr::core::evaluate_streamline_stereo_inputs(eye0, eye1)
               .status == StreamlineStereoInputStatus::frame_mismatch,
           "different frame identities must fail");

    fill(eye1, 42, 200);
    const auto depth_index =
        static_cast<std::size_t>(StreamlineStereoResource::depth);
    const auto motion_index =
        static_cast<std::size_t>(StreamlineStereoResource::motion_vectors);
    eye1.resources[depth_index] = eye0.resources[depth_index];
    eye1.resources[motion_index] = eye0.resources[motion_index];
    const auto aliased =
        darktidevr::core::evaluate_streamline_stereo_inputs(eye0, eye1);
    const auto expected_aliases =
        darktidevr::core::streamline_resource_bit(
            StreamlineStereoResource::depth) |
        darktidevr::core::streamline_resource_bit(
            StreamlineStereoResource::motion_vectors);
    expect(aliased.status == StreamlineStereoInputStatus::cross_eye_alias &&
               aliased.aliased_mask == expected_aliases,
           "aliased inputs must identify each shared resource class");

    darktidevr::core::begin_streamline_eye_frame(eye1, 42);
    expect(!darktidevr::core::observe_streamline_eye_resource(
               eye1, StreamlineStereoResource::depth, 0),
           "null resource identities must be rejected");
    expect(darktidevr::core::evaluate_streamline_stereo_inputs(eye0, eye1)
               .status == StreamlineStereoInputStatus::incomplete,
           "partially observed inputs must remain incomplete");

    auto transaction = ready_transaction();
    darktidevr::core::begin_streamline_eye_frame(eye1, ~0U);
    expect(!darktidevr::core::observe_streamline_eye_resource(
               eye1, StreamlineStereoResource::depth, 200),
           "unknown frame sentinel must not accept temporal resources");
    expect(!darktidevr::core::streamline_eye_inputs_complete(eye1),
           "unknown frame must remain incomplete");
    expect(!darktidevr::core::streamline_source_values_coherent(~std::uint64_t{}, 0) &&
               !darktidevr::core::streamline_source_values_coherent(0, ~std::uint64_t{}),
           "counter wrap must not imply adjacent source timing");
    expect(darktidevr::core::streamline_source_values_coherent(
               ~std::uint64_t{}, ~std::uint64_t{} - 1),
           "valid adjacent counters near their limit must remain coherent");
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::ready_to_stage,
           "complete transaction must become ready to stage");
    transaction.source_frame_indices[1] = 44;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::source_timing_mismatch,
           "nonadjacent source frames must fail closed");
    transaction = ready_transaction();
    transaction.source_viewports[1] = transaction.source_viewports[0];
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::invalid_viewports,
           "aliased viewports must fail closed");
    transaction = ready_transaction();
    transaction.target_frame_index = 43;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::invalid_target_frame,
           "target frame must follow both source frames");
    transaction = ready_transaction();
    transaction.stereo_width = 2496;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::invalid_backbuffer,
           "non-stereo extent must fail closed");
    transaction = ready_transaction();
    transaction.consumer_slot_reserved = false;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::transport_unavailable,
           "generation present must not start without reserved transport");
    transaction = ready_transaction();
    transaction.generation_present_submitted = true;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::awaiting_generated_present,
           "submitted generation present must wait for its GPU fence");
    transaction.generated_output_fence_complete = true;
    expect(darktidevr::core::evaluate_streamline_stereo_presentation(transaction) ==
               StreamlineStereoPresentationStatus::ready_to_publish,
           "only a fence-complete output may be published");

    auto present_target = matching_present_target();
    expect(darktidevr::core::streamline_stereo_present_target_matches(
               present_target),
           "matching distinct stereo and Present targets must pass");
    present_target.present_width = 2496;
    expect(!darktidevr::core::streamline_stereo_present_target_matches(
               present_target),
           "mismatched Present extent must fail closed");
    present_target = matching_present_target();
    present_target.present_backbuffer = present_target.stereo_backbuffer;
    expect(!darktidevr::core::streamline_stereo_present_target_matches(
               present_target),
           "the staging source and Present destination must be distinct");

    const auto normal = darktidevr::core::streamline_render_extent(2496, 2688, false);
    using darktidevr::core::streamline_isolated_eye_matches;
    expect(streamline_isolated_eye_matches(0, 0, 3000, 2000, 3000, 2000) &&
               !streamline_isolated_eye_matches(0, 1, 3000, 2000, 3000, 2000) &&
               !streamline_isolated_eye_matches(1, -1, 3000, 2000, 3000, 2000) &&
               !streamline_isolated_eye_matches(1, 1, 6000, 2000, 3000, 2000) &&
               !streamline_isolated_eye_matches(2, 2, 3000, 2000, 3000, 2000),
           "isolated capture requires exact eye identity and dimensions, even for landscape eyes");
    const auto packed = darktidevr::core::streamline_render_extent(2496, 2688, true);
    expect(normal.eye_width == packed.eye_width && normal.height == packed.height &&
               normal.present_width == 2496 && packed.present_width == 4992,
           "packing must only change presentation dimensions");
    expect(packed.accepts_eye(2496, 2688) && !packed.accepts_eye(4992, 2688) &&
               !packed.accepts_eye(2496, 1344),
           "changed engine dimensions must fail instead of being resampled");
    expect(!darktidevr::core::streamline_render_extent(3841, 2688, true).eye_width &&
               !darktidevr::core::streamline_render_extent(UINT64_MAX, 2688, true).eye_width &&
               !darktidevr::core::streamline_render_extent(2496, 0, false).eye_width &&
               darktidevr::core::streamline_render_extent(3840, 2688, true).present_width == 7680,
           "invalid or overflowing presentation sizes must be rejected");

    using darktidevr::core::streamline_resize_width;
    expect(streamline_resize_width(2076, true, true) == 4152 &&
               streamline_resize_width(2076, true, false) == 2076 &&
               streamline_resize_width(2076, false, true) == 2076,
           "a present the engine can see must stay one eye wide");

    std::cout << "streamline_stereo_inputs=pass\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "streamline_stereo_inputs: " << error.what() << '\n';
    return 1;
  }
}
