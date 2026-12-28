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

- An unworn headset gets about 10 frames per second from Pimax. Rates from such
  a run say nothing about play.
- The hub is an online session with other players. Prefer the range.
- `console.log` holds session tokens and account ids. The run folders are
  ignored by Git; never copy them into a commit, an issue or a report.
