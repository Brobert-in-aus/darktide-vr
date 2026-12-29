#include "core/shared_object_name.h"
#include "core/shared_head_pose.h"

#include <Windows.h>

#include <cmath>
#include <limits>
#include <stdexcept>

namespace darktidevr::core {
namespace {

struct SharedLayout {
  volatile LONG64 epoch{};
  volatile LONG64 writer_generation{};
  volatile LONG64 sequence{};
  volatile LONG64 published_tick_ms{};
  volatile LONG recenter_generation{};
  volatile LONG source{};
  float position_x{};
  float position_y{};
  float position_z{};
  float orientation_x{};
  float orientation_y{};
  float orientation_z{};
  float orientation_w{1.0F};
  float body_follow_x{};
  float body_follow_y{};
  float body_follow_z{};
  float render_vertical_fov{};
  float render_aspect_ratio{};
  volatile LONG render_width{};
  volatile LONG render_height{};
  float eye0_left{};
  float eye0_right{};
  float eye0_down{};
  float eye0_up{};
  float eye1_left{};
  float eye1_right{};
  float eye1_down{};
  float eye1_up{};
  float ipd_metres{0.064F};
  float floor_eye_height_metres{};
  volatile LONG64 pair_epoch{};
  volatile LONG64 pair_ready_value{};
  volatile LONG64 gameplay_generation{};
  volatile LONG64 eye_surface_generation{};
  volatile LONG64 menu_surface_generation{};
  volatile LONG64 pair_gameplay_generation{};
  volatile LONG64 pair_eye0_pose_sequence{};
  volatile LONG64 pair_eye1_pose_sequence{};
  float pair_eye0_vertical_fov{};
  float pair_eye1_vertical_fov{};
  float pair_eye0_aspect_ratio{};
  float pair_eye1_aspect_ratio{};
};

static_assert(alignof(SharedLayout) >= alignof(LONG64));

bool valid(const SharedHeadPoseSample& sample) {
  const auto& p = sample.pose.position;
  const auto& body = sample.body_follow_offset;
  const auto& q = sample.pose.orientation;
  const auto norm =
      std::sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
  const auto valid_frustum = [](const EyeFrustumHalfAngles& frustum) {
    constexpr float half_pi = 1.57079633F;
    return std::isfinite(frustum.left) && std::isfinite(frustum.right) &&
           std::isfinite(frustum.down) && std::isfinite(frustum.up) &&
           frustum.left > -half_pi && frustum.right < half_pi &&
           frustum.down > -half_pi && frustum.up < half_pi &&
           frustum.left < frustum.right && frustum.down < frustum.up;
  };
  return sample.sequence != 0 &&
         sample.recenter_generation != 0 &&
         valid_input_source(sample.source) &&
         sample.sequence <=
             static_cast<std::uint64_t>(std::numeric_limits<LONG64>::max()) &&
         std::isfinite(p.x) && std::isfinite(p.y) &&
         std::isfinite(p.z) && std::isfinite(body.x) &&
         std::isfinite(body.y) && std::isfinite(body.z) &&
         std::isfinite(q.x) && std::isfinite(q.y) &&
         std::isfinite(q.z) && std::isfinite(q.w) &&
         std::abs(norm - 1.0F) <= 0.01F &&
         std::isfinite(sample.render_vertical_fov_radians) &&
         sample.render_vertical_fov_radians > 0.0F &&
         sample.render_vertical_fov_radians < 3.14159265F &&
         std::isfinite(sample.render_aspect_ratio) &&
         sample.render_aspect_ratio > 0.0F &&
         sample.render_width >= 640 && sample.render_width <= 7680 &&
         sample.render_height >= 640 && sample.render_height <= 7680 &&
         std::isfinite(sample.ipd_metres) && sample.ipd_metres >= 0.03F &&
         sample.ipd_metres <= 0.10F &&
         std::isfinite(sample.floor_eye_height_metres) &&
         (sample.floor_eye_height_metres == 0.0F ||
          (sample.floor_eye_height_metres >= 0.2F &&
           sample.floor_eye_height_metres <= 3.5F)) &&
         valid_frustum(sample.render_frusta[0]) &&
         valid_frustum(sample.render_frusta[1]);
}

bool valid(const SharedRenderedEyePairPose& pair) {
  constexpr auto max_shared_counter =
      static_cast<std::uint64_t>(std::numeric_limits<LONG64>::max());
  return pair.ready_value != 0 && pair.ready_value <= max_shared_counter &&
         pair.eye_pose_sequences[0] != 0 &&
         pair.eye_pose_sequences[1] != 0 &&
         pair.eye_pose_sequences[0] <= max_shared_counter &&
         pair.eye_pose_sequences[1] <= max_shared_counter &&
         std::isfinite(pair.vertical_fov_radians[0]) &&
         std::isfinite(pair.vertical_fov_radians[1]) &&
         std::isfinite(pair.aspect_ratios[0]) &&
         std::isfinite(pair.aspect_ratios[1]) &&
         pair.vertical_fov_radians[0] > 0.0F &&
         pair.vertical_fov_radians[0] < 3.14159265F &&
         pair.vertical_fov_radians[1] > 0.0F &&
         pair.vertical_fov_radians[1] < 3.14159265F &&
         pair.aspect_ratios[0] > 0.0F && pair.aspect_ratios[1] > 0.0F;
}

void close_mapping(void*& mapping, void*& view) {
  if (view) {
    UnmapViewOfFile(view);
    view = nullptr;
  }
  if (mapping) {
    CloseHandle(static_cast<HANDLE>(mapping));
    mapping = nullptr;
  }
}

}  // namespace

SharedHeadPoseWriter::SharedHeadPoseWriter() {
  mapping_ = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE,
                                0, sizeof(SharedLayout),
                                shared_object_name(kSharedHeadPoseName).c_str());
  if (!mapping_) {
    throw std::runtime_error("CreateFileMapping(shared head pose) failed");
  }
  view_ = MapViewOfFile(static_cast<HANDLE>(mapping_), FILE_MAP_ALL_ACCESS, 0,
                        0, sizeof(SharedLayout));
  if (!view_) {
    close_mapping(mapping_, view_);
    throw std::runtime_error("MapViewOfFile(shared head pose) failed");
  }

  // A reader in Darktide can keep the named mapping alive after a harness
  // restart. Establish a clean writer session so neither the last pose nor its
  // rendered-pair tag can be mistaken for data from the new XR session.
  auto& data = *static_cast<SharedLayout*>(view_);
  InterlockedExchange64(&data.epoch, 1);
  InterlockedIncrement64(&data.writer_generation);
  InterlockedExchange64(&data.sequence, 0);
  InterlockedExchange64(&data.published_tick_ms, 0);
  data.recenter_generation = 0;
  data.source = static_cast<LONG>(InputSource::synthetic);
  data.render_vertical_fov = 0.0F;
  data.render_aspect_ratio = 0.0F;
  data.render_width = 0;
  data.render_height = 0;
  data.body_follow_x = 0.0F;
  data.body_follow_y = 0.0F;
  data.body_follow_z = 0.0F;
  data.eye0_left = 0.0F;
  data.eye0_right = 0.0F;
  data.eye0_down = 0.0F;
  data.eye0_up = 0.0F;
  data.eye1_left = 0.0F;
  data.eye1_right = 0.0F;
  data.eye1_down = 0.0F;
  data.eye1_up = 0.0F;
  data.ipd_metres = 0.0F;
  data.floor_eye_height_metres = 0.0F;
  MemoryBarrier();
  InterlockedExchange64(&data.epoch, 2);
  InterlockedExchange64(&data.pair_epoch, 1);
  InterlockedExchange64(&data.pair_ready_value, 0);
  InterlockedExchange64(&data.gameplay_generation, 0);
  InterlockedExchange64(&data.eye_surface_generation, 0);
  InterlockedExchange64(&data.menu_surface_generation, 0);
  InterlockedExchange64(&data.pair_gameplay_generation, 0);
  InterlockedExchange64(&data.pair_eye0_pose_sequence, 0);
  InterlockedExchange64(&data.pair_eye1_pose_sequence, 0);
  data.pair_eye0_vertical_fov = 0.0F;
  data.pair_eye1_vertical_fov = 0.0F;
  data.pair_eye0_aspect_ratio = 0.0F;
  data.pair_eye1_aspect_ratio = 0.0F;
  MemoryBarrier();
  InterlockedExchange64(&data.pair_epoch, 2);
}

SharedHeadPoseWriter::~SharedHeadPoseWriter() {
  close_mapping(mapping_, view_);
}

bool SharedHeadPoseWriter::publish(const SharedHeadPoseSample& sample) {
  if (!valid(sample)) {
    return false;
  }
  auto& data = *static_cast<SharedLayout*>(view_);
  InterlockedIncrement64(&data.epoch);
  data.position_x = sample.pose.position.x;
  data.position_y = sample.pose.position.y;
  data.position_z = sample.pose.position.z;
  data.orientation_x = sample.pose.orientation.x;
  data.orientation_y = sample.pose.orientation.y;
  data.orientation_z = sample.pose.orientation.z;
  data.orientation_w = sample.pose.orientation.w;
  data.body_follow_x = sample.body_follow_offset.x;
  data.body_follow_y = sample.body_follow_offset.y;
  data.body_follow_z = sample.body_follow_offset.z;
  data.render_vertical_fov = sample.render_vertical_fov_radians;
  data.render_aspect_ratio = sample.render_aspect_ratio;
  data.render_width = static_cast<LONG>(sample.render_width);
  data.render_height = static_cast<LONG>(sample.render_height);
  data.eye0_left = sample.render_frusta[0].left;
  data.eye0_right = sample.render_frusta[0].right;
  data.eye0_down = sample.render_frusta[0].down;
  data.eye0_up = sample.render_frusta[0].up;
  data.eye1_left = sample.render_frusta[1].left;
  data.eye1_right = sample.render_frusta[1].right;
  data.eye1_down = sample.render_frusta[1].down;
  data.eye1_up = sample.render_frusta[1].up;
  data.ipd_metres = sample.ipd_metres;
  data.floor_eye_height_metres = sample.floor_eye_height_metres;
  data.recenter_generation =
      static_cast<LONG>(sample.recenter_generation);
  data.source = static_cast<LONG>(sample.source);
  InterlockedExchange64(&data.sequence,
                        static_cast<LONG64>(sample.sequence));
  InterlockedExchange64(&data.published_tick_ms,
                        static_cast<LONG64>(GetTickCount64()));
  MemoryBarrier();
  InterlockedIncrement64(&data.epoch);
  return true;
}

bool SharedHeadPoseWriter::read_rendered_pair(
    SharedRenderedEyePairPose& pair) const {
  const auto& data = *static_cast<const SharedLayout*>(view_);
  for (int attempt = 0; attempt < 4; ++attempt) {
    const auto before = data.pair_epoch;
    MemoryBarrier();
    if ((before & 1) != 0) {
      continue;
    }
    SharedRenderedEyePairPose candidate{
        static_cast<std::uint64_t>(data.pair_ready_value),
        static_cast<std::uint64_t>(data.pair_gameplay_generation),
        {static_cast<std::uint64_t>(data.pair_eye0_pose_sequence),
         static_cast<std::uint64_t>(data.pair_eye1_pose_sequence)},
        {data.pair_eye0_vertical_fov, data.pair_eye1_vertical_fov},
        {data.pair_eye0_aspect_ratio, data.pair_eye1_aspect_ratio}};
    MemoryBarrier();
    const auto after = data.pair_epoch;
    if (before == after && (after & 1) == 0 && valid(candidate)) {
      pair = candidate;
      return true;
    }
  }
  return false;
}

std::uint64_t SharedHeadPoseWriter::transport_generation() const {
  const auto& data = *static_cast<const SharedLayout*>(view_);
  return static_cast<std::uint64_t>(data.writer_generation);
}

std::uint64_t SharedHeadPoseWriter::read_gameplay_generation() const {
  const auto& data = *static_cast<const SharedLayout*>(view_);
  const auto generation = data.gameplay_generation;
  return generation > 0 ? static_cast<std::uint64_t>(generation) : 0;
}

std::uint64_t SharedHeadPoseWriter::read_eye_surface_generation() const {
  const auto& data = *static_cast<const SharedLayout*>(view_);
  const auto generation = data.eye_surface_generation;
  return generation > 0 ? static_cast<std::uint64_t>(generation) : 0;
}

std::uint64_t SharedHeadPoseWriter::read_menu_surface_generation() const {
  const auto& data = *static_cast<const SharedLayout*>(view_);
  const auto generation = data.menu_surface_generation;
  return generation > 0 ? static_cast<std::uint64_t>(generation) : 0;
}

SharedHeadPoseReader::~SharedHeadPoseReader() {
  close_mapping(mapping_, view_);
}

bool SharedHeadPoseReader::ensure_open() {
  if (view_) {
    return true;
  }
  std::scoped_lock lock(open_mutex_);
  if (view_) {
    return true;
  }
  mapping_ = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE,
                              shared_object_name(kSharedHeadPoseName).c_str());
  if (!mapping_) {
    return false;
  }
  view_ = MapViewOfFile(static_cast<HANDLE>(mapping_), FILE_MAP_ALL_ACCESS, 0,
                        0, sizeof(SharedLayout));
  if (!view_) {
    close_mapping(mapping_, view_);
    return false;
  }
  return true;
}

bool SharedHeadPoseReader::read(SharedHeadPoseSample& sample,
                               SharedHeadPoseReadDiagnostics* diagnostics) {
  SharedHeadPoseReadDiagnostics observation{};
  auto finish = [&](const char* reason, bool success) {
    observation.reason = reason;
    if (diagnostics) *diagnostics = observation;
    return success;
  };
  if (!ensure_open()) {
    return finish("mapping_unavailable", false);
  }
  const auto& data = *static_cast<const SharedLayout*>(view_);
  for (int attempt = 0; attempt < 4; ++attempt) {
    const auto before = data.epoch;
    observation.attempts = attempt + 1;
    observation.epoch_before = static_cast<std::uint64_t>(before);
    MemoryBarrier();
    if ((before & 1) != 0) {
      observation.reason = "writer_busy";
      continue;
    }
    SharedHeadPoseSample candidate{};
    candidate.sequence = static_cast<std::uint64_t>(data.sequence);
    candidate.transport_generation =
        static_cast<std::uint64_t>(data.writer_generation);
    candidate.recenter_generation =
        static_cast<std::uint32_t>(data.recenter_generation);
    candidate.source = static_cast<InputSource>(data.source);
    const auto published_tick_ms =
        static_cast<std::uint64_t>(data.published_tick_ms);
    candidate.pose.position =
        {data.position_x, data.position_y, data.position_z};
    candidate.pose.orientation = {data.orientation_x, data.orientation_y,
                                  data.orientation_z, data.orientation_w};
    candidate.body_follow_offset =
        {data.body_follow_x, data.body_follow_y, data.body_follow_z};
    candidate.render_vertical_fov_radians = data.render_vertical_fov;
    candidate.render_aspect_ratio = data.render_aspect_ratio;
    candidate.render_width = static_cast<std::uint32_t>(data.render_width);
    candidate.render_height = static_cast<std::uint32_t>(data.render_height);
    candidate.render_frusta[0] =
        {data.eye0_left, data.eye0_right, data.eye0_down, data.eye0_up};
    candidate.render_frusta[1] =
        {data.eye1_left, data.eye1_right, data.eye1_down, data.eye1_up};
    candidate.ipd_metres = data.ipd_metres;
    candidate.floor_eye_height_metres = data.floor_eye_height_metres;
    MemoryBarrier();
    const auto after = data.epoch;
    const auto now_ms = GetTickCount64();
    observation.now_ms = now_ms;
    observation.published_ms = published_tick_ms;
    observation.sequence = candidate.sequence;
    observation.epoch_after = static_cast<std::uint64_t>(after);
    const auto fresh = now_ms >= published_tick_ms &&
                       now_ms - published_tick_ms <= 250;
    if (before == after && (after & 1) == 0 && fresh &&
        candidate.transport_generation != 0 && valid(candidate)) {
      sample = candidate;
      return finish("ok", true);
    }
    observation.reason = before != after || (after & 1) != 0
        ? "read_collision" : now_ms < published_tick_ms ? "future_timestamp"
        : !fresh ? "stale" : candidate.transport_generation == 0
        ? "missing_generation" : "invalid_sample";
  }
  return finish(observation.reason, false);
}

bool SharedHeadPoseReader::publish_rendered_pair(
    const SharedRenderedEyePairPose& pair) {
  if (!ensure_open() || !valid(pair)) {
    return false;
  }
  auto& data = *static_cast<SharedLayout*>(view_);
  InterlockedIncrement64(&data.pair_epoch);
  InterlockedExchange64(&data.pair_ready_value,
                        static_cast<LONG64>(pair.ready_value));
  InterlockedExchange64(&data.pair_gameplay_generation,
                        static_cast<LONG64>(pair.gameplay_generation));
  InterlockedExchange64(&data.pair_eye0_pose_sequence,
                        static_cast<LONG64>(pair.eye_pose_sequences[0]));
  InterlockedExchange64(&data.pair_eye1_pose_sequence,
                        static_cast<LONG64>(pair.eye_pose_sequences[1]));
  data.pair_eye0_vertical_fov = pair.vertical_fov_radians[0];
  data.pair_eye1_vertical_fov = pair.vertical_fov_radians[1];
  data.pair_eye0_aspect_ratio = pair.aspect_ratios[0];
  data.pair_eye1_aspect_ratio = pair.aspect_ratios[1];
  MemoryBarrier();
  InterlockedIncrement64(&data.pair_epoch);
  return true;
}

bool SharedHeadPoseReader::publish_gameplay_generation(
    std::uint64_t generation) {
  if (!ensure_open() || generation == 0 ||
      generation > static_cast<std::uint64_t>(
                       std::numeric_limits<LONG64>::max())) {
    return false;
  }
  auto& data = *static_cast<SharedLayout*>(view_);
  InterlockedExchange64(&data.gameplay_generation,
                        static_cast<LONG64>(generation));
  return true;
}

std::uint64_t SharedHeadPoseReader::advance_eye_surface_generation() {
  if (!ensure_open()) {
    return 0;
  }
  auto& data = *static_cast<SharedLayout*>(view_);
  const auto generation =
      InterlockedIncrement64(&data.eye_surface_generation);
  return generation > 0 ? static_cast<std::uint64_t>(generation) : 0;
}

std::uint64_t SharedHeadPoseReader::advance_menu_surface_generation() {
  if (!ensure_open()) {
    return 0;
  }
  auto& data = *static_cast<SharedLayout*>(view_);
  const auto generation =
      InterlockedIncrement64(&data.menu_surface_generation);
  return generation > 0 ? static_cast<std::uint64_t>(generation) : 0;
}

}  // namespace darktidevr::core
