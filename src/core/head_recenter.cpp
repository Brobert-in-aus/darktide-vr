#include "core/head_recenter.h"

#include "core/head_tracking.h"

#include <algorithm>
#include <cmath>

namespace darktidevr::core {
namespace {

// An announced change further ahead than this is not one to wait for.
constexpr std::int64_t kMaximumRecenterDelayNs = 1'000'000'000;

// 20 degrees or 30 cm within 30 ms: about 670 degrees or 10 m per second.
constexpr float kHeadStepYawRadians = 0.349F;
constexpr float kHeadStepMetres = 0.30F;
constexpr std::int64_t kHeadStepMaximumGapNs = 30'000'000;

constexpr float kReferenceStepYawRadians = 0.0175F;
constexpr float kReferenceStepMetres = 0.02F;

}  // namespace

bool FocusRebaseTracker::observe(SessionPhase phase) {
  if (phase == SessionPhase::stopped) {
    armed_ = true;
    return false;
  }
  if (phase != SessionPhase::focused || !armed_) {
    return false;
  }
  armed_ = false;
  return true;
}

void PendingHeadRecenter::request(std::int64_t effective_time) {
  effective_time_ =
      pending_ ? std::max(effective_time_, effective_time) : effective_time;
  pending_ = true;
}

bool PendingHeadRecenter::take(std::int64_t display_time, bool head_valid) {
  if (!pending_ || !head_valid) {
    return false;
  }
  if (effective_time_ > display_time &&
      effective_time_ - display_time <= kMaximumRecenterDelayNs) {
    return false;
  }
  pending_ = false;
  effective_time_ = 0;
  return true;
}

PoseStep pose_step(math::Pose before, math::Pose after) {
  const auto dx = after.position.x - before.position.x;
  const auto dy = after.position.y - before.position.y;
  const auto dz = after.position.z - before.position.z;
  return {math::angle_between(horizon_locked_recenter_pose(before).orientation,
                              horizon_locked_recenter_pose(after).orientation),
          std::sqrt(dx * dx + dy * dy + dz * dz)};
}

bool head_step_is_discontinuous(PoseStep step, std::int64_t elapsed_ns) {
  return elapsed_ns > 0 && elapsed_ns <= kHeadStepMaximumGapNs &&
         (step.yaw_radians >= kHeadStepYawRadians ||
          step.metres >= kHeadStepMetres);
}

bool reference_space_step(PoseStep step) {
  return step.yaw_radians >= kReferenceStepYawRadians ||
         step.metres >= kReferenceStepMetres;
}

}  // namespace darktidevr::core
