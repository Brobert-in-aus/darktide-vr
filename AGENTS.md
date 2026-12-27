# Project working agreements

Darktide VR makes Warhammer 40,000: Darktide playable in VR: a Lua mod and a
native D3D12 DLL render both eyes inside the game, and a separate OpenXR viewer
sends them to the headset. This is our fork of `Brobert-in-aus/darktide-vr`.

## Where to go

| Task | Read |
| --- | --- |
| Understand the system, or find where to change something (controls, turning, HUD, aim, one eye looks wrong) | [architecture map](docs/ARCHITECTURE.md) |
| Prove a change is safe | below: Build and test, then Lua and visual acceptance |
| Start a live headset session | Live XR readiness below; on VDXR with a Quest also [live XR on Quest](docs/LIVE-XR-QUEST.md) |
| Run the game unattended (hub or shooting range), one folder of evidence per run | header of [the runner](tools/unattended/run-darktide-session.ps1) |
| Deploy to the game, roll back | [deployment transactions](docs/DEPLOYMENT-TRANSACTIONS.md) |
| Find older notes and contracts | [documentation index](docs/README.md) |

## Build and test

Windows x64. In a Claude Code shell, unset `NoDefaultCurrentDirectoryInExePath`
first, or the LuaJIT build fails. Skip `capstone`/`pefile` and one suite is
silently left out.

```powershell
tools/lua/build-luajit.ps1
tools/dependencies/get-dxc-runtime.ps1
python -m venv build/venv
build/venv/Scripts/python.exe -m pip install -r tools/stereo/requirements-analysis.txt capstone pefile
cmake --preset windows-vs2022 -DDARKTIDEVR_ENABLE_HEADSET_TESTS=OFF "-DPython3_EXECUTABLE=$PWD/build/venv/Scripts/python.exe"
cmake --build --preset windows-vs2022-release
ctest --test-dir build/windows-vs2022 -C Release -j 12
```

## Ownership and validation

- Use one branch or worktree per task that changes files. Read-only reviews may
  use the existing checkout. Never let two agents edit one working tree concurrently.
- `main` mirrors upstream, untouched. Our work goes on `dev`. A fix meant for
  upstream gets its own branch from `main`.
- Commit or stash before moving work between machines; use the pull request as
  the cross-device handoff. See [infrastructure](docs/PROJECT-INFRASTRUCTURE.md)
  for workstation responsibilities and access procedures.
- This project builds and runs on Windows x64. Record validation commands,
  results, and any required live checks in the handoff or pull request.
- Keep credentials, generated output, and machine-specific agent state out of Git.

## Live XR readiness

- Offline editing, documentation, builds, and isolated tests do not require a
  headset. Before deployment, Darktide interaction, or unattended XR work, run
  `tools/unattended/invoke-unattended-preflight.ps1` in its default Ready mode.
- Readiness depends on which OpenXR runtime the machine is registered against,
  and the preflight decides that from the active manifest rather than from what
  is installed. **SteamVR**
  (`steamxr_win64.json`, which is the Steam Frame path) requires the Steam
  manifest and a live `vrserver`; there is no Streamer, no ADB and no proximity
  override on that path, so the transport, the override and the power dump are
  skipped and the bounded XR smoke is what proves a headset is really there and
  rendering. **Pimax** (`PiOpenXR_64.json`) requires its manifest and a live
  `pi_server`, skips the same Quest steps, and relies on the same smoke. Any
  other runtime is refused. Do not commit device identifiers.
  VDXR requirements: [live XR on Quest](docs/LIVE-XR-QUEST.md).
- Recheck readiness after a disconnect, runtime/streamer change, headset sleep,
  or before a new unattended session. An unchanged live session need not repeat
  the smoke test before every edit or sync.
- Use `-Mode Inventory` for observation during an existing session; it does not
  certify readiness.

## Lua and visual acceptance

- Compile every Lua chunk with the pinned LuaJIT gate:
  `tools/stereo/test-darktide-lua-source.ps1`. Build its validator first with
  `tools/lua/build-luajit.ps1`. Sync, launch, and preflight must retain this gate.
- LuaJIT permits at most 200 simultaneously active locals. Prefer modules and
  existing state tables; compiler validation is authoritative, not indentation.
- Initialize state tables before using their members. After deploying Lua changes,
  verify fresh stereo initialization messages and nonzero harness `shared_ready`.
  An OpenXR session alone can be flat fallback after a mod-load failure.
- Prefer the user's worn, real-tracking check for hand alignment and visual
  acceptance. Ask for a specific observation before synthetic visual experiments.
  Automated tracking/rendering counters do not establish worn visual acceptance.
- Arm automated Psykhanium entry with `start-darktide-vr.ps1 -EnterPsykhanium`
  while Darktide is closed. Arming after a populated hub loads risks the known
  base-game remote-husk teardown race.
