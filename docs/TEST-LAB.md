# Test lab

One command starts Darktide with the mod, goes to a scene, waits, quits, and
leaves one folder of evidence. Nobody has to press anything.

```powershell
tools\unattended\run-darktide-session.ps1                               # shooting range, 60 s
tools\unattended\run-darktide-session.ps1 -EyeReadbackAtSeconds 10,40   # with pictures of both eyes
tools\unattended\run-darktide-session.ps1 -HubRoute                     # hub first, then the range
tools\unattended\run-darktide-session.ps1 -Scene Hub                    # public hub: poses at most, no input
```

It runs the **installed** mod, not the checkout: deploy first
([deployment](DEPLOYMENT-TRANSACTIONS.md)). `mod_build.lua_matches_checkout` in
the summary says whether the two are the same.

## Before a run

- Ask whether the user is playing. The runner refuses to start beside a running
  game, launcher or viewer; it never closes one it did not start.
- Steam runs with a signed-in user, the Windows desktop is unlocked, and the
  headset is on (`pi_server` runs). Wearing it and controllers are not needed.
- After a game or graphics driver update, use `-UseLauncher` once: the launcher
  checks the shader cache. That is the only way that needs the mouse.
- Wait 10 s after a game closed before the next start.

## What a pass means

Exit code 0, no `failure` in `artifacts\unattended\session-*\summary.json`, and:

| Field | Good value |
| --- | --- |
| `scene_reached`, `mission` | `true`, `tg_shooting_range` |
| `mod_run.psykhanium_route` / `psykhanium_fallback` | `direct` / empty; a fallback names its reason |
| `mod_run.title_continue` | `source=unattended ok=true` |
| `exited`, `exit_code`, `crash` | `true`, `0`, `false` |
| `flags_restored`, `game_left_running` | `true`, `false` |
| `log_errors.new_errors` | empty; otherwise read each one |
| `eye_readbacks[].shared_pair_complete` | `true` for each time |

A pass does not say that the picture is right. Open the `eye-*.png` files.
`performance.json` has the rates; `load_seconds` has the load steps.

## Synthetic input

Only in the private range, and the mod's lock enforces it:
[synthetic input](SYNTHETIC-INPUT.md). Never send buttons, sticks or triggers in
the hub or a mission, not even to test the lock.

## Limits

- An unworn headset gets a lower and changing frame rate from Pimax: about 10
  per second in some runs, about 50 in others. Rates from such a run say nothing
  about play. `performance.txt` calls a session "worn" by its rate alone; trust
  `headset.session_focused` in the summary instead.
- The game window takes the front once when it opens. After that the PC can be
  used: title and loading do not need the focus. In the range the picture then
  carries a red "window not focused" line, and controls pause.
- The hub is an online session with other players. Prefer the range.
- `console.log` holds session tokens and account ids. The run folders are
  ignored by Git; never copy them into a commit, an issue or a report.

## What is proven

Two live starts on 28 December 2026, game 1.14.0, controllers off, both passes:
direct route, title continued by the mod (once with another window in front),
region measurement `mode=fast` in 2.6 s, clean exit, flags restored, both eyes
complete. The range was playable 26 s after the process start (51 s in the first
start after a deployment), against 56 s through the hub before.

Only tested offline, not live yet:

- the hub route and `-Scene Hub` with this build, and with it the time the fast
  region measurement saves there (16.7 s of waiting before)
- the lock: `blocked reason=game_mode_hub` with poses, `allowed
  reason=shooting_range` with input, and a synthetic action that really happens
- closing the game at the title, before sign-in, without the old crash
- the frame timing flags (`darktidevr_present_cpu_profile.flag`,
  `darktidevr_frame_profile.flag`) on 1.14
