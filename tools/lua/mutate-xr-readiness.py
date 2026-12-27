"""Does validate-xr-readiness.ps1 catch a readiness gate that lets a run start?

The gate hard-required a VirtualDesktop.Streamer, the VDXR manifest and an ADB
read of Quest power. On a Steam Frame every one of those throws: no Streamer,
`steamxr_win64.json` as the active runtime, and no ADB at all. Splitting the
gate by runtime profile is what makes a Frame session possible -- and a split
that leaks in either direction is worse than no split, because a run that
starts without its headset ready burns a launch and, historically here, risks
a bugcheck during the level load.

Run it after changing either the gate or its test:

    python tools/lua/mutate-xr-readiness.py

Every mutation must be CAUGHT and every legitimate edit ALLOWED. The control
runs unmutated and must PASS. Not in ctest: the mutations anchor on exact
source text.
"""
import io
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
GATE = os.path.join(ROOT, 'tools', 'unattended', 'xr-readiness.ps1')
TEST = os.path.join(ROOT, 'tests', 'tooling', 'validate-xr-readiness.ps1')

MUTATIONS = [
    ('a stale flag is waved through because one expected flag was named',
     '        @($Present) |\n'
     '            Where-Object { $_ } |\n'
     '            Where-Object { $permitted -notcontains $_.Trim().ToLowerInvariant() })',
     '        @($Present) |\n'
     '            Where-Object { $_ } |\n'
     '            Where-Object { $Expected.Count -eq 0 -and'
     ' $permitted -notcontains $_.Trim().ToLowerInvariant() })'),

    ('the flag comparison becomes case sensitive, so a renamed flag slips past',
     '$permitted -notcontains $_.Trim().ToLowerInvariant()',
     '$permitted -cnotcontains $_.Trim()'),

    ('every flag is treated as persistent',
     '''    if ($stale.Count -gt 0) {''',
     '''    if ($false) {'''),

    ('SteamVR is waved through without checking that vrserver is alive',
     "        if ($SteamVrServerCount -lt 1) {\n"
     "            throw ('SteamVR is the active OpenXR runtime but vrserver is not ' +\n"
     "                   'running. Start SteamVR with the headset connected.')\n"
     "        }\n"
     "        return",
     "        return"),

    ('Pimax is waved through without checking that pi_server is alive',
     "        if ($PimaxServerCount -lt 1) {\n"
     "            throw ('Pimax is the active OpenXR runtime but pi_server is not ' +\n"
     "                   'running. Start the Pimax software with the headset connected.')\n"
     "        }\n"
     "        return",
     "        return"),

    ('a running SteamVR excuses a stopped Pimax service',
     '        if ($PimaxServerCount -lt 1) {',
     '        if ($PimaxServerCount -lt 1 -and $SteamVrServerCount -lt 1) {'),

    ('Pimax is held to the Virtual Desktop checks',
     "        'piopenxr_64.json' { return 'Pimax' }",
     "        'piopenxr_64.json' { return 'VDXR' }"),

    ('an unknown runtime is treated as Virtual Desktop',
     "        default { return 'unsupported' }",
     "        default { return 'VDXR' }"),

    ('the manifest is no longer required to exist',
     '    if (-not (Test-Path -LiteralPath $Runtime -PathType Leaf)) {\n'
     '        throw "The active OpenXR runtime manifest does not exist: $Runtime"\n'
     '    }',
     ''),

    ('the Streamer check is lost from the Virtual Desktop path',
     "    if ($StreamerCount -lt 1) { throw 'Virtual Desktop Streamer is not running.' }",
     ''),

    ('the Quest power check is lost from the Virtual Desktop path',
     "    $power = $PowerLines -join \"`n\"",
     "    $power = 'mWakefulness=Awake mHoldingDisplaySuspendBlocker=true'"),

    ('the SteamVR branch also demands a Streamer, which no Frame has',
     "    if ($runtimeProfile -eq 'SteamVR') {",
     "    if ($runtimeProfile -eq 'SteamVR' -and $StreamerCount -ge 1) {"),

    ('the runtime name is matched case-sensitively, which the loader is not',
     '    switch ((Split-Path $Runtime -Leaf).ToLowerInvariant()) {',
     '    switch -CaseSensitive ((Split-Path $Runtime -Leaf)) {'),

    ('an empty runtime reads as Virtual Desktop rather than as nothing',
     "    if (-not $Runtime) { return 'none' }",
     "    if (-not $Runtime) { return 'VDXR' }"),
    # ---- The Quest controller radio heartbeat (18 September 2026) ----------
    # The check exists because the headset announced this fault eighteen
    # minutes before the session became unplayable and nobody was reading it.
    # A mutation that costs those eighteen minutes costs the whole check.
    ('the early warning is demoted, so it arrives with the symptom instead of before it',
     "    if ($registerFailures -gt 0) {\n        $state = 'bad'",
     "    if ($registerFailures -gt 0) {\n        $state = 'degrading'"),

    ('the register failures stop being counted at all',
     "        $_ -match 'Register read failed' -or $_ -match 'Failed to get or set pulsar value' }).Count",
     "        $false }).Count"),

    # The signal-strength test is what keeps this from firing every time the
    # headset is put down. Without it the check cries wolf and gets ignored,
    # which is the same as not having it.
    ('the signal-strength test goes, so a controller on a desk reads as a fault',
     '        if ($rssi -lt $script:ControllerLinkStrongRssiDbm) { continue }',
     '        if ($false) { continue }'),

    ('the signal-strength test is inverted, so only distant controllers are judged',
     '        if ($rssi -lt $script:ControllerLinkStrongRssiDbm) { continue }',
     '        if ($rssi -gt $script:ControllerLinkStrongRssiDbm) { continue }'),

    ('loss is taken against received rather than total, understating every reading',
     '        $loss = [math]::Round(100.0 * $missed / $total)',
     '        $loss = [math]::Round(100.0 * $missed / $received)'),

    ('only the last disconnect is kept, so the worst reading is lost',
     '        if ($loss -gt $worstLoss) { $worstLoss = $loss; $worstRssi = $rssi }',
     '        $worstLoss = $loss; $worstRssi = $rssi'),

    ('a phantom radio timeout stops being a fault',
     "    if ($lostRequests -gt 0) {\n        $state = 'bad'",
     "    if ($lostRequests -gt 0) {\n        $state = 'healthy'"),

    ('a slow enumeration is promoted to bad, so Ready refuses runs over load',
     "    if ($slowEnumerations -gt 0) {\n        $state = 'degrading'",
     "    if ($slowEnumerations -gt 0) {\n        $state = 'bad'"),

    ('Ready stops refusing, so a worn session starts on a wedged radio',
     "    if ($Health.State -eq 'bad' -and $Mode -eq 'Ready' -and -not $AllowDegradedLink) {",
     "    if ($false) {"),

    ('every mode refuses, so a desk measurement is blocked by the headset',
     "    if ($Health.State -eq 'bad' -and $Mode -eq 'Ready' -and -not $AllowDegradedLink) {",
     "    if ($Health.State -ne 'healthy') {"),

    ('the message stops saying what it is NOT, which is where three wrong answers went',
     "        'This is the headset, not the controllers and not their batteries: ' +",
     "        'Something is wrong with the controller link: ' +"),

    ('an empty sample divides by zero instead of being skipped',
     '        if ($total -le 0) { continue }',
     '        if ($false) { continue }'),
]

LEGITIMATE = [
    # The thresholds are judgement, sized from one rig's numbers -- 0-2% loss
    # healthy, 24-66% broken. A later rig re-sizes them and must not have to
    # argue with the harness about it.
    ('the loss threshold is re-tuned',
     '$script:ControllerLinkBadLossPercent = 20',
     '$script:ControllerLinkBadLossPercent = 15'),
    ('the strong-signal line is re-tuned',
     '$script:ControllerLinkStrongRssiDbm = -50',
     '$script:ControllerLinkStrongRssiDbm = -60'),
    ('the two profile branches are written the other way round', [
        ("    if ($runtimeProfile -eq 'SteamVR') {\n"
         "        if ($SteamVrServerCount -lt 1) {\n"
         "            throw ('SteamVR is the active OpenXR runtime but vrserver is not ' +\n"
         "                   'running. Start SteamVR with the headset connected.')\n"
         "        }\n"
         "        return\n"
         "    }\n"
         "    if ($StreamerCount -lt 1) { throw 'Virtual Desktop Streamer is not running.' }",
         "    if ($runtimeProfile -ne 'VDXR') {\n"
         "        if ($SteamVrServerCount -lt 1) {\n"
         "            throw ('SteamVR is the active OpenXR runtime but vrserver is not ' +\n"
         "                   'running. Start SteamVR with the headset connected.')\n"
         "        }\n"
         "        return\n"
         "    }\n"
         "    if ($StreamerCount -lt 1) { throw 'Virtual Desktop Streamer is not running.' }"),
     ]),
    ('the profile names are returned from a table instead of a switch', [
        ("    switch ((Split-Path $Runtime -Leaf).ToLowerInvariant()) {\n"
         "        'virtualdesktop-openxr.json' { return 'VDXR' }\n"
         "        'steamxr_win64.json' { return 'SteamVR' }\n"
         "        'piopenxr_64.json' { return 'Pimax' }\n"
         "        default { return 'unsupported' }\n"
         "    }",
         "    $known = @{ 'virtualdesktop-openxr.json' = 'VDXR'\n"
         "                'steamxr_win64.json' = 'SteamVR'\n"
         "                'piopenxr_64.json' = 'Pimax' }\n"
         "    $leaf = (Split-Path $Runtime -Leaf).ToLowerInvariant()\n"
         "    if ($known.ContainsKey($leaf)) { return $known[$leaf] }\n"
         "    return 'unsupported'"),
     ]),
]


def run():
    p = subprocess.run(['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass',
                        '-File', TEST], capture_output=True, text=True, cwd=ROOT)
    return 'xr_readiness=pass' in p.stdout, p.stdout + p.stderr


def reason(out):
    for line in out.splitlines():
        stripped = line.strip()
        if stripped and not stripped.startswith('+') and 'At ' not in stripped \
                and 'CategoryInfo' not in stripped and 'FullyQualified' not in stripped:
            return stripped[:150]
    return '?'


ok, out = run()
if not ok:
    sys.exit('CONTROL FAILED -- the harness proves nothing:\n' + out)
print('control (unmutated): PASS\n')

source = io.open(GATE, encoding='utf-8', newline='').read()
CRLF = '\r\n' in source
fit = (lambda t: t.replace('\n', '\r\n')) if CRLF else (lambda t: t)
backup = GATE + '.readinessbak'
shutil.copy2(GATE, backup)
failures = 0
try:
    for group, cases in (('caught', MUTATIONS), ('allowed', LEGITIMATE)):
        for case in cases:
            why = case[0]
            edits = case[1] if len(case) == 2 else [(case[1], case[2])]
            mutated = source
            for old, new in edits:
                o, n = fit(old), fit(new)
                if mutated.count(o) != 1:
                    sys.exit('%r does not apply (%d occurrences of %r)'
                             % (why, mutated.count(o), old[:60]))
                mutated = mutated.replace(o, n)
            io.open(GATE, 'w', encoding='utf-8', newline='').write(mutated)
            passed, out = run()
            if (group == 'caught') == (not passed):
                if group == 'caught':
                    print('caught      %s\n            %s' % (why, reason(out)))
                else:
                    print('allowed     %s' % why)
            else:
                failures += 1
                print('%s %s%s' % ('NOT CAUGHT ' if group == 'caught' else 'FALSE ALARM',
                                   why, '' if passed else '\n            ' + reason(out)))
        print()
finally:
    shutil.move(backup, GATE)

ok, out = run()
if not ok:
    sys.exit('THE RESTORE DID NOT WORK -- the gate is mutated:\n' + out)
print('restored: PASS')
if failures:
    sys.exit('%d case(s) went the wrong way' % failures)
print('every mutation caught, every legitimate edit allowed, control passes')
