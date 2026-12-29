# Runs a script that refuses to work while Darktide runs, and answers that one
# question itself: no game, or a game when DTVR_TEST_GAME_RUNS is set. The test
# uses files of its own, so a real game beside it does not matter. A function
# wins over the cmdlet; the script under test is the shipped one, unchanged.
param([Parameter(Mandatory)][string] $Script, [Parameter(ValueFromRemainingArguments)][object[]] $Rest)
function Get-Process {
    [CmdletBinding()] param([Parameter(Position = 0)][string[]] $Name)
    if ("$Name" -ne 'Darktide') { throw "Unexpected process query: $Name" }
    if ($env:DTVR_TEST_GAME_RUNS) { [pscustomobject]@{ ProcessName = 'Darktide' } }
}
$named = @{}
for ($i = 0; $i -lt $Rest.Count; $i += 2) { $named[$Rest[$i].TrimStart('-')] = $Rest[$i + 1] }
# As with -File: a throw ends this process with 1, everything else with 0. The
# exit code of a tool the script called earlier is not the script's result.
& $Script @named
exit 0
