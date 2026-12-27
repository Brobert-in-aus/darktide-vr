# Decode the installed engine's packed shaders

The shader-library groups have a second Oodle compression layer. Earlier scans
correctly rejected their embedded `DXBC` markers as invalid standalone
containers; decoding the enclosing records now exposes valid containers.
This enables offline inspection of the engine's lighting and motion code.

## Observed format and tool

`tools/renderer_probe/decode-packed-shader-groups.py` recognizes this observed
envelope in already-extracted groups:

```text
u32 compressed_length
Oodle block beginning 8c 06, exactly compressed_length bytes
u32 tag = 5
u32 decoded_length
```

The tool bounds both lengths, caps each decoded record at 16 MiB, verifies the
explicitly supplied Oodle DLL hash before loading it, enables the decoder's
fuzz-safe mode, and requires an exact output size plus a complete bounds-checked
DXBC container. It writes a new output directory with source hashes, record
offsets and content-addressed containers. Decoder failure rejects the operation;
it is not silently treated as an absent shader.

Only this envelope is recognized. The tool does not claim to decode the entire
group format, resolve individual shader permutations or provide a repacker.
Game assets and extracted shaders must remain outside Git.

## Installed-asset result, 10 September

Fresh extraction of the renderer bundle produced 44 groups, 17,972,979 bytes.
There were 1,904 matching records and 891 unique decoded containers. Every
container passed the existing structural bounds checker and Microsoft's DXC
`-dumpbin` successfully read all 891. Four isolated decoder tests cover envelope
bounds, truncated input, unknown tags, invalid decoded chunks, wrong output
lengths and propagated decompression failures.

All 44 group name hashes match the 44 `shader_libraries` paths in the freshly
verified renderer configuration using the extractor's MurmurHash64A algorithm.
This identifies libraries, not individual entry-point names or live PSO use.
The clustered-shading library contains 18 unique decoded programs.

Oodle DLL SHA-256 used:
`8595A4795F1E0C7F548598F3E2AA528B6BE5456C6D934C665182EAECB04156C0`.
The library is the installed game's `binaries/oo2core_9_win64.dll`.
DXC is Windows SDK `10.0.26100.0/x64/dxc.exe`.

Run the decoder with extracted input/output directories and explicit `--oodle`
and `--oodle-sha256` arguments. Run its isolated tests with
`python tests/tooling/test-packed-shader-groups.py`. No game or headset is needed.

## First performance lead and boundary

The config clears a 4,194,304-element `cluster_linked_list`. In decoded program
`cf61cfd5723e79e213ff5f53c4d97f844f5e5e0b394f941ddac8d1dcb0def36e`,
the writer allocates from a counter, exchanges a cluster head masked to 22 bits,
and writes a packed previous-node index plus light index. The consumer
`57eaa35da0d7264e8e7d084a755223b7d5e3fe8d1b1dc74eb52061efd6894984`
checks the head sentinel and follows packed links in bounded groups.

This makes redundant list clearing a concrete investigation, not an accepted
optimisation. The inspected writer masks the published index but addresses its
store with the unmasked allocation index. Capacity overflow, other writers,
resource aliases and dispatch ordering must be resolved before concluding that
all reachable nodes are freshly written. Removing the clear could change
overflow behavior even if ordinary frames appear correct. No clear, shader or
engine setting was changed, and no performance gain is claimed.

The subsequent [initialization contract](CLUSTER-LIST-INITIALIZATION-CONTRACT.md)
identifies both normal-list writers and verifies fresh-prefix behavior on the
GPU, including overflow, with poisoned prior contents. The isolated clear costs
about 11–12 microseconds; live resource aliases and ordering remain unverified.

Ignored evidence under `artifacts/unattended`: `engine-shader-groups-20260910`,
`decoded-engine-shaders-20260910/manifest.json`,
`engine-shader-library-names-20260910.json`, and
`engine-shader-disassembly-20260910`. This is offline development only.

## Clustered-light raster pair in 1.14 (27 December)

The clustered-light visibility fix matches shaders by hash, so a recompiled
shader turns it off silently: the log keeps `draws=0`, while Lua still widens
the frustum. The 1.14 library (bundle `209fb8c3c0a8c3a4`, group
`a97274a79c7b258b`, 841 unique containers in the bundle) shows:

| Role | Hash (the mod's 64-bit FNV) | 1.14 |
| --- | --- | --- |
| Grid CS | `356241c9944b66e7` | unchanged |
| List writer CS | `68d5ef81edcce164` | unchanged |
| Raster VS | `5c6cd369626f261a` | unchanged |
| Raster PS | `be559cb63c32aa02` | gone; now `85789bcdb5887d7d` |

The new pixel shader is stored directly after that vertex shader and is the only
other program that reads the 84-byte `c0`. Reflection puts `cluster_cb` at `b0`
and `c0` at `b1`, with `aspect` at 68 and `fov` at 72, and the code builds its
ray from `tan(fov / 2)`. The containers carry no root signature, so the fix finds
both `c0` root parameters by register in the live one and patches nothing if
either is missing (`root_missing` counts it).

After a future update, set `darktidevr_cluster_trace.flag`: every pixel shader
paired with the raster vertex shader is written to
`%TEMP%\darktidevr-cluster-shaders` and logged as `CLUSTER_RASTER_PSO`, with
`known=0` for one the fix does not recognise.

### Live result, 28 December: the hooks lose the command lists

The pair and its root layout were confirmed in the hub (roots 0 and 2), but only
10 draws were ever corrected: each command list was seen for its first recording
and never again. The game ships Agility SDK 1.619.6. With that `D3D12Core.dll`,
an offline probe shows a list's vtable is replaced at its first `Reset`: slots
12-14, 20-25 and 29-45 (draws, dispatch, viewports, `SetPipelineState`, root
arguments) then point into `nvwgf2umx.dll`. The system `D3D12Core` 26100.10068
does not do this. `install_hooks` takes its addresses from a list that was never
reset, so every hook on those slots is bypassed, not only this fix.

Lua now widens only while `dtvr_cluster_light_visibility_fix_covered` reports a
corrected pass for each eye requested. On 1.14 that stays false and the log shows
`cluster_light_widening=false`. The cost is the defect the fix was for: a light
whose volume lies outside one eye's cone but inside the other's can be missing
in one eye.
