# Unattended Darktide session on the standard-mod install (the game starts the
# viewer itself since 12 September 2026). Starts Darktide with the launcher's
# own command, or through the launcher with -UseLauncher, reaches the requested
# scene with the mod's one-shot requests, holds, then quits through the in-game
# Quit route (session control flag) and records whether the game shut down
# cleanly. No key press, no mouse and no window focus is used: the mod goes on
# from the title itself, so the PC stays usable (-UseLauncher does click Play).
# Start here: docs/TEST-LAB.md.
#
# -ExternalViewer (implied by -SyntheticControllerPath or -RuntimeJson) makes
# the mod skip its own viewer and starts one here instead, so synthetic inputs
# or the OpenXR simulator runtime can be used while the headset is asleep.
# Every request file this script writes is restored in `finally`, and the summary
# says whether every *.flag of the mod is byte-identical to before the run.
#
# A game that ignores the quit request gets the window's close message. It is
# never killed unless -ForceStopOnTimeout is given: the summary then has
# game_left_running and its pid instead.
#
# One run is one folder: summary.json, console.log (game), viewer.log and
# viewer-error.log, pimax.log (Pimax runtime only), launcher-play.log,
# performance.json and performance.txt, and the eye pictures as PPM and PNG.
[CmdletBinding()]
param(
    # Empty: the installation registered with Steam.
    [string] $GameRoot = '',
    [ValidateSet('Title', 'Hub', 'Psykhanium')] [string] $Scene = 'Psykhanium',
    # Enter the Psykhanium through the hub and its menu. The default goes from
    # character select straight into the range, which is private and faster.
    [switch] $HubRoute,
    [ValidateRange(0, 7200)] [int] $HoldSeconds = 60,
    # Quit: in-game Quit route through the mod's request file. CloseWindow: the
    # window's close message (works without the mod, e.g. a flat-mode control).
    [ValidateSet('Quit', 'CloseWindow', 'LeaveRunning')] [string] $End = 'Quit',
    [switch] $ExternalViewer,
    # With -ExternalViewer semantics for the mod (it skips its viewer) but no
    # viewer at all: a control run for stereo-dependent behaviour.
    [switch] $NoViewer,
    [switch] $SyntheticControllerPath,
    [string] $RuntimeJson,
    # Select this character card (by its name) before pressing Play, so a run
    # carries a particular loadout. Empty: whichever card is selected.
    [string] $StartCharacter = '',
    # Other mod request files to set for this run, e.g. @{ 'darktidevr_gameplay_input_test.flag' = 'enabled' }.
    [hashtable] $RequestFiles = @{},
    # After the scene is reached: open and close stock chat this many times
    # through the session control request file (open-chat stutter checks).
    [ValidateRange(0, 20)] [int] $ChatCycles = 0,
    # With -ChatCycles: toggle one engine call instead of chat (clip, show, cursor).
    [ValidateSet('', 'clip', 'show', 'cursor')] [string] $ChatProbe = '',
    # With -ChatCycles: log engine resource and GUI creation around each action.
    [switch] $ChatTrace,
    # Extra arguments for an external viewer, e.g. @('--debug-layer').
    [string[]] $ViewerArguments = @(),
    [string] $OutputDirectory,
    [ValidateRange(60, 3600)] [int] $StartTimeoutSeconds = 900,
    [ValidateRange(10, 600)] [int] $ExitTimeoutSeconds = 180,
    # Seconds into the hold at which to ask the viewer for an eye readback.
    # The viewer serves %TEMP%\darktidevr-projected-eye-readback.request and
    # writes one PPM per eye; nothing automated that before, so every readback
    # was hand-driven and none was repeatable (18 September survey).
    # Strings, because `powershell -File` hands over "10,20" as one value and an
    # integer parameter reads that as 1020.
    [string[]] $EyeReadbackAtSeconds = @(),
    # Kill a game that ignores both the quit request and the close message.
    [switch] $ForceStopOnTimeout,
    # Open the Fatshark launcher and click Play instead of repeating its last
    # command. Use it for the first start after a game or graphics driver update:
    # the launcher checks the shader cache then. It also rewrites the window size.
    [switch] $UseLauncher
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $repoRoot 'tools\stereo\resolve-darktide-game-root.ps1')
. (Join-Path $repoRoot 'tools\stereo\psykhanium-launch-request.ps1')
. (Join-Path $PSScriptRoot 'xr-readiness.ps1')
. (Join-Path $PSScriptRoot 'source-checkout-identity.ps1')
. (Join-Path $PSScriptRoot 'session-support.ps1')
$GameRoot = Resolve-DarktideGameRoot -GameRoot $GameRoot
$modRoot = Join-Path $GameRoot 'mods\darktidevr'
$gameExe = (Resolve-Path -LiteralPath (Join-Path $GameRoot 'binaries\Darktide.exe')).Path
$consoleRoot = Join-Path $env:APPDATA 'Fatshark\Darktide\console_logs'
$viewerLogRoot = Join-Path $env:LOCALAPPDATA 'DarktideVR'
# With darktidevr_xr_log.flag beside the mod the viewer writes its own log here
# and leaves only its error text in $viewerLogRoot (src/xr/main.cpp).
$installedViewerLog = Join-Path $modRoot 'bin\darktidevr-xr-viewer.log'
$pimaxLogRoot = Join-Path $env:LOCALAPPDATA 'Pimax\runtime'
$runtimeEntry = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Khronos\OpenXR\1' -Name ActiveRuntime -ErrorAction SilentlyContinue
$runtimeProfile = Get-XrRuntimeProfile -Runtime $(if ($RuntimeJson) { $RuntimeJson } elseif ($runtimeEntry) { $runtimeEntry.ActiveRuntime } else { '' })
$readbackOffsets = @(ConvertTo-ReadbackOffset -Values $EyeReadbackAtSeconds -HoldSeconds $HoldSeconds)
if ($SyntheticControllerPath -or $RuntimeJson -or $ViewerArguments.Count -gt 0) { $ExternalViewer = $true }
if ($HubRoute -and $Scene -ne 'Psykhanium') { throw '-HubRoute belongs to -Scene Psykhanium.' }
if ($NoViewer -and ($SyntheticControllerPath -or $RuntimeJson)) { throw '-NoViewer cannot be combined with a viewer option.' }
if ($RuntimeJson -and -not (Test-Path -LiteralPath $RuntimeJson -PathType Leaf)) { throw "Runtime JSON not found: $RuntimeJson" }
if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $repoRoot ("artifacts\unattended\session-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
$conflicts = @(Get-ConflictingProcess -GameRoot $GameRoot)
if ($conflicts.Count) {
    throw "Somebody may be playing; nothing was started. Running: $($conflicts -join ', ')"
}
$steamProcess = Get-ItemProperty 'HKCU:\Software\Valve\Steam\ActiveProcess' -ErrorAction SilentlyContinue
if (-not (Test-SteamReady -ActiveProcess $steamProcess -SteamProcessIds @(Get-Process steam -ErrorAction SilentlyContinue | ForEach-Object Id))) {
    throw 'Steam is not running with a signed-in user; start it first. Nothing was started.'
}
$startCommand = $null
if (-not $UseLauncher) {
    $launcherLog = Join-Path $env:APPDATA 'Fatshark\Darktide\darktide_launcher.log'
    if (-not (Test-Path -LiteralPath $launcherLog) -or (Get-Item -LiteralPath $launcherLog).LastWriteTime -lt (Get-Item -LiteralPath $gameExe).LastWriteTime) {
        Write-Warning 'The launcher has not run since the game files changed; use -UseLauncher once.'
    }
    $startCommand = Get-DirectStartCommand -GameExe $gameExe -LauncherLog $(if (Test-Path -LiteralPath $launcherLog) { Read-SharedText $launcherLog })
}
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path
$flagsBefore = Get-FlagSnapshot $modRoot

$summary = [ordered]@{
    schema_version = 2; run_folder = $OutputDirectory
    start_mode = $(if ($UseLauncher) { 'launcher' } else { 'direct' }); start_command = $startCommand
    scene = $Scene; psykhanium_request = $(if ($Scene -ne 'Psykhanium') { $null } elseif ($HubRoute) { 'enter' } else { 'enter_direct' }); hold_seconds = $HoldSeconds; end = $End
    external_viewer = [bool]$ExternalViewer; no_viewer = [bool]$NoViewer; synthetic_controller_path = [bool]$SyntheticControllerPath
    runtime_json = $RuntimeJson; request_files = @($RequestFiles.Keys)
    started_utc = (Get-Date).ToUniversalTime().ToString('o')
    openxr_runtime_profile = $runtimeProfile
    game_file_version = (Get-Item -LiteralPath $gameExe).VersionInfo.FileVersion
    mod_build = Get-InstalledModIdentity -ModRoot $modRoot -RepoRoot $repoRoot -Checkout (Get-SourceCheckoutIdentity -Root $repoRoot)
}
$saved = @{}
function Set-RequestFile([string] $Name, [string] $Value) {
    # Every request the mod reads is a *.flag; a bare name would write a file
    # nothing polls, and the run would silently measure nothing (16 September).
    if ($Name -notlike '*.flag') { $Name += '.flag' }
    $path = Join-Path $modRoot $Name
    Save-RequestFile $path
    Set-Content -LiteralPath $path -Value $Value -Encoding ascii
}
function Save-RequestFile([string] $Path) {
    if ($saved.ContainsKey($Path)) { return }
    # The plain assignment keeps a one-byte file a byte array.
    $saved[$Path] = $null
    if (Test-Path -LiteralPath $Path -PathType Leaf) { $saved[$Path] = [IO.File]::ReadAllBytes($Path) }
}
# Only a game that started after this run's launch request is this run's game.
function Get-StartedGame {
    Get-Process Darktide -ErrorAction SilentlyContinue |
        Where-Object { try { $_.Path -ieq $gameExe -and $_.StartTime -ge $launchStart } catch { $false } } |
        Select-Object -First 1
}
$steamManifest = Join-Path $GameRoot '..\..\appmanifest_1361210.acf'
if (Test-Path -LiteralPath $steamManifest) {
    try {
        $summary.steam = Get-SteamInstallState (Read-SharedText $steamManifest)
        if ($summary.steam.update_pending) { Write-Warning "Steam reports a pending Darktide update (StateFlags $($summary.steam.state_flags))." }
    } catch { $summary.steam = $null; Write-Warning "Steam's Darktide manifest could not be read: $_" }
}
function Write-Summary { $summary | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $OutputDirectory 'summary.json') -Encoding utf8 }

$viewer = $null
$game = $null
$psykhaniumRequest = $null
$consoleLog = $null
$runStart = Get-Date
$launchStart = $runStart
$stopFile = Join-Path $OutputDirectory 'viewer-stop.flag'
$quitFile = Join-Path $modRoot 'darktidevr_quit_game.flag'
$readbackRequests = @()
$launched = $false
$gameEnded = $false
try {
    Save-RequestFile $quitFile
    # An armed entry request of an older run is not put back (see the helper);
    # anything else, such as 'disabled', is.
    $psykhaniumFile = Join-Path $modRoot 'darktidevr_enter_psykhanium.flag'
    if (-not (Test-Path -LiteralPath $psykhaniumFile) -or (Get-Content -LiteralPath $psykhaniumFile -Raw) -notmatch 'enter') {
        Save-RequestFile $psykhaniumFile
    }
    Remove-Item -LiteralPath (Join-Path $modRoot 'darktidevr_quit_game.flag') -ErrorAction SilentlyContinue
    Set-RequestFile 'darktidevr_start_character.flag' $(if ($Scene -eq 'Title') { 'disabled' } elseif ($StartCharacter) { "start:$StartCharacter" } else { 'start' })
    $psykhaniumRequest = Set-PsykhaniumLaunchRequest -GameRoot $GameRoot -Action $(if ($summary.psykhanium_request) { $summary.psykhanium_request } else { 'disabled' })
    if ($ExternalViewer -or $NoViewer) { Set-RequestFile 'darktidevr_external_viewer.flag' 'external' }
    foreach ($name in $RequestFiles.Keys) { Set-RequestFile $name ([string]$RequestFiles[$name]) }

    if ($ExternalViewer) {
        # Same play configuration as the game-started viewer
        # (src/producer/viewer_process.cpp), deferred window capture because
        # the game window does not exist yet, plus the requested synthetic path.
        $harness = Join-Path $modRoot 'bin\darktidevr-xr-harness.exe'
        $arguments = @('--flush-log', '--shared-eyes', '--require-rendering', '--frames', '30',
            '--xr-seconds', ($StartTimeoutSeconds + $HoldSeconds + $ExitTimeoutSeconds + 300),
            '--capture-window-title', '"Warhammer 40,000: Darktide"', '--capture-window-deferred',
            '--enable-menu-input', '--enable-gameplay-reticle', '--projection-translation-scale', '1.0',
            '--stop-file', ('"' + $stopFile + '"'))
        if ($SyntheticControllerPath) { $arguments += '--synthetic-controller-path' }
        $arguments += $ViewerArguments
        $priorRuntime = $env:XR_RUNTIME_JSON
        try {
            if ($RuntimeJson) { $env:XR_RUNTIME_JSON = (Resolve-Path -LiteralPath $RuntimeJson).Path }
            $viewer = Start-Process -FilePath $harness -ArgumentList $arguments -WindowStyle Hidden -PassThru `
                -WorkingDirectory (Split-Path $harness) `
                -RedirectStandardOutput (Join-Path $OutputDirectory 'viewer.log') `
                -RedirectStandardError (Join-Path $OutputDirectory 'viewer-error.log')
            $null = $viewer.Handle
            $deadline = (Get-Date).AddSeconds(30)
            do {
                Start-Sleep -Milliseconds 250
                $text = [string](Get-Content -LiteralPath (Join-Path $OutputDirectory 'viewer.log') -Raw -ErrorAction SilentlyContinue)
                $ownLog = Get-Item -LiteralPath $installedViewerLog -ErrorAction SilentlyContinue
                if ($ownLog -and $ownLog.LastWriteTime -ge $viewer.StartTime) { $text += Read-SharedText $installedViewerLog }
                $runtime = [regex]::Match($text, 'openxr\.runtime_name=([^\r\n]+)')
            } while (-not $runtime.Success -and -not $viewer.HasExited -and (Get-Date) -lt $deadline)
            if (-not $runtime.Success) { throw 'External viewer did not report an OpenXR runtime; see viewer.log.' }
            $summary.viewer_runtime = $runtime.Groups[1].Value.Trim()
        } finally {
            # A Steam client started by the protocol handler must not inherit it.
            $env:XR_RUNTIME_JSON = $priorRuntime
        }
    }

    $conflicts = @(Get-ConflictingProcess -GameRoot $GameRoot | Where-Object { $_ -notlike 'darktidevr-xr-harness*' })
    if ($conflicts.Count) { throw "Darktide was started by somebody else: $($conflicts -join ', ')" }
    $launchStart = Get-Date
    $summary.launched_utc = $launchStart.ToUniversalTime().ToString('o')
    $launched = $true
    if ($UseLauncher) {
        Start-Process 'steam://rungameid/1361210'
        & (Join-Path $repoRoot 'tools\stereo\invoke-darktide-launcher-play.ps1') -GameRoot $GameRoot -TimeoutSeconds 300 |
            Out-File (Join-Path $OutputDirectory 'launcher-play.log') -Encoding utf8
    } else {
        Start-FromDesktop -FilePath $gameExe -Arguments $startCommand.arguments -WorkingDirectory (Split-Path $gameExe)
    }
    $deadline = (Get-Date).AddSeconds($StartTimeoutSeconds)
    do {
        Start-Sleep -Seconds 1
        $game = Get-StartedGame
    } while (-not $game -and (Get-Date) -lt $deadline)
    if (-not $game) { throw 'Darktide did not start.' }
    $null = $game.Handle
    $gameStarted = $game.StartTime
    $summary.game_pid = $game.Id
    $summary.process_start_seconds = [math]::Round(($gameStarted - $launchStart).TotalSeconds, 1)
    $summary.game_started_utc = $game.StartTime.ToUniversalTime().ToString('o')

    $deadline = (Get-Date).AddSeconds($StartTimeoutSeconds)
    $reached = $false
    $windowSeen = $null
    do {
        Start-Sleep -Seconds 2
        if ($game.HasExited) { throw "Darktide exited before reaching $Scene." }
        if (-not $consoleLog) {
            $consoleLog = Get-ChildItem $consoleRoot -File -ErrorAction SilentlyContinue |
                Where-Object { $_.CreationTime -ge $launchStart.AddSeconds(-5) } |
                Sort-Object CreationTime | Select-Object -Last 1
        }
        if ($consoleLog) {
            $progress = Get-SceneProgress -Text (Read-SharedText $consoleLog.FullName) -Scene $Scene
            $reached = $progress.Reached
            $summary.mission = $progress.Mission
            if ($progress.Blocked) { throw "The mod could not enter the Psykhanium: $($progress.Blocked)" }
        }
        # Without the mod (flat-mode controls) the console log is buffered
        # until exit, so the title marker never appears in time. The title is
        # the first interactive screen; accept it once the window has been up
        # for 45 seconds.
        if (-not $reached -and $Scene -eq 'Title') {
            $game.Refresh()
            if ($game.MainWindowHandle -ne [IntPtr]::Zero) {
                if (-not $windowSeen) { $windowSeen = Get-Date }
                elseif (((Get-Date) - $windowSeen).TotalSeconds -ge 45) { $reached = $true; $summary.scene_assumed_from_window = $true }
            }
        }
    } while (-not $reached -and (Get-Date) -lt $deadline)
    $summary.scene_reached = $reached
    $summary.scene_reached_utc = (Get-Date).ToUniversalTime().ToString('o')
    $summary.scene_reached_seconds = [math]::Round(((Get-Date) - $launchStart).TotalSeconds, 1)
    if (-not $reached) { throw "Did not reach $Scene within $StartTimeoutSeconds s." }

    if ($ChatCycles -gt 0) {
        Set-Content -LiteralPath (Join-Path $modRoot 'darktidevr_quit_game.flag') -Value $(if ($ChatProbe) { "probe $ChatProbe $ChatCycles" } else { "chat $ChatCycles" + $(if ($ChatTrace) { ' trace' } else { '' }) }) -Encoding ascii
        $summary.chat_cycles = $ChatCycles
        $HoldSeconds = [math]::Max($HoldSeconds, $ChatCycles * 6 + 10)
        $summary.hold_seconds = $HoldSeconds
    }
    $holdEnd = (Get-Date).AddSeconds($HoldSeconds)
    $holdMid = (Get-Date).AddSeconds($HoldSeconds / 2)
    $midSampled = $false
    # Eye readbacks: a stale request file from an earlier run would be served
    # at once and the PPMs would show that run's frame (16 September), so
    # clear both the request and the outputs before the first one.
    # Two kinds, asked for together. The shared-eye readback is the game's
    # own rendered pair and is written in ordinary gameplay; the projected one
    # is what the viewer submits, but it is only copied on a frame that draws
    # the tracked cuffs or a board, so on its own a gameplay run consumes the
    # request and writes nothing (18 September).
    $readbackRequests = @(
        (Join-Path $env:TEMP 'darktidevr-shared-eye-readback.request'),
        (Join-Path $env:TEMP 'darktidevr-projected-eye-readback.request'))
    $readbackOutputs = @('darktidevr-shared-eye-left.ppm', 'darktidevr-shared-eye-right.ppm',
        'darktidevr-projected-eye-left.ppm', 'darktidevr-projected-eye-right.ppm')
    $readbackSchedule = @()
    if ($readbackOffsets.Count -gt 0) {
        foreach ($request in $readbackRequests) {
            Remove-Item -LiteralPath $request -ErrorAction SilentlyContinue
        }
        $holdStart = Get-Date
        foreach ($offset in $readbackOffsets) {
            $readbackSchedule += [pscustomobject]@{
                At = $holdStart.AddSeconds($offset)
                Offset = $offset
                Taken = $false
            }
        }
        $summary.eye_readbacks = @()
    }
    while ((Get-Date) -lt $holdEnd) {
        Start-Sleep -Seconds 2
        if ($game.HasExited) { throw 'Darktide exited during the hold.' }
        # Only the Virtual Desktop path has a Quest and a streamer to sample.
        if (-not $midSampled -and $runtimeProfile -eq 'VDXR' -and (Get-Date) -ge $holdMid) {
            # The headset's wakefulness and the streamer's presence at the
            # hold's midpoint: a run whose headset slept sees less encoder
            # contention and is not comparable (16 September, hub-gpuprio-high1).
            # Guarded: never fails the run, records 'unknown' when adb or the
            # device is unavailable.
            $midSampled = $true
            $summary.headset_wakefulness_mid = 'unknown'
            try {
                $adbCandidate = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
                if (-not (Test-Path -LiteralPath $adbCandidate -PathType Leaf)) {
                    $adbCommand = Get-Command adb -ErrorAction SilentlyContinue
                    $adbCandidate = if ($adbCommand) { $adbCommand.Source } else { $null }
                }
                if ($adbCandidate) {
                    # The Quest is usually two transports (USB and Wi-Fi), and a
                    # bare `adb shell` refuses with "more than one device"; take
                    # the first authorized serial, preferring the USB one (no
                    # colon), as the preflight's transport resolver does.
                    $serials = @(& $adbCandidate devices 2>$null |
                        Select-String -Pattern '^(\S+)\s+device\s*$' |
                        ForEach-Object { $_.Matches[0].Groups[1].Value })
                    $serial = @($serials | Where-Object { $_ -notmatch ':' })[0]
                    if (-not $serial) { $serial = $serials[0] }
                    $adbArguments = @()
                    if ($serial) { $adbArguments = @('-s', $serial) }
                    $powerLines = @(& $adbCandidate @adbArguments shell dumpsys power 2>$null)
                    $wake = ($powerLines | Select-String -Pattern 'mWakefulness=(\w+)' | Select-Object -First 1)
                    if ($wake) { $summary.headset_wakefulness_mid = $wake.Matches[0].Groups[1].Value }
                    $summary.headset_serial_mid = $serial
                }
            } catch {}
            try {
                $summary.streamer_processes_mid = @(Get-Process -Name 'VirtualDesktop.Streamer' -ErrorAction SilentlyContinue).Count
            } catch {}
        }
        foreach ($readback in $readbackSchedule) {
            if ($readback.Taken -or (Get-Date) -lt $readback.At) { continue }
            $readback.Taken = $true
            $record = [ordered]@{ offset_seconds = $readback.Offset; served = $false; files = @() }
            try {
                foreach ($name in $readbackOutputs) {
                    Remove-Item -LiteralPath (Join-Path $env:TEMP $name) -ErrorAction SilentlyContinue
                }
                foreach ($request in $readbackRequests) {
                    Set-Content -LiteralPath $request -Value 'readback' -Encoding ascii
                }
                # The viewer polls each request four times a second and writes
                # its eyes on the next frame that can serve it.
                $deadline = (Get-Date).AddSeconds(20)
                while ((Get-Date) -lt $deadline -and
                        @($readbackRequests | Where-Object { Test-Path -LiteralPath $_ }).Count -gt 0) {
                    Start-Sleep -Milliseconds 250
                }
                $record.served = @($readbackRequests | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 0
                # A consumed request is not a written picture: the shared pair
                # comes with the next game frame, so wait for whole files.
                $shared = @($readbackOutputs | Where-Object { $_ -like '*shared-eye*' } | ForEach-Object { Join-Path $env:TEMP $_ })
                while ((Get-Date) -lt $deadline -and
                        @($shared | Where-Object { (Test-Path -LiteralPath $_) -and (Get-PpmReport $_).complete }).Count -lt $shared.Count) {
                    Start-Sleep -Milliseconds 250
                }
                foreach ($name in $readbackOutputs) {
                    $source = Join-Path $env:TEMP $name
                    if (-not (Test-Path -LiteralPath $source)) { continue }
                    $destination = Join-Path $OutputDirectory ("eye-{0}s-{1}" -f $readback.Offset, $name)
                    Copy-Item -LiteralPath $source -Destination $destination -Force
                    # The PPM's own header carries the size the viewer wrote, so
                    # the summary records what was captured, not an assumption.
                    $file = Get-PpmReport $destination
                    $file.Insert(0, 'name', (Split-Path $destination -Leaf))
                    $file.Insert(1, 'bytes', (Get-Item -LiteralPath $destination).Length)
                    $record.files += $file
                    Remove-Item -LiteralPath $source -ErrorAction SilentlyContinue
                }
                $record.shared_pair_complete = @($record.files | Where-Object { $_.name -like '*shared-eye*' -and $_.complete }).Count -eq 2
            } catch {
                $record.error = $_.Exception.Message
            }
            $summary.eye_readbacks += $record
        }
    }

    $summary.hold_finished_utc = (Get-Date).ToUniversalTime().ToString('o')
    if ($End -ne 'LeaveRunning') {
        if ($End -eq 'Quit') {
            Set-Content -LiteralPath $quitFile -Value 'quit' -Encoding ascii
        } else {
            $game.Refresh()
            $summary.close_message_sent = $game.CloseMainWindow()
        }
        $quitStart = Get-Date
        $exited = $game.WaitForExit($ExitTimeoutSeconds * 1000)
        $summary.exited = $exited
        $summary.exit_seconds = [math]::Round(((Get-Date) - $quitStart).TotalSeconds, 1)
        $gameEnded = $exited
        if ($exited) { $summary.exit_code = $game.ExitCode }
        else { throw "Darktide did not exit within $ExitTimeoutSeconds s of the quit request." }
    }
} catch {
    $summary.failure = [string]$_
} finally {
    foreach ($request in $readbackRequests) { Remove-Item -LiteralPath $request -ErrorAction SilentlyContinue }
    # The launcher step can fail after its click already started the game.
    if ($launched -and -not $game) { $game = Get-StartedGame; if ($game) { $summary.game_pid = $game.Id; $gameStarted = $game.StartTime } }
    if ($viewer) {
        Set-Content -LiteralPath $stopFile -Value 'stop' -Encoding ascii
        if (-not $viewer.WaitForExit(15000)) { $viewer.Kill(); $summary.viewer_killed = $true }
    }
    if ($game -and -not $game.HasExited) {
        if ($End -ne 'LeaveRunning') {
            $summary.fallback_close = Close-OwnedGame -Game $game -ForceStop:$ForceStopOnTimeout
            $gameEnded = $summary.fallback_close.exited
        }
        if (-not $gameEnded) {
            $summary.game_left_running = $true
            Write-Warning "Darktide (pid $($game.Id)) is still running."
        }
    }
    if (-not $summary.Contains('game_left_running')) { $summary.game_left_running = $false }
    if ($launched) {
        # The game stops its viewer, whose last log lines come after the game's,
        # and the launcher closes itself some seconds after the game.
        $deadline = (Get-Date).AddSeconds(40)
        while (-not $summary.game_left_running -and @(Get-ConflictingProcess -GameRoot $GameRoot).Count -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
        }
        $summary.still_running = @(Get-ConflictingProcess -GameRoot $GameRoot)
    }
    if ($psykhaniumRequest) { Clear-PsykhaniumLaunchRequest -Request $psykhaniumRequest }
    foreach ($path in $saved.Keys) {
        if ($null -ne $saved[$path]) { [IO.File]::WriteAllBytes($path, $saved[$path]) }
        elseif (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    $summary.flag_differences = @(Compare-FlagSnapshot -Before $flagsBefore -After (Get-FlagSnapshot $modRoot))
    $summary.flags_restored = $summary.flag_differences.Count -eq 0
    $files = [ordered]@{ console_log = $null; viewer_log = $null; viewer_error_log = $null; pimax_log = $null }
    if ($launched -and -not $consoleLog) {
        $consoleLog = Get-ChildItem $consoleRoot -File -ErrorAction SilentlyContinue |
            Where-Object { $_.CreationTime -ge $launchStart.AddSeconds(-5) } |
            Sort-Object CreationTime | Select-Object -Last 1
    }
    if ($consoleLog) {
        Start-Sleep -Seconds 2
        Copy-Item -LiteralPath $consoleLog.FullName -Destination (Join-Path $OutputDirectory 'console.log') -Force
        $files.console_log = 'console.log'
        $text = Read-SharedText $consoleLog.FullName
        $version = [regex]::Match($text, 'game_version = ([^\s<]+)')
        if ($version.Success) { $summary.game_version = $version.Groups[1].Value }
        $summary.mission = (Get-SceneProgress -Text $text -Scene $Scene).Mission
        $summary.mod_run = Get-ModRunReport $text
        if ($game) { $summary.load_seconds = Get-LoadTimeline -Text $text -ProcessStartUtc $gameStarted.ToUniversalTime() }
        $summary.log_errors = Get-LogErrorReport -Text $text -EarlierTexts @(
            Get-ChildItem $consoleRoot -Filter '*.log' -File |
                Where-Object { $_.CreationTime -lt $consoleLog.CreationTime } |
                ForEach-Object { Read-SharedText $_.FullName })
        $crash = [regex]::Match($text, '<<Crash>>([^\r\n]*)')
        $summary.console_log = $consoleLog.Name
        $summary.crash = $crash.Success
        if ($crash.Success) {
            $summary.crash_line = $crash.Groups[1].Value.Trim()
            $summary.crash_shutdown = [bool]([regex]::Match($text, 'shutdown = true').Success)
        }
        $quit = [regex]::Match($text, 'DARKTIDEVR_SESSION quit_requested source=flag route=(\S+)')
        if ($quit.Success) { $summary.quit_route = $quit.Groups[1].Value }
        if ($ChatCycles -gt 0) {
            $summary.chat_actions = @([regex]::Matches($text, 'DARKTIDEVR_SESSION (?:chat|probe)_(open|close|\w+_on|\w+_off) ') | ForEach-Object { $_.Groups[1].Value }).Count
            $summary.chat_frame_spikes = @([regex]::Matches($text, 'DARKTIDEVR_SESSION frame_spike dt_ms=([0-9.]+) since_(\w+)_ms=([0-9.]+)') |
                ForEach-Object { '{0} {1}ms after {2}' -f $_.Groups[1].Value, $_.Groups[3].Value, $_.Groups[2].Value })
        }
    }
    # viewer.log is the viewer's full log wherever this install writes it.
    $ownLog = Get-Item -LiteralPath $installedViewerLog -ErrorAction SilentlyContinue
    if ($ownLog -and $ownLog.LastWriteTime -ge $runStart) {
        Copy-Item -LiteralPath $installedViewerLog -Destination (Join-Path $OutputDirectory 'viewer.log') -Force
    }
    if ($game) {
        $viewerLog = Join-Path $viewerLogRoot "viewer-$($game.Id).log"
        if (Test-Path -LiteralPath $viewerLog) {
            # Without the xr_log flag this file is the full log, not the errors.
            $name = if (Test-Path -LiteralPath (Join-Path $OutputDirectory 'viewer.log')) { 'viewer-error.log' } else { 'viewer.log' }
            Copy-Item -LiteralPath $viewerLog -Destination (Join-Path $OutputDirectory $name) -Force
        }
    }
    foreach ($entry in @(@('viewer_log', 'viewer.log'), @('viewer_error_log', 'viewer-error.log'))) {
        if (Test-Path -LiteralPath (Join-Path $OutputDirectory $entry[1])) { $files[$entry[0]] = $entry[1] }
    }
    if ($launched -and $runtimeProfile -eq 'Pimax') {
        try {
            $summary.pimax_lines = Copy-PimaxServiceLines -LogRoot $pimaxLogRoot -From $launchStart -To (Get-Date) `
                -Destination (Join-Path $OutputDirectory 'pimax.log')
            if ($summary.pimax_lines) { $files.pimax_log = 'pimax.log' }
        } catch { $summary.pimax_error = [string]$_ }
    }
    if ($files.viewer_log) {
        try {
            $viewerText = Read-SharedText (Join-Path $OutputDirectory 'viewer.log')
            $pimaxTexts = @(if ($runtimeProfile -eq 'Pimax') {
                Get-ChildItem -LiteralPath $pimaxLogRoot -Filter 'pvr_srv_log_*.txt' -File | Sort-Object Name |
                    Select-Object -Last 1 | ForEach-Object { Read-SharedText $_.FullName }
            })
            $summary.headset = Get-HeadsetReport -ViewerText $viewerText -PimaxTexts $pimaxTexts -From $launchStart -To (Get-Date)
            $summary.headset.pimax_service_running = [bool](Get-Process pi_server -ErrorAction SilentlyContinue)
        } catch { $summary.headset_error = [string]$_ }
    }
    if ($files.console_log) {
        $summary.performance = Invoke-SessionPerformance -Folder $OutputDirectory -Script (Join-Path $PSScriptRoot 'summarize-session.py')
        if ($summary.performance.error) { Write-Warning "No performance record: $($summary.performance.error)" }
    }
    $summary.files = $files
    # After the game has closed, so the conversion does not load a running one.
    $summary.pictures = @(foreach ($ppm in @(Get-ChildItem -LiteralPath $OutputDirectory -Filter 'eye-*.ppm' -File | Sort-Object Name)) {
        try {
            $png = [IO.Path]::ChangeExtension($ppm.FullName, '.png')
            & (Join-Path $PSScriptRoot 'convert-eye-readback.ps1') -Path $ppm.FullName -OutputPath $png | Out-Null
            Split-Path $png -Leaf
        } catch { $summary.picture_error = [string]$_ }
    })
    # A fault after the engine's own log ends never reaches the game's crash
    # handler; Windows Error Reporting records it instead.
    if ($game -and $summary.Contains('exit_code') -and $summary.exit_code -ne 0) {
        $events = @(Get-WinEvent -FilterHashtable @{LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $launchStart} -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -match 'Darktide\.exe' -and $_.Message -match ('0x{0:x}' -f $game.Id) })
        if ($events) {
            $offset = [regex]::Match($events[0].Message, 'Fault offset: (0x[0-9a-fA-F]+)')
            $module = [regex]::Match($events[0].Message, 'Faulting module name: ([^,\r\n]+)')
            $summary.wer_fault = ('{0}+{1}' -f $module.Groups[1].Value.Trim(), $offset.Groups[1].Value)
        }
    }
    $summary.finished_utc = (Get-Date).ToUniversalTime().ToString('o')
    Write-Summary
}
$summary | ConvertTo-Json -Depth 6
if ($summary.Contains('failure')) { exit 1 }
