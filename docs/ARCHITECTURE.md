# Architecture map: how the mod fits together and where to change it

Orientation only: **source wins over this page**; fix the page when they differ.
Paths are from the repository root. `…/mod/` means
`mods/darktidevr/scripts/mods/darktidevr/`. Line numbers are approximate.

## Processes and data

```
 Darktide.exe  (renders and shades both eyes)          darktidevr-xr-harness.exe  (the viewer)
 ┌──────────────────────────────────────┐              ┌────────────────────────────┐
 │ binaries/d3d12.dll  proxy            │              │ src/xr/main.cpp            │
 │   └ loads darktidevr_native_capture  │── starts ───▶│ OpenXR session, controllers│──▶ runtime ──▶ headset
 │      hooks D3D12 / DXGI / Streamline │              │ copies images, submits     │
 │         ▲ LuaJIT FFI (dtvr_*)        │              └────────────────────────────┘
 │ Lua mod darktidevr (Darktide Mod     │◀── head pose, controllers, menu pointer ──┘
 │   Framework): cameras, input, HUD    │─── aim, presentation + frame state, eye textures + fences ──▶
 └──────────────────────────────────────┘
```

| Piece | Where |
| --- | --- |
| d3d12 proxy | `src/producer/d3d12_bootstrap.cpp` (loads the DLL, :248) |
| Native DLL, ~175 `dtvr_*` exports | `src/producer/native_capture.cpp` (18k lines) |
| Lua to DLL | `ffi.cdef` `…/mod/darktidevr.lua:695`, `ffi.load` :937 |
| Viewer launch | `src/producer/viewer_process.cpp`, asked for by `…/mod/darktidevr_viewer.lua` |
| Viewer (target `darktidevr-xr-harness`) | `src/xr/`; also captures the game window for menus |
| Shared math, policy, transports | `src/core/` |
| Eye textures and fences | `src/bridge/shared_eye_surfaces.*` |

Transports are named shared memory `Local\DarktideVR-<name>-v<N>`, one pair of
`src/core/shared_*.{h,cpp}` files each. **A format change bumps the suffix and
rebuilds both DLL and viewer.**

| Direction | Transports |
| --- | --- |
| viewer writes, game reads | `head_pose`, `controller_state`, `menu_pointer_state` |
| game writes, viewer reads | `gameplay_aim_state`, `presentation_state`, `generated_frame_state`, eye textures |

## One frame

```
viewer: head pose ─▶ Lua update_stereo: place two cameras (±half IPD, per-eye projection)
  ─▶ ScriptWorld.render hook:  eye 0 (left): full stock render ─▶ DLL captures
                               eye 1 (right): Application.render_world on the same prepared frame ─▶ DLL captures
  ─▶ shared textures + fence ─▶ viewer copies into OpenXR swapchains ─▶ xrEndFrame
```

- Camera placement: `update_stereo` `…/mod/darktidevr.lua:5381`, eye offsets
  :5617; hooked from `CameraManager._update_camera` :14092. Projection:
  `…/mod/darktidevr_projection_math.lua` and `apply_runtime_recentered_projection` :4227.
- Both eye renders: `ScriptWorld.render` hook :15024 to :15230. The world is
  drawn twice; the right eye takes a shorter path by default
  (`render_eye_from_prepared_frame` :3940).

### Consequence: foveation belongs in the producer DLL

Darktide's own command lists do the expensive shading; the viewer only copies
finished images (`docs/FOVEATED-RENDERING.md:39`). The repo's reasoning: the
rate must be D3D12 variable rate shading set by the producer DLL. Today the
pattern code (`src/core/foveation*.h`) and a census
(`src/producer/foveation_census.h`, flag value `census`) exist, and **no shading
rate is applied**. By the same reasoning (not a test result), tools that attach
to the OpenXR app (runtime foveation, OpenXR Toolkit, Pimax fixed foveation)
would act on the viewer's cheap copy, not on the game's shading.

### One eye looks wrong

Check in this order; each probe is a flag file written by a `tools/stereo/` script
(their default game folder is on `D:`, so pass `-GameModDirectory`).

| Suspect | How to split it |
| --- | --- |
| Right eye's short render path | `set-full-second-eye-probe.ps1` |
| Follows render order, not the eye | `set-reverse-eye-order-probe.ps1` |
| Camera offset, orientation, culling | `set-coincident-eye-probe.ps1`; `docs/STEREO-CAMERA-COHERENCE.md` (the 14 degree viewport difference is expected recentring) |
| Per-eye effects: billboards, particles, shadows, world markers, DLSS history | `docs/BILLBOARD-INVESTIGATION-2026-09-08.md`, `docs/STEREO-SHADOW-REUSE-CONTRACT.md`, `…/mod/darktidevr_marker_world.lua` |

## Lua modules, by what you want to change

`…/mod/darktidevr.lua` (17k lines) is the entry: FFI, cameras, render hooks and
all wiring. Names below drop the `darktidevr_` prefix and `.lua`.

A feature module normally returns a table with `install(mod, ...)`, wired as
`presentation.<name>`; state hangs on `presentation` because LuaJIT allows 200
active locals per chunk. `turning` is the smallest complete example: settings in
`Turning.widgets()` (used at `darktidevr_data.lua:360`), text in
`darktidevr_localization.lua`, test `tests/tooling/test-turning.lua`.

| Area | Modules |
| --- | --- |
| Options and text | `data` options menu; `localization` strings; `options_layout` menu height |
| Startup and session | `native_startup` flag files; `viewer` viewer process; `session_control` scripted quit; `region_ping` shorter region latency check before the hub; `unattended_entry` one-shot range request (hub or direct route) and title continue for unattended starts; `visual_settings` disables blur, DoF, lens effects; `gameplay_context` where VR input and aim are allowed; `synthetic_lock` keeps test input in a private range |
| Cameras and render | `projection_math` eye projections; `eye_targets` opt-in per-eye outputs; `frame_profile` Lua cost per section; `render_world_census` opt-in world counts |
| HUD and world markers | `hud_panel` floating HUD; `marker_world` markers on world planes; `marker_atlas` offscreen marker cells; `marker_gui` per-marker GUI; `marker_metrics` opt-in geometry log; `marker_plane` marker plane geometry; `crosshair_feedback` charge and hit pieces |
| Diegetic displays | `hand_overlay` see-through panels at the hands; `ammo_readout` ammo by the gun; `wrist_display` health bars; `holster_counts` holster labels; `teammate_status` over teammates; `weapon_charge_display` charge bars at weapon; `scanner_holo` auspex hologram placement |
| Menus | `menu_input` XR into stock menus; `menu_widgets` pointer hit state; `menu_prompts` button labels; `gameplay_ui_input` UI actions in play; `calibration_view`, `calibration_view_definitions` calibration screen |
| Controls and movement | `controller_bindings` button to action; `controller_prompts` in-game button hints; `turning` stick turning; `view_recenter` recentre gesture and heading; `roomscale` collider follows the player; `keyboard_mouse` KB+M in VR; `spectator_input` camera input while dead |
| Aim and weapons | `controller_aim` hand-directed aim and reticle; `online_rules` aim sent as stock input; `online_reticle` firing centre preview; `gun_aim` gun placement; `gun_sights` sights zeroed on reticle; `sight_ads` sight-to-eye ADS; `two_hand_support` off-hand grip; `two_hand_pose` its geometry; `weapon_stabilization` tremor damping; `weapon_assist` light aim assist; `grenade_aim` throw preview; `combat_direction` block follows support hand; `projectile_visual` staff spawn particle; `weapon_sound` sound node; `weapon_hand_roles` dominant/support; `weapon_parked_parts` hides stray reload props |
| Holsters and gestures | `holsters` body zones; `forearm_holsters` arm zones; `reach_interact` grip to interact; `item_radial` item picker; `weapon_inspect` inspect at face; `tag_gesture` off-hand tag ray; `comms_gesture` hand-to-mouth talk; `skull_throw` servo skull grab; `haptics` vibration catalogue |
| Communication | `communication_input` owns the wheel, using `communication_context`, `communication_gesture`, `communication_navigation`, `communication_wheel`; `push_to_talk`, `push_to_talk_input` |
| Body and calibration | `body_proxy` hands, gloves, swing animation; `body_mirror` drawn full body; `body_frame` neck and shoulder estimate; `body_gait` legs; `arm_length` arm sizes; `calibration` height and arms |
| Melee (diagnostic, deals no damage) | `melee_preview`, `melee_preview_display` swing guide; `melee_live_probe` range probe, using `melee_probe`, `melee_simulation`, `melee_sweep_plan`, `melee_diagnostics`, `melee_volume`, `melee_timing`, `melee_hit_zone`, `melee_contacts`; `melee_contact_policy` future policy |
| Widget capture (not loaded by the mod) | `widget_capture`, `widget_capture_session`, `widget_capture_state`, `widget_display`, `widget_quad`, `widget_scenegraph`, `widget_surface` |
| Developer scans and evidence | `arm_census`, `attachment_scan`, `rig_scan`, `pose_trace`, `ranged_evidence`, `hit_evidence` |

## Change X: open Y, mind Z, prove with T

T names are CTest tests: `ctest --test-dir build/windows-vs2022 -C Release -R <regex>`.
Any Lua change also needs `lua_source_compile`, `lua_source_invariants`,
`lua_use_before_local` and `dmf_unique_hooks`.

| Change | Open | Also affects | Test |
| --- | --- | --- | --- |
| Turning or a turning comfort option | `…/mod/darktidevr_turning.lua`, `_data.lua`, `_localization.lua`; call site `darktidevr.lua:6505` | right-stick shortcuts in `controller_bindings` | `turning`, `options_data` |
| Recentring, when the head reference is rebuilt | `src/core/head_recenter.*`, `update_tracking` and `poll_session_events` in `src/xr/main.cpp`; `…/mod/darktidevr_view_recenter.lua`, generation change in `apply_head_tracking` | scene anchor, body follow offset, flat panel anchor, calibration | `head_recenter`, `view_recenter`, `calibration_view`, `keyboard_mouse` |
| New option or feature module | `_data.lua`, `_localization.lua`, `presentation.<name>` wiring | 200-local limit | `options_data`, `options_layout` |
| Controller buttons (Touch, Index, Steam Frame) | profiles `src/xr/main.cpp:5928-6140`; bits `src/core/gameplay_input.*`; actions `…/mod/darktidevr_controller_bindings.lua` | on-screen hints, menu prompts | `interaction_profiles`, `gameplay_input`, `controller_bindings`, `controller_prompts` |
| Haptics | `…/mod/darktidevr_haptics.lua`; `dtvr_request_haptic_v1`; viewer | presentation packet | `haptics`, `haptics_sample` |
| Camera, projection, eye placement | `update_stereo`, `_projection_math.lua` | viewer's submitted field of view, reticle, HUD width | `projection_math`, `tracked_eye_anchor`, `eye_anchor_offset`, `stereo_camera_coherence` |
| Eye render passes | `darktidevr.lua:3940`, `:15024` | frame cost, DLSS history | Lua gates, then a worn check |
| Shared-memory format | `src/core/shared_*` | suffix, DLL and viewer rebuild | `*_transport`, `shared_head_pose`, `shared_eye_surfaces` |
| Synthetic (test) input, a new reader of head, hands or menu pointer | [SYNTHETIC-INPUT.md](SYNTHETIC-INPUT.md); read through `presentation.synthetic_lock` | every automated run | `synthetic_lock`, `gameplay_context`, `native_capture_hooks` |
| New `dtvr_*` export | `native_capture.cpp`, `ffi.cdef` in `darktidevr.lua` | DLL and mod deploy together | `native_capture_hooks`, `lua_source_compile` |
| Aim and weapons | `_controller_aim.lua`, `_gun_aim.lua`, `_gun_sights.lua`, `_online_rules.lua` | server authority (below) | `ranged_aim`, `gun_aim`, `gun_sights`, `online_rules`, `online_reticle` |
| HUD, markers, hand displays | `_hud_panel.lua`, `_marker_world.lua`, `_marker_atlas.lua`, `_hand_overlay.lua` | both eyes must agree | `hud_panel`, `hud_options`, `marker_world`, `marker_atlas`, `hand_overlay` |
| Menus | `_menu_input.lua`, `_menu_widgets.lua`, `src/xr/menu_input_injector.*` | pointer transport | `menu_input`, `menu_widgets`, `menu_prompts`, `menu_input_injector` |
| Holsters | `_holsters.lua`, `_forearm_holsters.lua` | grip bindings, haptics | `holsters`, `forearm_holsters`, `holster_counts` |
| Body and calibration | `_body_mirror.lua`, `_body_proxy.lua`, `_calibration.lua` | hand placement, holster zones | `body_mirror`, `body_hand_rig`, `body_frame`, `body_gait`, `arm_length` |
| Viewer session and submission | `src/xr/main.cpp` | every headset | `xr_harness_help`, `xr_disabled_contract`, `delivery_cadence` |
| Accepted OpenXR runtimes | `tools/unattended/xr-readiness.ps1` | preflight, `AGENTS.md` | `validate-xr-readiness`, `preflight_device_inventory` |
| Deployment | `tools/stereo/sync-darktide-vr-dev.ps1` | installed game folder | `deployment_sync`, `installed_lua_gates` |
| Darktide update | `tools/stereo/set-skinner-assert-patch.ps1`, `native_capture.cpp:14008`; `tools/lua/check-game-surface.py` | see below | `skinner_patch_discovery`, `game_surface` |

## Constraints that bite

- **Game build.** The patch tool changes two bytes of `Darktide.exe`, finding
  the sites by code pattern plus assertion line numbers
  (`tools/stereo/set-skinner-assert-patch.ps1:135`; the 1.14.0 lines are on our
  fork only). The DLL finds one upload-flush function by a 34-byte signature
  (`src/producer/native_capture.cpp:14008`).
- **Game scripts.** An update renames Lua files, classes and methods the mod
  requires or hooks; an error in the main chunk stops everything after it, the
  viewer included. `python tools/lua/check-game-surface.py --game-source <tree>
  --baseline <older tree>` checks every one against decompiled source and lists
  hooked methods that changed. CTest `game_surface` runs it when
  `DARKTIDE_GAME_SOURCE` is set and is skipped otherwise.
- **Driver.** The generated-frame path runs only with `_nvngx.dll` 32.0.16.1088
  (driver 610.88): `verified_runtime`, `src/producer/ngx_output_probe.cpp:535`.
- **Mission servers own damage and shot results.** Client-side poses do not move
  them: `docs/MISSION-AUTHORITY-AUDIT.md`.
- **Controllers.** The viewer suggests Touch, Index and Steam Frame profiles
  (`src/xr/main.cpp:5928-6140`; Index menu is left trackpad force, :6105).
  `docs/USER-GUIDE.md` still says other controllers get select and menu only;
  the code contradicts it.
- **Parallel displays only.** The game renders both eyes from one head
  orientation, taken from the left eye, so a runtime that reports canted views
  makes the right eye wrong. The XR smoke prints `openxr.view_geometry
  cant_deg=`; it must be 0. Pimax Dream Air measured 0 on 27 December 2026,
  with "Parallel projection is enabled" in Pimax's own client log.
