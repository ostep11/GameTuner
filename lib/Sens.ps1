# Sens.ps1 - mouse sensitivity maths. yaw = degrees the view turns per mouse count at sensitivity 1.
# Values are the ones the community converters use; they match a hip-fire 360 turn only.
$script:GtSensGames = @(
    [pscustomobject]@{ Id = 'apex';   Name = 'Apex Legends';      Yaw = 0.022 }
    [pscustomobject]@{ Id = 'r6';     Name = 'Rainbow Six Siege'; Yaw = 0.00572957795 }
    [pscustomobject]@{ Id = 'cod';    Name = 'Call of Duty';      Yaw = 0.0066 }
)

function Get-GtSensGame([string]$id) { return ($script:GtSensGames | Where-Object { $_.Id -eq $id } | Select-Object -First 1) }

# centimetres of mouse travel for one full 360 turn
function Get-GtCm360([double]$dpi, [double]$sens, [double]$yaw) {
    if ($dpi -le 0 -or $sens -le 0) { return 0.0 }
    return (360.0 * 2.54) / ($dpi * $sens * $yaw)
}

# the in-game sensitivity that gives that cm/360 at the same DPI
function Get-GtSensForCm([double]$dpi, [double]$cm, [double]$yaw) {
    if ($dpi -le 0 -or $cm -le 0) { return 0.0 }
    return (360.0 * 2.54) / ($dpi * $cm * $yaw)
}

function Get-GtSensSaved {
    $p = Join-Path (Get-GtDataDir) 'sens.json'
    $d = [pscustomobject]@{ Dpi = 800; Game = 'apex'; Sens = 1.5 }
    if (Test-Path -LiteralPath $p) {
        try {
            $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.Dpi) { $d.Dpi = [double]$j.Dpi }
            if ($j.Game) { $d.Game = "$($j.Game)" }
            if ($j.Sens) { $d.Sens = [double]$j.Sens }
        } catch { }
    }
    return $d
}

function Save-GtSens($d) {
    $d | ConvertTo-Json | Set-Content -LiteralPath (Join-Path (Get-GtDataDir) 'sens.json') -Encoding UTF8
}
