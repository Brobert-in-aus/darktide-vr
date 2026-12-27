#include "core/head_recenter.h"
#include "core/head_tracking.h"

#include <cmath>
#include <iostream>
#include <stdexcept>
#include <string>

namespace {

using namespace darktidevr::core;
using namespace darktidevr::math;

constexpr float kDegrees = 3.14159265358979323846F / 180.0F;
constexpr std::int64_t kMillisecond = 1'000'000;

void expect(bool condition, const std::string& label) {
  if (!condition) {
    throw std::runtime_error(label);
  }
}

void expect_near(float actual, float expected, float tolerance,
                 const std::string& label) {
  if (!(std::abs(actual - expected) <= tolerance)) {
    throw std::runtime_error(label + ": expected " + std::to_string(expected) +
                             ", got " + std::to_string(actual));
  }
}

Quaternion yaw(float degrees) {
  return from_axis_angle({0.0F, 1.0F, 0.0F}, degrees * kDegrees);
}

void focus_rebase() {
  FocusRebaseTracker tracker;
  // OpenXR 1, 2, 3, 4 with the headset on the desk, then 5 once it is worn.
  expect(!tracker.observe(SessionPhase::stopped), "idle rebased");
  expect(!tracker.observe(SessionPhase::stopped), "ready rebased");
  expect(!tracker.observe(SessionPhase::running), "synchronized rebased");
  expect(!tracker.observe(SessionPhase::running), "visible rebased");
  expect(tracker.observe(SessionPhase::focused), "first focus did not rebase");
  expect(!tracker.observe(SessionPhase::focused), "focus repeated a rebase");

  // A runtime overlay takes the input away and gives it back.
  for (int overlay = 0; overlay < 3; ++overlay) {
    expect(!tracker.observe(SessionPhase::running), "overlay rebased");
    expect(!tracker.observe(SessionPhase::focused),
           "closing an overlay moved the view");
  }

  // The headset is taken off: the runtime stops the session, then resumes it.
  expect(!tracker.observe(SessionPhase::running), "leaving focus rebased");
  expect(!tracker.observe(SessionPhase::stopped), "stopping rebased");
  expect(!tracker.observe(SessionPhase::running), "resuming rebased");
  expect(tracker.observe(SessionPhase::focused),
         "putting the headset back on did not rebase");
  expect(!tracker.observe(SessionPhase::running), "overlay after resume");
  expect(!tracker.observe(SessionPhase::focused),
         "overlay after resume rebased");
}

void pending_recenter() {
  PendingHeadRecenter pending;
  expect(!pending.take(100, true), "nothing was requested");

  pending.request();
  expect(!pending.take(100, false), "applied without a head pose");
  expect(pending.pending(), "a request without a head pose was lost");
  expect(pending.take(101, true), "the request was not applied");
  expect(!pending.take(102, true), "one request applied twice");

  // A change announced for later waits for its time.
  pending.request(1000 * kMillisecond);
  expect(!pending.take(990 * kMillisecond, true), "applied in the old space");
  pending.request();  // The game asks meanwhile; still one, still later.
  expect(!pending.take(999 * kMillisecond, true), "a second request hurried it");
  expect(pending.take(1000 * kMillisecond, true), "not applied when due");
  expect(!pending.take(1001 * kMillisecond, true), "both requests applied");

  // A time already past, and one too far ahead to be meant.
  pending.request(5);
  expect(pending.take(1000 * kMillisecond, true), "a past time blocked it");
  pending.request(60'000 * kMillisecond);
  expect(pending.take(1000 * kMillisecond, true), "a wild time blocked it");
}

void steps() {
  const Pose level{};
  const auto turned = pose_step({yaw(170.0F), {}}, {yaw(-170.0F), {}});
  expect_near(turned.yaw_radians, 20.0F * kDegrees, 1.0e-4F, "yaw step wraps");
  const auto nodded = pose_step(
      level, {from_axis_angle({1.0F, 0.0F, 0.0F}, 0.6F), {0.0F, 0.0F, 0.0F}});
  expect_near(nodded.yaw_radians, 0.0F, 1.0e-4F, "pitch is not a yaw step");

  // Noise and a fast head turn are not steps; a jump is, but not after a gap.
  const auto period = 14 * kMillisecond;
  expect(!head_step_is_discontinuous(
             pose_step(level, {yaw(0.05F), {0.001F, 0.0F, 0.001F}}), period),
         "tracking noise");
  expect(!head_step_is_discontinuous(pose_step(level, {yaw(8.0F), {}}), period),
         "a fast head turn");
  const auto jump = pose_step(level, {yaw(110.0F), {}});
  expect(head_step_is_discontinuous(jump, period), "a jump");
  expect(!head_step_is_discontinuous(jump, 500 * kMillisecond), "after a gap");
  expect(!head_step_is_discontinuous(jump, 0), "without time passing");
  expect(!reference_space_step(pose_step(level, {yaw(0.01F), {0.0005F, 0.0F, 0.0F}})),
         "reference noise");
  expect(reference_space_step(pose_step(level, {yaw(3.0F), {}})),
         "a turned reference");
}

// A saved calibration from 27 December 2026 (Darktide basis: x right, y
// forward), taken against a reference 110 degrees from where the user faced:
// the arms ran along the forward axis and the left hand was on the right.
void worn_reference() {
  const Pose unworn_reference{yaw(20.0F), {0.3F, 1.1F, -0.2F}};
  const Pose left_body{{}, {0.405F, -0.674F, -0.238F}};
  const Pose right_body{{}, {-0.129F, 0.819F, -0.188F}};
  const auto left = anchored_controller_pose(unworn_reference, left_body);
  const auto right = anchored_controller_pose(unworn_reference, right_body);
  expect(recentered_controller_pose(unworn_reference, left).position.x >
             recentered_controller_pose(unworn_reference, right).position.x,
         "the recorded hands were not crossed");

  // Worn, looking slightly down at the panel.
  const Pose worn_head{
      multiply(yaw(20.0F + 109.7F),
               from_axis_angle({1.0F, 0.0F, 0.0F}, -0.2F)),
      {0.32F, 1.7F, -0.18F}};
  const auto reference = horizon_locked_recenter_pose(worn_head);
  const auto new_left = recentered_controller_pose(reference, left).position;
  const auto new_right = recentered_controller_pose(reference, right).position;
  expect(new_left.x < -0.6F && new_right.x > 0.6F,
         "the rebased hands are not on their own sides");
  expect(std::abs(new_left.y - new_right.y) < 0.02F,
         "the rebased T-pose does not run across the body");
}

}  // namespace

int main() {
  try {
    focus_rebase();
    pending_recenter();
    steps();
    worn_reference();
    std::cout << "head_recenter.result=pass\n";
    return 0;
  } catch (const std::exception& error) {
    std::cerr << "head_recenter: " << error.what() << '\n';
    return 1;
  }
}
