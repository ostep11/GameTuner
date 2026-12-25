# MonitorSpecs.ps1 - what is known about each monitor model: rated brightness from
# data\monitors.json, and the colour points the monitor reports about itself (EDID).
# Both are factory figures, not measurements of the screen on the desk.

# share of full brightness a monitor still gives at brightness 0 (typical, not measured)
$script:GtBacklightFloor = 0.25

# colour points and gamma from the first 128 bytes of an EDID block
function ConvertFrom-GtEdid([byte[]]$b) {
    if (-not $b -or $b.Length -lt 35) { return $null }
    $lo = [int]$b[25]; $hi = [int]$b[26]
    $v = @()
    $parts = @(@(27, 6, $lo), @(28, 4, $lo), @(29, 2, $lo), @(30, 0, $lo), @(31, 6, $hi), @(32, 4, $hi), @(33, 2, $hi), @(34, 0, $hi))
    foreach ($p in $parts) { $v += ((([int]$b[$p[0]] -shl 2) -bor (($p[2] -shr $p[1]) -band 3)) / 1024.0) }
    foreach ($y in 1, 3, 5, 7) { if ($v[$y] -le 0.01) { return $null } }
    return [pscustomobject]@{
        Gamma = ([int]$b[23] + 100) / 100.0
        Red = @($v[0], $v[1]); Green = @($v[2], $v[3]); Blue = @($v[4], $v[5]); White = @($v[6], $v[7])
    }
}

# 'DISPLAY#SPT099D#instance#...' is how Windows names the monitor; the EDID sits in the registry
function Get-GtEdid([string]$devicePath) {
    $p = $devicePath -split '#'
    if ($p.Count -lt 3) { return $null }
    try {
        $key = "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$($p[1])\$($p[2])\Device Parameters"
        return (ConvertFrom-GtEdid ([byte[]](Get-ItemProperty -LiteralPath $key -Name EDID -ErrorAction Stop).EDID))
    } catch { return $null }
}

function Get-GtModelSpec([string]$modelId) {
    if (-not $modelId) { return $null }
    try {
        $db = Get-Content -LiteralPath (Join-Path $script:Root 'data\monitors.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        return $db.$modelId
    } catch { return $null }
}

# the brightness setting that should give the same light output on a different model
function Get-GtMatchedBrightness([int]$cur, [int]$fromMax, [double]$fromNits, [double]$toNits, [int]$toMax) {
    $f = $script:GtBacklightFloor
    $light = $fromNits * ($f + (1 - $f) * $cur / $fromMax)
    $share = ($light / $toNits - $f) / (1 - $f)
    $share = [math]::Min([math]::Max($share, 0.0), 1.0)
    return [int][math]::Round($share * $toMax, [MidpointRounding]::AwayFromZero)
}

# how far apart two monitors say their white is (distance on the CIE xy chart)
function Get-GtWhiteGap($main, $target) {
    if (-not $main -or -not $target) { return 0.0 }
    $dx = $main.White[0] - $target.White[0]; $dy = $main.White[1] - $target.White[1]
    return [math]::Sqrt($dx * $dx + $dy * $dy)
}

# factors for red, green and blue that move the target's white onto the main monitor's white.
# 1,1,1 when the two agree closely or either monitor does not report its colours.
function Get-GtWhiteCorrection($main, $target) {
    if ((Get-GtWhiteGap $main $target) -lt 0.004) { return @(1.0, 1.0, 1.0) }
    # columns: XYZ of each primary of the target
    $c = @()
    foreach ($p in $target.Red, $target.Green, $target.Blue) { $c += , @(($p[0] / $p[1]), 1.0, ((1 - $p[0] - $p[1]) / $p[1])) }
    $det = {
        param($a, $b, $d)
        $a[0] * ($b[1] * $d[2] - $d[1] * $b[2]) - $b[0] * ($a[1] * $d[2] - $d[1] * $a[2]) + $d[0] * ($a[1] * $b[2] - $b[1] * $a[2])
    }
    $solve = {
        param($white)
        $w = @(($white[0] / $white[1]), 1.0, ((1 - $white[0] - $white[1]) / $white[1]))
        $all = & $det $c[0] $c[1] $c[2]
        @(((& $det $w $c[1] $c[2]) / $all), ((& $det $c[0] $w $c[2]) / $all), ((& $det $c[0] $c[1] $w) / $all))
    }
    $want = @(& $solve $main.White)
    $have = @(& $solve $target.White)
    $lin = @(0, 1, 2 | ForEach-Object { $want[$_] / $have[$_] })
    $top = ($lin | Measure-Object -Maximum).Maximum
    # gain settings act on the signal before the gamma curve
    return @($lin | ForEach-Object { [math]::Pow([math]::Max($_ / $top, 0.0), 1.0 / $target.Gamma) })
}

# one line per thing that went into the suggestions, shown to the user
function Get-GtMatchFactors($monitors, $main) {
    $lines = @()
    if (-not $main) { return '' }
    foreach ($t in @($monitors | Where-Object { $_.Number -ne $main.Number })) {
        if (-not $main.Spec -or -not $t.Spec) { $lines += "$($t.Name): no published brightness for this pair, so the brightness number is copied." }
        else {
            $note = "$($t.Name): brightness worked out from $($main.Spec.nits) and $($t.Spec.nits) nit ratings"
            if (-not $t.Spec.sure) { $note += ' (exact variant unknown)' }
            $lines += "$note."
        }
        if ($main.Edid -and $t.Edid) {
            if ((Get-GtWhiteGap $main.Edid $t.Edid) -lt 0.004) { $lines += "$($t.Name) and $($main.Name) report the same white, so no tint correction." }
            else { $lines += "$($t.Name): red, green and blue corrected for its reported white." }
        }
    }
    return (@($lines | Select-Object -Unique) -join ' ')
}
