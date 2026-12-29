#pragma once

#include "core/xr_math.h"

#include <cstdint>

namespace darktidevr::core {

// The parts of the OpenXR session state the head reference depends on.
enum class SessionPhase {
  // Not begun, stopping or stopped: the headset is asleep or not worn.
  stopped,
  // Running without input focus: starting up, or behind a runtime overlay.
  running,
  // The user is in the headset and the application has its input.
  focused,
};

// Decides when gaining focus must rebuild the head reference. The first valid
// head pose can come from a headset still lying on a desk, so the reference it
// gives says nothing about where the user faces. The first focus is the first
// time the headset is known to be worn, and so is the first focus after the
// runtime stopped the session. Focus lost and regained while the session keeps
// running is an overlay over a game in progress and leaves the view alone.
class FocusRebaseTracker {
 public:
  // Returns true when this phase calls for a new head reference.
  bool observe(SessionPhase phase);

 private:
  bool armed_{true};
};

// Holds a recentre request until it can be applied: until there is a valid head
// pose, and until a reference-space change the runtime announced for a later
// time has taken effect. Applied earlier, the reference would be built in the
// old space, which then moves under it.
class PendingHeadRecenter {
 public:
  // `effective_time` is an XrTime in nanoseconds, 0 for at once. Of several
  // outstanding requests the latest time counts.
  void request(std::int64_t effective_time = 0);
  // True once per request, at the first usable head pose.
  bool take(std::int64_t display_time, bool head_valid);
  bool pending() const { return pending_; }

 private:
  bool pending_{};
  std::int64_t effective_time_{};
};

// How far a pose moved between two samples.
struct PoseStep {
  float yaw_radians{};
  float metres{};
};
PoseStep pose_step(math::Pose before, math::Pose after);

// Whether the head's step between two located samples is too large for a head to
// have made. DIAGNOSTIC ONLY: a runtime recentre without an event looks like
// this, but so do recovered tracking and a base-station correction, so it must
// never move the view.
bool head_step_is_discontinuous(PoseStep step, std::int64_t elapsed_ns);

// Whether two reference spaces moved against each other. Their relation is
// constant, so anything beyond float noise is the runtime moving one of them.
// DIAGNOSTIC ONLY: it does not say which of the two moved.
bool reference_space_step(PoseStep step);

}  // namespace darktidevr::core
