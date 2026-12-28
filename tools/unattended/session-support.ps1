# Logic of run-darktide-session.ps1 that needs neither the game nor a headset.
# Dot-sourced by the runner and by tests/tooling/test-unattended-session.ps1;
# loading it has no side effects. Runs on Windows PowerShell 5.1 and later.

# Windows PowerShell started from PowerShell 7 inherits its module path and then
# lacks Get-FileHash.
Import-Module (Join-Path $PSHOME 'Modules/Microsoft.PowerShell.Utility/Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop

# The game and Pimax keep their logs open for writing while a run reads them.
function Read-SharedText([Parameter(Mandatory)][string] $Path) {
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $reader = New-Object IO.StreamReader($stream)
        return $reader.ReadToEnd()
    } finally { $stream.Dispose() }
}

# Processes that mean somebody is already playing. "Launcher" is a common
# executable name, so only the one inside this installation counts; one whose
# path cannot be read is reported rather than assumed harmless.
function Get-ConflictingProcess {
    param([Parameter(Mandatory)][string] $GameRoot, [object[]] $Processes)
    if (-not $PSBoundParameters.ContainsKey('Processes')) {
        $Processes = @(Get-Process Darktide, Launcher, darktidevr-xr-harness -ErrorAction SilentlyContinue)
    }
    foreach ($process in $Processes) {
        if ($process.ProcessName -eq 'Launcher') {
            $path = try { $process.Path } catch { $null }
            if ($path -and -not $path.StartsWith($GameRoot.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
        }
        '{0} (pid {1})' -f $process.ProcessName, $process.Id
    }
}

# Readback times as whole seconds, from an array or from one "10,20" string.
# A time the hold cannot reach is refused before anything starts.
function ConvertTo-ReadbackOffset {
    param([string[]] $Values = @(), [Parameter(Mandatory)][int] $HoldSeconds)
    $offsets = foreach ($part in @($Values | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })) {
        if ($part -notmatch '^\d{1,4}$' -or [int]$part -ge $HoldSeconds) {
            throw "Eye readback time '$part' is not a number of seconds inside the $HoldSeconds s hold."
        }
        [int]$part
    }
    return @($offsets | Sort-Object -Unique)
}

# Every *.flag below the installed mod, by relative path and content hash.
function Get-FlagSnapshot([Parameter(Mandatory)][string] $ModRoot) {
    $snapshot = @{}
    $root = (Resolve-Path -LiteralPath $ModRoot).Path.TrimEnd('\')
    foreach ($file in @(Get-ChildItem -LiteralPath $root -Filter '*.flag' -File -Recurse)) {
        $snapshot[$file.FullName.Substring($root.Length + 1)] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }
    return $snapshot
}

function Compare-FlagSnapshot {
    param([Parameter(Mandatory)][hashtable] $Before, [Parameter(Mandatory)][hashtable] $After)
    foreach ($name in @(@($Before.Keys) + @($After.Keys) | Sort-Object -Unique)) {
        if (-not $After.ContainsKey($name)) { "missing: $name" }
        elseif (-not $Before.ContainsKey($name)) { "left behind: $name" }
        elseif ($Before[$name] -ne $After[$name]) { "changed: $name" }
    }
}

# What the console log says about the requested scene. Psykhanium counts only
# when the mod confirmed the shooting range AND the loading screen has gone:
# the confirmation can precede the first playable frame by several seconds.
function Get-SceneProgress {
    param([AllowEmptyString()][AllowNull()][string] $Text, [Parameter(Mandatory)][ValidateSet('Title', 'Hub', 'Psykhanium')][string] $Scene)
    $progress = [pscustomobject]@{ Reached = $false; Blocked = $null; Mission = $null }
    if (-not $Text) { return $progress }
    $missions = [regex]::Matches($Text, 'mission_name\((\w+)\)')
    $loaded = $Text
    if ($missions.Count) {
        $last = $missions[$missions.Count - 1]
        $progress.Mission = $last.Groups[1].Value
        $loaded = $Text.Substring($last.Index)
    }
    $running = $loaded.Contains('GameplayStateInit -> GameplayStateRun')
    switch ($Scene) {
        'Title' { $progress.Reached = $Text.Contains('Entering Game State StateTitle') }
        'Hub' { $progress.Reached = $running }
        'Psykhanium' {
            $pass = [regex]::Match($Text, 'DARKTIDEVR_PSYKHANIUM result=pass (?:route=\S+ )?game_mode=\S+ mission=(\S+)')
            $progress.Reached = $pass.Success -and $pass.Groups[1].Value -eq 'tg_shooting_range' -and
                $progress.Mission -eq 'tg_shooting_range' -and $running
            $blocked = [regex]::Match($Text, 'DARKTIDEVR_PSYKHANIUM blocked ([^\r\n]+)')
            if ($blocked.Success) { $progress.Blocked = $blocked.Groups[1].Value.Trim() }
        }
    }
    return $progress
}

# What the mod itself says about the run: who continued the title, how the range
# was entered, how the region measurement went, and every answer of the lock for
# synthetic input. Without synthetic input the lock writes nothing.
function Get-ModRunReport([AllowEmptyString()][AllowNull()][string] $Text) {
    $first = { param($pattern) $m = [regex]::Match([string]$Text, $pattern); if ($m.Success) { $m.Groups[1].Value.Trim() } }
    $report = [ordered]@{
        title_continue = & $first 'DARKTIDEVR_TITLE continue ([^\r\n]+)'
        psykhanium_route = $null
        psykhanium_fallback = & $first 'DARKTIDEVR_PSYKHANIUM route=direct fallback=hub reason=([^\r\n]+)'
        psykhanium_ignored = & $first 'DARKTIDEVR_PSYKHANIUM ignored reason=([^\r\n]+)'
        region_ping = $null
        synthetic_input = @([regex]::Matches([string]$Text, 'DARKTIDEVR_SYNTHETIC_INPUT ([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value.Trim() })
    }
    $pass = [regex]::Match([string]$Text, 'DARKTIDEVR_PSYKHANIUM result=pass (?:route=(\S+) )?game_mode=')
    if ($pass.Success) { $report.psykhanium_route = if ($pass.Groups[1].Success) { $pass.Groups[1].Value } else { 'hub' } }
    $ping = & $first 'DARKTIDEVR_REGION_PING ([^\r\n]+)'
    if ($ping) {
        $report.region_ping = [ordered]@{}
        foreach ($pair in [regex]::Matches($ping, '(\w+)=(\S+)')) {
            $value = $pair.Groups[2].Value
            $report.region_ping[$pair.Groups[1].Value] = if ($value -match '^\d+$') { [int]$value } else { $value }
        }
    }
    return $report
}

# Writes performance.json and performance.txt beside the logs. Never throws: a
# run is evidence with or without its summary.
function Invoke-SessionPerformance {
    param([Parameter(Mandatory)][string] $Folder, [Parameter(Mandatory)][string] $Script, [string[]] $Python = @('py', 'python', 'python3'))
    $lastError = 'Python 3 was not found.'
    foreach ($name in $Python) {
        $command = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $command) { continue }
        try {
            # Native stderr must not end a script that runs with Stop.
            $ErrorActionPreference = 'Continue'
            $output = @(& $command.Source -I $Script $Folder 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $Folder 'performance.json'))) {
                return [ordered]@{ file = 'performance.json'; error = $null }
            }
            $lastError = "exit $LASTEXITCODE`: $(@($output | Select-Object -Last 1))"
        } catch { $lastError = [string]$_ }
    }
    [ordered]@{ file = $null; error = $lastError }
}

# Mod errors ("[MOD][name][ERROR]") and engine errors ("error: ..."), with
# times, ids and numbers removed so the same fault in two runs compares equal.
function Get-LogErrorSignature([AllowEmptyString()][AllowNull()][string] $Text) {
    if (-not $Text) { return }
    foreach ($match in [regex]::Matches($Text, '(?m)^\d\d:\d\d:\d\d\.\d+ +((?:\[[^\]\r\n]*\] ?)*\[ERROR\][^\r\n]*|error:[^\r\n]*)')) {
        $line = $match.Groups[1].Value -replace '[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', '<id>'
        $line = $line -replace '0x[0-9a-fA-F]+', '<n>' -replace '\d+(?:\.\d+)?', '<n>'
        $kind = if ($line.StartsWith('error:')) { 'engine' } else { 'mod' }
        [pscustomobject]@{ Kind = $kind; Signature = ($line -replace '\s+', ' ').Trim() }
    }
}

# Counts for one run, plus the signatures no earlier log contains. The total is
# reported beside the new ones: an old broken build's log must not be able to
# hide the same fault coming back.
function Get-LogErrorReport {
    param([AllowEmptyString()][AllowNull()][string] $Text, [string[]] $EarlierTexts = @())
    $errors = @(Get-LogErrorSignature $Text)
    $known = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($earlier in $EarlierTexts) {
        foreach ($entry in @(Get-LogErrorSignature $earlier)) { [void]$known.Add($entry.Signature) }
    }
    [ordered]@{
        mod_errors = @($errors | Where-Object { $_.Kind -eq 'mod' }).Count
        engine_errors = @($errors | Where-Object { $_.Kind -eq 'engine' }).Count
        earlier_logs_compared = @($EarlierTexts).Count
        new_errors = @($errors | Where-Object { -not $known.Contains($_.Signature) } |
            Group-Object Signature | ForEach-Object { [ordered]@{ count = $_.Count; text = $_.Name } })
    }
}

# Pimax service lines about the rendering rate and the viewer connecting, for
# the time of the run. The service stamps local time and starts a new file when
# it restarts.
function Copy-PimaxServiceLines {
    param([Parameter(Mandatory)][string] $LogRoot, [Parameter(Mandatory)][datetime] $From,
        [Parameter(Mandatory)][datetime] $To, [Parameter(Mandatory)][string] $Destination)
    if (-not (Test-Path -LiteralPath $LogRoot -PathType Container)) { return 0 }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $lines = New-Object 'Collections.Generic.List[string]'
    # The open file's modification time can lag; its creation cannot be after the run.
    $files = @(Get-ChildItem -LiteralPath $LogRoot -Filter 'pvr_srv_log_*.txt' -File |
        Where-Object { $_.CreationTime -le $To } | Sort-Object Name | Select-Object -Last 3)
    foreach ($file in $files) {
        foreach ($match in [regex]::Matches((Read-SharedText $file.FullName),
                '(?m)^\[(\d\d-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3})\][^\r\n]*(?:rendering fps|client darktidevr)[^\r\n]*')) {
            $stamp = [datetime]::ParseExact($match.Groups[1].Value, 'yy-MM-dd HH:mm:ss.fff', $culture)
            if ($stamp -ge $From -and $stamp -le $To) { $lines.Add($match.Value) }
        }
    }
    if ($lines.Count) { [IO.File]::WriteAllLines($Destination, $lines) }
    return $lines.Count
}

# Reads a binary PPM's header and samples its brightness. Complete is false
# while the viewer is still writing. HalfBlack marks the fault where the game
# fills one side of the eye only; it does not replace looking at the picture.
function Get-PpmReport([Parameter(Mandatory)][string] $Path) {
    $report = [ordered]@{ width = 0; height = 0; complete = $false; left_luma = $null; right_luma = $null; half_black = $null; black = $null }
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $head = New-Object byte[] 64
        $read = $stream.Read($head, 0, 64)
        $match = [regex]::Match([Text.Encoding]::ASCII.GetString($head, 0, $read), '^P6\s+(\d+)\s+(\d+)\s+255\s')
        if (-not $match.Success) { return $report }
        $width = [int]$match.Groups[1].Value; $height = [int]$match.Groups[2].Value
        $report.width = $width; $report.height = $height
        $report.complete = $stream.Length -eq $match.Length + [long]$width * $height * 3
        if (-not $report.complete) { return $report }
        $sum = @(0.0, 0.0); $count = @(0, 0)
        $row = New-Object byte[] ($width * 3)
        for ($y = 0; $y -lt 48; $y++) {
            $stream.Position = $match.Length + [long][math]::Floor(($y + 0.5) * $height / 48) * $width * 3
            [void]$stream.Read($row, 0, $row.Length)
            for ($x = 0; $x -lt 64; $x++) {
                $i = [int][math]::Floor(($x + 0.5) * $width / 64) * 3
                $half = if ($x -lt 32) { 0 } else { 1 }
                $sum[$half] += 0.2126 * $row[$i] + 0.7152 * $row[$i + 1] + 0.0722 * $row[$i + 2]
                $count[$half]++
            }
        }
        $report.left_luma = [math]::Round($sum[0] / $count[0], 1)
        $report.right_luma = [math]::Round($sum[1] / $count[1], 1)
        $dark = [math]::Min($report.left_luma, $report.right_luma)
        $bright = [math]::Max($report.left_luma, $report.right_luma)
        $report.half_black = $dark -lt 1 -and $bright -ge 4
        $report.black = $bright -lt 1
    } finally { $stream.Dispose() }
    return $report
}

# Ends a game this run started and that outlived its quit request: the window's
# close message, repeated because a loading game can miss one. A forced stop
# happens only on explicit request; otherwise the game stays and the caller
# reports it.
function Close-OwnedGame {
    param([Parameter(Mandatory)] $Game, [int] $TimeoutSeconds = 60, [int] $RetrySeconds = 15, [switch] $ForceStop)
    $result = [ordered]@{ close_message_sent = $false; exited = $false; forced = $false }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $Game.Refresh()
        if ($Game.HasExited) { $result.exited = $true; return $result }
        if ($Game.CloseMainWindow()) { $result.close_message_sent = $true }
        $wait = [math]::Max(1, [math]::Min($RetrySeconds, ($deadline - (Get-Date)).TotalSeconds))
        if ($Game.WaitForExit([int]($wait * 1000))) { $result.exited = $true; return $result }
    } while ((Get-Date) -lt $deadline)
    if ($ForceStop) {
        $Game.Kill()
        $result.forced = $true
        $result.exited = $Game.WaitForExit(15000)
    }
    return $result
}

# Which build the run measured. The installed mod carries no revision of its
# own, so: hashes of what is installed, and whether its Lua is the Lua of the
# checkout this runner belongs to.
function Get-InstalledModIdentity {
    param([Parameter(Mandatory)][string] $ModRoot, [Parameter(Mandatory)][string] $RepoRoot, $Checkout)
    $relative = 'scripts\mods\darktidevr'
    $installed = @(Get-ChildItem -LiteralPath (Join-Path $ModRoot $relative) -Filter '*.lua' -File | Sort-Object Name)
    $same = $installed.Count -gt 0
    $lines = foreach ($file in $installed) {
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        $source = Join-Path $RepoRoot "mods\darktidevr\$relative\$($file.Name)"
        if (-not (Test-Path -LiteralPath $source) -or (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $hash) { $same = $false }
        "$($file.Name) $hash"
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $luaHash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes((@($lines) -join "`n"))) | ForEach-Object { $_.ToString('x2') }) }
    finally { $sha.Dispose() }
    $identity = [ordered]@{
        lua_sha256 = $luaHash
        lua_matches_checkout = $same
        checkout_commit = if ($Checkout -and $Checkout.available) { $Checkout.head } else { $null }
        checkout_dirty = if ($Checkout -and $Checkout.available) { $Checkout.dirty } else { $null }
    }
    foreach ($entry in @(@('native_sha256', 'bin\darktidevr_native_capture.dll'), @('viewer_sha256', 'bin\darktidevr-xr-harness.exe'))) {
        $path = Join-Path $ModRoot $entry[1]
        $identity[$entry[0]] = if (Test-Path -LiteralPath $path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() } else { $null }
    }
    return $identity
}

# Seconds from the start of the game process to each step of the load. The log
# stamps UTC time of day only, and a state change carries the stamp of the line
# above it. The hub is the first world, so the range is looked for after it.
function Get-LoadTimeline {
    param([AllowEmptyString()][AllowNull()][string] $Text, [Parameter(Mandatory)][datetime] $ProcessStartUtc)
    $timeline = [ordered]@{ title = $null; main_menu = $null; state_loading = $null; matchmaker_preferredreef = $null
        hub_level_request = $null; hub_gameplay_run = $null; range_request = $null; range_gameplay_run = $null }
    if (-not $Text) { return $timeline }
    $seconds = $null
    foreach ($line in ($Text -split '\r?\n')) {
        if ($line -match '^(\d\d):(\d\d):(\d\d\.\d+) ') {
            $ofDay = [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [double]::Parse($Matches[3], [Globalization.CultureInfo]::InvariantCulture)
            $seconds = $ofDay - $ProcessStartUtc.TimeOfDay.TotalSeconds
            if ($seconds -lt -43200) { $seconds += 86400 }
        }
        if ($null -eq $seconds) { continue }
        $step = $null
        if ($line.Contains('Entering Game State StateTitle')) { $step = 'title' }
        elseif ($line.Contains('Entering Game State StateMainMenu')) { $step = 'main_menu' }
        elseif ($line.Contains('Entering Game State StateLoading')) { $step = 'state_loading' }
        elseif ($line.Contains('/matchmaker/preferredreef')) { $step = 'matchmaker_preferredreef' }
        elseif ($line.Contains('Loading hub level')) { $step = 'hub_level_request' }
        elseif ($line -match '\[_start_loading\].*mission_name\(tg_shooting_range\)') { $step = 'range_request' }
        elseif ($line.Contains('GameplayStateInit -> GameplayStateRun')) {
            $step = if ($null -ne $timeline.range_request) { 'range_gameplay_run' } else { 'hub_gameplay_run' }
        }
        if ($step -and $null -eq $timeline[$step]) { $timeline[$step] = [math]::Round($seconds, 1) }
    }
    return $timeline
}

# Headset and controller state of the run. OpenXR gives controller input only
# in the focused state (5), and Pimax reaches it only while the headset is worn,
# so no input in the viewer log does not by itself mean the controllers were
# off. The Pimax service log says that: receivers report each controller
# connecting and disconnecting. It names receivers, not hands.
function Get-HeadsetReport {
    param([AllowEmptyString()][AllowNull()][string] $ViewerText, [string[]] $PimaxTexts = @(),
        [Parameter(Mandatory)][datetime] $From, [Parameter(Mandatory)][datetime] $To)
    $value = { param($name) $m = [regex]::Match([string]$ViewerText, "(?m)^openxr\.$name=([^\r\n]*)"); if ($m.Success) { $m.Groups[1].Value.Trim() } }
    $number = { param($name) $text = & $value $name; if ($text -match '^\d+$') { [int]$text } }
    $states = @([regex]::Matches([string]$ViewerText, '(?m)^openxr\.session_state=(\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    $report = [ordered]@{
        runtime = & $value 'runtime_name'
        headset = & $value 'system_name'
        headset_available = (& $value 'system') -eq 'hmd-available'
        session_states = $states
        # 5 = focused: worn. 4 = visible: rendered, but no controller input.
        session_focused = $states -contains 5
        controller_samples = & $number 'controller_samples'
    }
    foreach ($hand in 'left', 'right') {
        $bound = [regex]::Match([string]$ViewerText, "(?m)^openxr\.controller_profile hand=$hand profile=(\S+)")
        $report["controller_$hand"] = [ordered]@{
            profile = if ($bound.Success) { $bound.Groups[1].Value } else { $null }
            tracked_frames = & $number "controller_${hand}_aim_tracked_frames"
            input_active_frames = & $number "controller_${hand}_thumbstick_active_frames"
        }
    }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $receivers = @{}; $atLaunch = $null; $changes = 0; $known = $false
    foreach ($text in $PimaxTexts) {
        # A restarted service rediscovers its controllers from nothing.
        $receivers = @{}
        foreach ($match in [regex]::Matches([string]$text, '(?m)^\[(\d\d-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3})\][^\r\n]*lightHouse:\S+: (Connected to|Disconnected from) receiver (\w+)')) {
            $known = $true
            $stamp = [datetime]::ParseExact($match.Groups[1].Value, 'yy-MM-dd HH:mm:ss.fff', $culture)
            if ($stamp -gt $To) { break }
            if ($stamp -ge $From) {
                if ($null -eq $atLaunch) { $atLaunch = $receivers.Count }
                $changes++
            }
            if ($match.Groups[2].Value -eq 'Connected to') { $receivers[$match.Groups[3].Value] = $true }
            else { $receivers.Remove($match.Groups[3].Value) }
        }
    }
    if ($known -and $null -eq $atLaunch) { $atLaunch = $receivers.Count }
    $report.pimax_controllers_on = if ($known) {
        [ordered]@{ at_launch = $atLaunch; at_end = $receivers.Count; changes_during_run = $changes }
    } else { $null }
    return $report
}

# The command the Fatshark launcher last used for this installation, so a
# direct start is the same start without the launcher's window. The log is
# trusted only for a plain option list and this very executable; otherwise the
# known 1.14 arguments apply. Nothing is added: whether anti-cheat runs is the
# launcher's decision, and if it last chose to use it, there is no direct start.
function Get-DirectStartCommand {
    param([Parameter(Mandatory)][string] $GameExe, [AllowEmptyString()][AllowNull()][string] $LauncherLog)
    $command = [ordered]@{ arguments = '-eac-untrusted --bundle-dir ../bundle --ini settings'; source = 'built-in' }
    $last = { param($pattern) $m = [regex]::Matches([string]$LauncherLog, $pattern); if ($m.Count) { $m[$m.Count - 1].Groups[1].Value.Trim() } }
    if ((& $last '\[Launch Game\] Using EAC: (\w+)') -eq 'True') {
        throw 'The launcher last started Darktide with Easy Anti-Cheat; start through the launcher.'
    }
    $executable = & $last '\[Launch Game\] Executable: ([^\r\n]+)'
    $arguments = & $last '\[Launch Game\] Arguments: ([^\r\n]+)'
    if ($executable -ieq $GameExe -and $arguments -cmatch '^(?:--?[a-z][a-z-]*(?: [a-z0-9_./]{1,40})?(?: |$))+$' -and $arguments -match '--bundle-dir ') {
        $command.arguments = $arguments
        $command.source = 'launcher log'
    }
    return $command
}

# Starts a program as the desktop would. A plain child process would inherit
# this shell's environment, and a game's crash dump carries its environment to
# the crash reporter; an automation shell can hold session tokens there.
function Start-FromDesktop {
    param([Parameter(Mandatory)][string] $FilePath, [string] $Arguments, [Parameter(Mandatory)][string] $WorkingDirectory)
    $window = 0
    $desktop = (New-Object -ComObject Shell.Application).Windows().FindWindowSW([ref]0, [ref]$null, 8, [ref]$window, 1)
    if (-not $desktop) { throw 'The Windows desktop is not available; a direct start needs a signed-in desktop session.' }
    $desktop.Document.Application.ShellExecute($FilePath, $Arguments, $WorkingDirectory, 'open', 1)
}

# Steam's own record of a signed-in client; the registry entry outlives a crash,
# so the process it names must exist.
function Test-SteamReady {
    param($ActiveProcess, [int[]] $SteamProcessIds)
    [bool]($ActiveProcess -and $ActiveProcess.ActiveUser -ne 0 -and $SteamProcessIds -contains [int]$ActiveProcess.pid)
}

# StateFlags 4 is "fully installed"; anything else is an update or a repair.
function Get-SteamInstallState([Parameter(Mandatory)][string] $ManifestText) {
    $app = (ConvertFrom-SteamKeyValues $ManifestText)['AppState']
    [ordered]@{ build_id = $app['buildid']; state_flags = [int]$app['StateFlags']; update_pending = $app['StateFlags'] -ne '4' }
}
