Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$runner = Join-Path $repoRoot 'tools/unattended/run-darktide-session.ps1'
. (Join-Path $repoRoot 'tools/unattended/session-support.ps1')
function Assert($Condition, [string] $Message) { if (-not $Condition) { throw $Message } }

# The runner must parse, and only its opt-in path may kill a game.
$errors = $null; $tokens = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($runner, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$source = Get-Content -LiteralPath $runner -Raw
Assert ($source -notmatch 'Stop-Process|taskkill|\$game\.Kill') 'The runner kills the game outside Close-OwnedGame.'
# The mod continues the title itself; a run leaves keyboard and focus alone.
Assert ($source -notmatch 'advance-darktide-to-hub|SendKeys|SetForegroundWindow') 'The runner takes the keyboard or the focus.'
$force = @($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'ForceStopOnTimeout' })
Assert ($force.Count -eq 1 -and $force[0].StaticType -eq [switch] -and -not $force[0].DefaultValue) 'ForceStopOnTimeout must be an off-by-default switch.'

$root = Join-Path ([IO.Path]::GetTempPath()) ('dtvr-session-test-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path (Join-Path $root 'mod\bin') | Out-Null
try {
    # A close message is enough, is repeated, and without it nothing is killed.
    function New-FakeGame([int] $ExitAfterCloses, [bool] $HasWindow = $true) {
        $game = [pscustomobject]@{ HasExited = $false; Closes = 0; Kills = 0; ExitAfter = $ExitAfterCloses; Window = $HasWindow }
        $game | Add-Member ScriptMethod Refresh { }
        $game | Add-Member ScriptMethod CloseMainWindow { $this.Closes++; $this.Window }
        $game | Add-Member ScriptMethod WaitForExit { param($ms)
            if ($this.Kills -or ($this.ExitAfter -and $this.Closes -ge $this.ExitAfter)) { $this.HasExited = $true }
            $this.HasExited }
        $game | Add-Member ScriptMethod Kill { $this.Kills++ }
        $game
    }
    $polite = New-FakeGame 2
    $result = Close-OwnedGame -Game $polite -TimeoutSeconds 5 -RetrySeconds 1
    Assert ($result.exited -and $result.close_message_sent -and -not $result.forced -and $polite.Closes -eq 2) 'A second close message was not used.'
    $stuck = New-FakeGame 0
    $result = Close-OwnedGame -Game $stuck -TimeoutSeconds 0
    Assert (-not $result.exited -and -not $result.forced -and $stuck.Kills -eq 0) 'A stuck game was killed without the switch.'
    $result = Close-OwnedGame -Game $stuck -TimeoutSeconds 0 -ForceStop
    Assert ($result.exited -and $result.forced -and $stuck.Kills -eq 1) 'The explicit forced stop did not work.'
    $result = Close-OwnedGame -Game (New-FakeGame 0 $false) -TimeoutSeconds 0
    Assert (-not $result.close_message_sent) 'A close message without a window was reported as sent.'

    Assert ((@(ConvertTo-ReadbackOffset -Values '20,10' -HoldSeconds 30) -join ' ') -eq '10 20') 'One comma-separated string was misread.'
    Assert ((@(ConvertTo-ReadbackOffset -Values '10', '20' -HoldSeconds 30) -join ' ') -eq '10 20') 'An array of times was misread.'
    Assert (@(ConvertTo-ReadbackOffset -HoldSeconds 30).Count -eq 0) 'No readback became one.'
    $refused = $false
    try { ConvertTo-ReadbackOffset -Values '30' -HoldSeconds 30 | Out-Null } catch { $refused = $true }
    Assert $refused 'A readback after the hold was accepted.'

    # Another product's Launcher is not ours; an unreadable path is reported.
    $found = @(Get-ConflictingProcess -GameRoot 'X:\Games\DT' -Processes @(
        [pscustomobject]@{ ProcessName = 'Launcher'; Id = 1; Path = 'X:\Games\DT\launcher\Launcher.exe' },
        [pscustomobject]@{ ProcessName = 'Launcher'; Id = 2; Path = 'X:\Games\DT2\Launcher.exe' },
        [pscustomobject]@{ ProcessName = 'Launcher'; Id = 3; Path = $null },
        [pscustomobject]@{ ProcessName = 'Darktide'; Id = 4; Path = 'Y:\Darktide.exe' }))
    Assert (($found -join ',') -eq 'Launcher (pid 1),Launcher (pid 3),Darktide (pid 4)') "Conflicts: $($found -join ',')"

    $mod = Join-Path $root 'mod'
    Set-Content (Join-Path $mod 'a.flag') 'disabled'; Set-Content (Join-Path $mod 'bin\b.flag') 'x'; Set-Content (Join-Path $mod 'c.flag') 'x'
    $before = Get-FlagSnapshot $mod
    Assert (@(Compare-FlagSnapshot -Before $before -After (Get-FlagSnapshot $mod)).Count -eq 0) 'Unchanged flags differ.'
    Set-Content (Join-Path $mod 'a.flag') 'enabled'; Remove-Item (Join-Path $mod 'bin\b.flag'); Set-Content (Join-Path $mod 'd.flag') ''
    $changes = @(Compare-FlagSnapshot -Before $before -After (Get-FlagSnapshot $mod)) -join ','
    Assert ($changes -eq 'changed: a.flag,missing: bin\b.flag,left behind: d.flag') "Flag changes: $changes"

    # Scene: the hub's gameplay line must not count for the range.
    $hub = "x mission_name(hub_ship), y`nState changed GameplayStateInit -> GameplayStateRun`n"
    $range = "x mission_name(tg_shooting_range), y`nDARKTIDEVR_PSYKHANIUM result=pass game_mode=shooting_range mission=tg_shooting_range`n"
    Assert ((Get-SceneProgress -Text $hub -Scene Hub).Reached) 'Hub not recognised.'
    Assert (-not (Get-SceneProgress -Text ($hub + $range) -Scene Psykhanium).Reached) 'The range counted before its loading screen ended.'
    $done = Get-SceneProgress -Text ($hub + $range + 'GameplayStateInit -> GameplayStateRun') -Scene Psykhanium
    Assert ($done.Reached -and $done.Mission -eq 'tg_shooting_range') 'Range not recognised.'
    $direct = "x mission_name(tg_shooting_range), y`nDARKTIDEVR_PSYKHANIUM result=pass route=direct game_mode=shooting_range mission=tg_shooting_range`nGameplayStateInit -> GameplayStateRun`n"
    Assert ((Get-SceneProgress -Text $direct -Scene Psykhanium).Reached) 'The direct route was not recognised.'
    Assert ((Get-SceneProgress -Text 'DARKTIDEVR_PSYKHANIUM blocked reason=timeout' -Scene Psykhanium).Blocked -eq 'reason=timeout') 'A blocked entry was missed.'
    Assert (-not (Get-SceneProgress -Text $null -Scene Title).Reached) 'An empty log reached a scene.'

    $events = Get-ModRunReport ("10:00:00.000 [MOD] DARKTIDEVR_TITLE continue source=unattended ok=true`r`n" +
        "DARKTIDEVR_REGION_PING mode=fast rounds=5 time_ms=2140 targets=13 silent=1`r`n" + $direct +
        "DARKTIDEVR_SYNTHETIC_INPUT blocked reason=no_game_mode`r`nDARKTIDEVR_SYNTHETIC_INPUT allowed reason=shooting_range`r`n")
    Assert ($events.title_continue -eq 'source=unattended ok=true' -and $events.psykhanium_route -eq 'direct' -and $null -eq $events.psykhanium_fallback) 'The route was misread.'
    Assert ($events.region_ping.mode -eq 'fast' -and $events.region_ping.time_ms -eq 2140 -and $events.region_ping.silent -eq 1) 'The region ping was misread.'
    Assert (($events.synthetic_input -join ',') -eq 'blocked reason=no_game_mode,allowed reason=shooting_range') 'The lock lines were misread.'
    $events = Get-ModRunReport ("DARKTIDEVR_PSYKHANIUM route=direct fallback=hub reason=level`n" + $range)
    Assert ($events.psykhanium_route -eq 'hub' -and $events.psykhanium_fallback -eq 'level' -and $null -eq $events.region_ping) 'The fallback was missed.'
    Assert (@((Get-ModRunReport $null).synthetic_input).Count -eq 0) 'An empty log had lock lines.'

    # The performance record is optional: every failure is reported, none thrown.
    $folder = Join-Path $root 'performance'; New-Item -ItemType Directory $folder | Out-Null
    $record = Invoke-SessionPerformance -Folder $folder -Script (Join-Path $root 'none.py') -Python 'no-such-python'
    Assert ($null -eq $record.file -and $record.error -like '*not found*') 'A missing Python was not reported.'
    Set-Content (Join-Path $root 'fail.cmd') '@exit /b 3'
    $record = Invoke-SessionPerformance -Folder $folder -Script 'x' -Python (Join-Path $root 'fail.cmd')
    Assert ($null -eq $record.file -and $record.error -like 'exit 3*') 'A failing summary was not reported.'
    Set-Content (Join-Path $root 'good.cmd') '@echo {}> "%~3\performance.json"'
    $record = Invoke-SessionPerformance -Folder $folder -Script 'x' -Python (Join-Path $root 'fail.cmd'), (Join-Path $root 'good.cmd')
    Assert ($record.file -eq 'performance.json' -and -not $record.error) "A good summary was refused: $($record.error)"

    $old = "10:00:00.123 [Lua] [MOD][m][ERROR] failed code=14`n10:00:01.123 error:   [Lua] ERROR [X] item fa39e85e-c887-4596-b042-1cca1e85ac6e`n"
    $new = "11:00:00.999 [Lua] [MOD][m][ERROR] failed code=15`n11:00:01.000 [Lua] [MOD][m][ERROR] other`n11:00:01.000 [Lua] INFO errors: 3`n" +
        "11:00:02.000 error:   [Lua] ERROR [X] item aaaaaaaa-c887-4596-b042-1cca1e85ac6e`n"
    $errorReport = Get-LogErrorReport -Text $new -EarlierTexts @($old)
    Assert ($errorReport.mod_errors -eq 2 -and $errorReport.engine_errors -eq 1) 'Error counts are wrong.'
    Assert (@($errorReport.new_errors).Count -eq 1 -and $errorReport.new_errors[0].text -like '*other') 'New errors are wrong.'

    $log = Join-Path $root 'pvr_srv_log_26-12-28-01-00-00.txt'
    $pimax = @('[26-12-28 01:00:00.000][ 1][info][PSRV] lightHouse:LHR-A: Connected to receiver R1',
        '[26-12-28 01:00:00.500][ 1][info][PSRV] 0 Warning rendering fps:(a:1,c:1)',
        '[26-12-28 01:00:01.000][ 1][info][PSRV] client darktidevr-xr-harness(1) connected.',
        '[26-12-28 01:00:01.500][ 1][info][PSRV] hmd: 498 FPS',
        '[26-12-28 01:00:02.000][ 1][info][PSRV] 1 Normal rendering fps:(a:72,c:72)',
        '[26-12-28 01:00:03.000][ 1][info][PSRV] lightHouse:LHR-A: Disconnected from receiver R1',
        '[26-12-28 01:00:09.000][ 1][info][PSRV] 1 Normal rendering fps:(a:72,c:72)')
    [IO.File]::WriteAllLines($log, $pimax)
    (Get-Item $log).CreationTime = '2026-12-28T01:00:00'
    $from = [datetime]'2026-12-28T01:00:01'; $to = [datetime]'2026-12-28T01:00:05'
    $copied = Copy-PimaxServiceLines -LogRoot $root -From $from -To $to -Destination (Join-Path $root 'pimax.log')
    Assert ($copied -eq 2 -and @(Get-Content (Join-Path $root 'pimax.log')).Count -eq 2) "Pimax lines: $copied"

    # Not worn: bound to nothing, no input, and the service says who was on.
    $viewer = "openxr.system=hmd-available`r`nopenxr.system_name=HMD`r`nopenxr.session_state=4`r`nopenxr.controller_samples=10`r`nopenxr.controller_left_aim_tracked_frames=0`r`n"
    $headset = Get-HeadsetReport -ViewerText $viewer -PimaxTexts @($pimax -join "`r`n") -From $from -To $to
    Assert ($headset.headset_available -and $headset.headset -eq 'HMD' -and -not $headset.session_focused) 'Headset state is wrong.'
    Assert ($headset.controller_left.tracked_frames -eq 0 -and $null -eq $headset.controller_left.profile) 'Controller state is wrong.'
    $on = $headset.pimax_controllers_on
    Assert ($on.at_launch -eq 1 -and $on.at_end -eq 0 -and $on.changes_during_run -eq 1) 'Controller connections are wrong.'

    # Process start before midnight, load after it; states carry the last stamp.
    $console = "23:59:58.500 a`n   <<value>>Entering Game State StateTitle<</value>>`n00:00:01.000 [Lua] Loading hub level x`n" +
        "00:00:05.000 GameplayStateInit -> GameplayStateRun`n00:00:06.000 [_start_loading] a, mission_name(tg_shooting_range)`n00:00:09.000 GameplayStateInit -> GameplayStateRun`n"
    $load = Get-LoadTimeline -Text $console -ProcessStartUtc ([datetime]'2026-12-27T23:59:58')
    Assert ($load.title -eq 0.5 -and $load.hub_level_request -eq 3 -and $load.hub_gameplay_run -eq 7 -and
        $load.range_request -eq 8 -and $load.range_gameplay_run -eq 11 -and $null -eq $load.main_menu) "Timeline: $($load | ConvertTo-Json -Compress)"

    # A direct start repeats the launcher's last command and invents nothing.
    $exe = 'X:\DT\binaries\Darktide.exe'
    $constant = '-eac-untrusted --bundle-dir ../bundle --ini settings'
    $entry = { param($path, $arguments, $eac) "1 [Launch Game] Executable: $path`r`n2 [Launch Game] Arguments: $arguments`r`n3 [Launch Game] Using EAC: $eac`r`n" }
    $command = Get-DirectStartCommand -GameExe $exe -LauncherLog ((& $entry $exe $constant 'False') + (& $entry $exe '-eac-untrusted --bundle-dir ../bundle2 --ini settings' 'False'))
    Assert ($command.source -eq 'launcher log' -and $command.arguments -like '*../bundle2*') 'The last launcher command was not used.'
    foreach ($log in @($null, '', (& $entry 'Y:\other\Darktide.exe' '--bundle-dir ../x' 'False'), (& $entry $exe '--bundle-dir ../bundle --token abc:def=' 'False'), (& $entry $exe '-lua-x' 'False'))) {
        $command = Get-DirectStartCommand -GameExe $exe -LauncherLog $log
        Assert ($command.source -eq 'built-in' -and $command.arguments -eq $constant) 'An unreliable launcher entry was used.'
    }
    $refused = $false
    try { Get-DirectStartCommand -GameExe $exe -LauncherLog (& $entry $exe $constant 'True') | Out-Null } catch { $refused = $true }
    Assert $refused 'A direct start was offered although the launcher uses anti-cheat.'

    Assert (Test-SteamReady -ActiveProcess ([pscustomobject]@{ pid = 7; ActiveUser = 1 }) -SteamProcessIds 7) 'Signed-in Steam was refused.'
    Assert (-not (Test-SteamReady -ActiveProcess ([pscustomobject]@{ pid = 7; ActiveUser = 0 }) -SteamProcessIds 7)) 'Signed-out Steam was accepted.'
    Assert (-not (Test-SteamReady -ActiveProcess ([pscustomobject]@{ pid = 7; ActiveUser = 1 }) -SteamProcessIds @())) 'A dead Steam was accepted.'
    . (Join-Path $repoRoot 'tools/stereo/resolve-darktide-game-root.ps1')
    $steam = Get-SteamInstallState '"AppState" { "appid" "1361210" "StateFlags" "6" "buildid" "27" }'
    Assert ($steam.update_pending -and $steam.build_id -eq '27') 'A pending update was missed.'
    Assert (-not (Get-SteamInstallState '"AppState" { "StateFlags" "4" "buildid" "27" }').update_pending) 'A finished install was called pending.'

    function Write-Ppm([string] $Name, [int] $Left, [int] $Right, [int] $Missing = 0) {
        $header = [Text.Encoding]::ASCII.GetBytes("P6`n128 96`n255`n")
        $bytes = New-Object byte[] ($header.Length + 128 * 96 * 3 - $Missing)
        [Array]::Copy($header, $bytes, $header.Length)
        for ($i = 0; $i -lt $bytes.Length - $header.Length; $i++) {
            $bytes[$header.Length + $i] = if ([math]::Floor($i / 3) % 128 -lt 64) { $Left } else { $Right }
        }
        $path = Join-Path $root $Name
        [IO.File]::WriteAllBytes($path, $bytes)
        $path
    }
    $good = Get-PpmReport (Write-Ppm 'good.ppm' 40 60)
    Assert ($good.complete -and $good.width -eq 128 -and $good.left_luma -eq 40 -and $good.right_luma -eq 60 -and -not $good.half_black) 'A good picture was misread.'
    Assert ((Get-PpmReport (Write-Ppm 'half.ppm' 40 0)).half_black) 'A half-black eye was accepted.'
    Assert ((Get-PpmReport (Write-Ppm 'black.ppm' 0 0)).black) 'A black eye was accepted.'
    Assert (-not (Get-PpmReport (Write-Ppm 'cut.ppm' 40 40 1)).complete) 'A half-written picture was accepted.'
    'unattended_session=pass'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
