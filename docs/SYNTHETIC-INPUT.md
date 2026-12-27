# Synthetic input and its lock

Test runs can drive the mod without a person: a simulated OpenXR runtime, the
viewer's `--synthetic-*` paths, and the two publisher programs in
`tests/xr_harness/`. Synthetic input may act only in the Psykhanium
(`shooting_range` or `training_grounds`), and only while this process owns the
session. In the hub, in every mission (also a local one), and while either
answer is missing, it does nothing.

## How it works

```
viewer or publisher: sample + source (synthetic | live)
  ─▶ shared memory ─▶ DLL reader: live passes; synthetic needs a permit for this one read
                        ▲ permit               │ no permit: status 4, neutral input
  Lua darktidevr_synthetic_lock: game mode + session, asked before each read
```

| Part | File |
| --- | --- |
| Source mark, zero means synthetic | `src/core/input_source.h`; field `source` in `head_pose`, `controller_state`, `menu_pointer_state` |
| Lock, closed by default, one read per permit | `src/core/synthetic_input_gate.h`; export `dtvr_permit_synthetic_input` |
| Decision and log line | `Context.synthetic_input` in `darktidevr_gameplay_context.lua`; `darktidevr_synthetic_lock.lua` |

A blocked read gives level hands with no tracking, buttons or sticks, a still
head that keeps its projection (so the run still renders), and no menu pointer.
Held actions end as they do when tracking is lost: no release edge is sent, and
a button must be let go once before it works again.

## What counts as synthetic

- Any viewer sample that does not come from the tracked OpenXR path, and every
  sample of a runtime whose name contains "simulat". The viewer prints
  `openxr.input_source=live` or `synthetic`.
- The menu pointer from the first named menu test event
  (`--enable-menu-test-controls`) to the end of that viewer session.
- A writer that does not set `source`.

The viewer never turns synthetic controllers into Windows mouse or keyboard
input, because that would go around the lock.

## Test requests without a controller sample

These ask the same lock: the one-shot shot (`request-primary-action-test.ps1`),
the pointer click of `darktidevr_menu_input_probe.flag`, the raised sights of
`darktidevr_ads_test.flag`, and the posed view of the attachment scan.

`darktidevr_gameplay_input_test.flag` and `darktidevr_controller_aim_test.flag`
only switch the adapter on or off; they create no input. Automatic Psykhanium
entry and character start call stock menu functions directly, use no synthetic
sample and are not affected.

## Log

One line when the answer or its reason changes, and none in a session that has
only live input:

```
DARKTIDEVR_SYNTHETIC_INPUT blocked reason=game_mode_hub
DARKTIDEVR_SYNTHETIC_INPUT allowed reason=shooting_range
```

Other reasons: `no_game_mode`, `game_mode_<name>`, `no_local_authority`,
`context_error`.

Tests: `synthetic_lock`, `gameplay_context`, `gameplay_input`,
`native_capture_hooks`.
