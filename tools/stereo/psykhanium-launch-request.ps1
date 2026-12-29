# A launch owns one request. Never restore an older automation command, and
# never let delayed cleanup delete a newer launch's still-armed request.
#   enter         through the hub and the training ground's menu
#   enter_direct  from character select straight into the range; the mod goes
#                 on with the hub route when something forbids that
# The mod reads the request once, while it loads, and ignores one older than
# 30 minutes, so write it immediately before the game starts.
function Set-PsykhaniumLaunchRequest {
    param(
        [Parameter(Mandatory)][string] $GameRoot,
        [Parameter(Mandatory)][ValidateSet('enter','enter_direct','disabled')][string] $Action
    )
    $path = Join-Path $GameRoot 'mods\darktidevr\darktidevr_enter_psykhanium.flag'
    $content = "$Action`nlaunch_id=$([guid]::NewGuid().ToString('N'))`narmed_utc=$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())"
    Set-Content -LiteralPath $path -Value $content -Encoding ascii
    [pscustomobject]@{ Path = $path; Content = $content }
}

function Clear-PsykhaniumLaunchRequest {
    param([Parameter(Mandatory)] $Request)
    if (-not (Test-Path -LiteralPath $Request.Path -PathType Leaf)) { return }
    $current = (Get-Content -LiteralPath $Request.Path -Raw).Trim()
    if ($current -eq $Request.Content -or $current -eq 'consumed') {
        Remove-Item -LiteralPath $Request.Path -Force
    }
}
