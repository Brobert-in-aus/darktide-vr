# Live XR on Quest (VDXR)

Open this before a live session when the active OpenXR runtime is VDXR (a Quest
over Virtual Desktop). The runtime-neutral live rules are in
[AGENTS.md](../AGENTS.md) and apply too.

- **VDXR** requires Virtual Desktop Streamer, exactly one
  authorized Quest, and a renderable OpenXR session.
- Apply `tools/quest/set-proximity-override.ps1 -Action Disable`, then `-Action
  Status` at the start of a live development session. This is a Quest
  procedure and does not apply to a Steam Frame; whatever keeps a Frame awake
  for unattended work has not been found yet. The preflight also applies
  the override and checks power state. Restore automation when development ends.
- VD suspension during Quest passthrough is recoverable: resume streaming and
  retry. Do not restart VD solely because of suspension.
