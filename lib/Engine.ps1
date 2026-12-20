# Engine.ps1 - game database, config parsing, optimizer, apply / backup / restore

# ---------------------------------------------------------------- categories
# W   = share of GPU frame time at max quality      C0 = cost when set to the lowest level
# V   = how much visual quality the setting is worth Vis/Qual = multipliers for the two priority modes
$script:GtCats = @{
    shadow     = @{ L = 'Shadows';               W = 0.16; C0 = 0.35; V = 0.60; Vis = 0.60; Qual = 1.2 }
    gi         = @{ L = 'Lighting / GI';         W = 0.12; C0 = 0.30; V = 0.50; Vis = 0.60; Qual = 1.2 }
    reflect    = @{ L = 'Reflections';           W = 0.08; C0 = 0.30; V = 0.40; Vis = 0.50; Qual = 1.2 }
    ao         = @{ L = 'Ambient occlusion';     W = 0.07; C0 = 0.30; V = 0.35; Vis = 0.60; Qual = 1.1 }
    volumetric = @{ L = 'Volumetrics / weather'; W = 0.07; C0 = 0.15; V = 0.30; Vis = 0.30; Qual = 1.2 }
    viewdist   = @{ L = 'View distance';         W = 0.08; C0 = 0.50; V = 0.80; Vis = 1.50; Qual = 1.1 }
    effects    = @{ L = 'Effects / particles';   W = 0.05; C0 = 0.45; V = 0.30; Vis = 0.40; Qual = 1.0 }
    post       = @{ L = 'Post-processing';       W = 0.04; C0 = 0.50; V = 0.35; Vis = 0.50; Qual = 1.0 }
    shading    = @{ L = 'Shading / materials';   W = 0.07; C0 = 0.50; V = 0.50; Vis = 1.00; Qual = 1.1 }
    mesh       = @{ L = 'Geometry / terrain';    W = 0.06; C0 = 0.60; V = 0.60; Vis = 1.00; Qual = 1.1 }
    water      = @{ L = 'Water';                 W = 0.03; C0 = 0.50; V = 0.20; Vis = 0.40; Qual = 1.0 }
    lever      = @{ L = 'Upscaler / render scale'; W = 0.00; C0 = 0.00; V = 0.80; Vis = 1.00; Qual = 1.4 }
}

# ---------------------------------------------------------------- helpers
function Test-GtSame($a, $b) {
    $x = "$a".Trim(); $y = "$b".Trim()
    if ($x -eq $y) { return $true }
    $dx = 0.0; $dy = 0.0
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $ns = [Globalization.NumberStyles]::Float
    if ([double]::TryParse($x, $ns, $ci, [ref]$dx) -and [double]::TryParse($y, $ns, $ci, [ref]$dy)) {
        return ([math]::Abs($dx - $dy) -lt 1e-9)
    }
    return $false
}

function Expand-GtPath([string]$p) {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $p = $p.Replace('{DOCS}', $docs).Replace('{SAVEDGAMES}', (Join-Path $env:USERPROFILE 'Saved Games'))
    $p = $p.Replace('{LOCALAPPDATA}', $env:LOCALAPPDATA).Replace('{APPDATA}', $env:APPDATA).Replace('{USERPROFILE}', $env:USERPROFILE)
    return $p
}

function Get-GtDataDir {
    $d = Join-Path $env:LOCALAPPDATA 'GameTuner'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

# ---------------------------------------------------------------- game database
function Get-GtGames([string]$AppRoot) {
    $path = Join-Path $AppRoot 'data\games.json'
    $json = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    return @($json.games)
}

function Find-GtGameFiles($Game) {
    $found = New-Object System.Collections.ArrayList
    foreach ($f in @($Game.files)) {
        $dir = Expand-GtPath $f.dir
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $items = @()
        try {
            if ($f.recurse) { $items = @(Get-ChildItem -LiteralPath $dir -Filter $f.filter -File -Recurse -Depth 4 -ErrorAction SilentlyContinue) }
            else { $items = @(Get-ChildItem -LiteralPath $dir -Filter $f.filter -File -ErrorAction SilentlyContinue) }
        } catch { }
        foreach ($i in $items) { if ($i.Length -lt 2MB -and -not $found.Contains($i.FullName)) { [void]$found.Add($i.FullName) } }
    }
    return @($found)
}

function Find-GtSteamGames {
    $out = @()
    $steam = $null
    try { $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath } catch { }
    if (-not $steam) { return $out }
    $steam = $steam.Replace('/', '\')
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $vdf) {
        foreach ($l in Get-Content -LiteralPath $vdf) {
            if ($l -match '"path"\s+"([^"]+)"') { $libs += ($matches[1] -replace '\\\\', '\') }
        }
    }
    foreach ($lib in ($libs | Select-Object -Unique)) {
        $apps = Join-Path $lib 'steamapps'
        foreach ($mf in @(Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
            $txt = Get-Content -LiteralPath $mf.FullName -Raw
            if ($txt -match '"name"\s+"([^"]+)"') { $n = $matches[1] } else { continue }
            if ($n -match 'Steamworks|Redistributable|Proton|Runtime') { continue }
            $out += [pscustomobject]@{ Name = $n; Source = 'Steam' }
        }
    }
    return $out
}

# ---------------------------------------------------------------- config files
$script:RxIni = [regex]'^(?<pre>\s*(?<k>[A-Za-z_][^=;#\r\n]*?)\s*=\s*)(?<v>[^;#\r\n]*?)(?<post>\s*(?:[;#].*)?)$'
$script:RxCod = [regex]'^(?<pre>\s*(?<k>[A-Za-z0-9_]+)(?<suf>@[\d;]+)?\s*=\s*)(?<v>.*?)(?<post>\s*(?://.*)?)$'
$script:RxKv  = [regex]'^(?<pre>\s*"(?<k>[^"]+)"\s+")(?<v>[^"]*)(?<post>".*)$'

function Read-GtConfig([string]$Path, [string]$Format) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $enc = New-Object System.Text.UTF8Encoding($false); $skip = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object System.Text.UTF8Encoding($true); $skip = 3 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = New-Object System.Text.UnicodeEncoding($false, $true); $skip = 2 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $enc = New-Object System.Text.UnicodeEncoding($true, $true); $skip = 2 }
    $text = $enc.GetString($bytes, $skip, $bytes.Length - $skip)
    $eol = "`n"; if ($text.Contains("`r`n")) { $eol = "`r`n" }
    $lines = [regex]::Split($text, '\r?\n')

    $entries = New-Object System.Collections.ArrayList
    $section = ''
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i]
        if ($ln -match '^\s*$') { continue }
        $m = $null; $key = $null; $suffix = ''; $allowed = $null; $min = $null; $max = $null
        if ($Format -eq 'ini') {
            if ($ln -match '^\s*\[(?<s>[^\]]+)\]\s*$') { $section = $matches['s']; continue }
            if ($ln -match '^\s*[;#]') { continue }
            $m = $script:RxIni.Match($ln)
        } elseif ($Format -eq 'cod') {
            if ($ln -match '^\s*//') { continue }
            $m = $script:RxCod.Match($ln)
        } else {
            $m = $script:RxKv.Match($ln)
        }
        if (-not $m.Success) { continue }
        $pre = $m.Groups['pre'].Value; $val = $m.Groups['v'].Value; $post = $m.Groups['post'].Value
        $key = $m.Groups['k'].Value.Trim()
        if ($Format -eq 'cod') {
            $suffix = $m.Groups['suf'].Value
            $one = [regex]::Match($post, '//\s*one of (.+?)\s*$')
            $rng = [regex]::Match($post, '//\s*(-?[\d\.]+) to (-?[\d\.]+)\s*$')
            if ($one.Success) { $allowed = @($one.Groups[1].Value -split ',\s*') }
            elseif ($rng.Success) { $min = [double]$rng.Groups[1].Value; $max = [double]$rng.Groups[2].Value }
        }
        if ($Format -eq 'ini' -and $val.Length -ge 2 -and $val.StartsWith('"') -and $val.EndsWith('"')) {
            $pre = $pre + '"'; $post = '"' + $post; $val = $val.Substring(1, $val.Length - 2)
        }
        [void]$entries.Add([pscustomobject]@{
            Line = $i; Section = $section; Key = $key; FullKey = ($key + $suffix); Value = $val.Trim()
            Pre = $pre; Post = $post; Allowed = $allowed; Min = $min; Max = $max
        })
    }
    return [pscustomobject]@{
        Path = $Path; Name = (Split-Path $Path -Leaf); Format = $Format; Lines = $lines; Eol = $eol; Enc = $enc
        Entries = @($entries)
    }
}

function Write-GtConfig($Cfg) {
    $text = [string]::Join($Cfg.Eol, $Cfg.Lines)
    $pre = $Cfg.Enc.GetPreamble()
    $body = $Cfg.Enc.GetBytes($text)
    $all = New-Object byte[] ($pre.Length + $body.Length)
    [Array]::Copy($pre, 0, $all, 0, $pre.Length)
    [Array]::Copy($body, 0, $all, $pre.Length, $body.Length)
    [System.IO.File]::WriteAllBytes($Cfg.Path, $all)
}

function Get-GtEntryValue($Cfg, [string]$Key) {
    foreach ($e in $Cfg.Entries) { if ($e.Key -eq $Key) { return $e.Value } }
    return $null
}

# ---------------------------------------------------------------- learn mode
# Some games store quality as bare index numbers whose direction is not documented. Learn mode
# watches the file while the user sets one option to its lowest (or highest) value in-game, and
# remembers which number that was. Only values actually seen in the file are ever written back.
function Get-GtLearnPath([string]$id) {
    $d = Join-Path (Get-GtDataDir) 'learned'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return (Join-Path $d "$id.json")
}

function Get-GtLearned([string]$id) {
    $p = Get-GtLearnPath $id
    $L = [pscustomobject]@{ Baseline = @(); Records = @() }
    if (Test-Path -LiteralPath $p) {
        try {
            $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.Baseline) { $L.Baseline = @($j.Baseline) }
            if ($j.Records) {
                $L.Records = @($j.Records | ForEach-Object {
                    $lo = $null; if ($null -ne $_.Low) { $lo = "$($_.Low)" }
                    $hi = $null; if ($null -ne $_.High) { $hi = "$($_.High)" }
                    [pscustomobject]@{ Section = "$($_.Section)"; Key = "$($_.Key)"; Label = "$($_.Label)"; Cat = "$($_.Cat)"; Low = $lo; High = $hi; Seen = @($_.Seen | ForEach-Object { "$_" }) }
                })
            }
        } catch { }
    }
    return $L
}

function Save-GtLearned([string]$id, $L) {
    $L | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Get-GtLearnPath $id) -Encoding UTF8
}

function Clear-GtLearned([string]$id) {
    $p = Get-GtLearnPath $id
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
}

function Get-GtLearnCat([string]$label) {
    $s = "$label".ToLower()
    if ($s -match 'shadow') { return 'shadow' }
    if ($s -match 'shading|lighting|illumination') { return 'gi' }
    if ($s -match 'reflect') { return 'reflect' }
    if ($s -match 'occlusion|\bao\b') { return 'ao' }
    if ($s -match 'depth of field|\bdof\b') { return 'post' }
    if ($s -match 'lens') { return 'effects' }
    if ($s -match '\blod\b|geometry|level of detail') { return 'mesh' }
    if ($s -match 'filter|aniso') { return 'aniso' }
    if ($s -match 'texture') { return 'texture' }
    return ''
}

function New-GtSnapshot($Game, $Files) {
    $L = Get-GtLearned $Game.id
    $base = New-Object System.Collections.ArrayList
    foreach ($f in $Files) {
        foreach ($e in $f.Entries) {
            if ($e.Section -eq $Game.learn.section) {
                [void]$base.Add([pscustomobject]@{ File = $f.Path; Section = $e.Section; Key = $e.Key; Value = $e.Value })
            }
        }
    }
    $L.Baseline = @($base)
    Save-GtLearned $Game.id $L
    return $base.Count
}

# Kind is 'low' or 'high'. Without -Commit it only reports what changed since the snapshot.
function Compare-GtSnapshot($Game, $Files, [string]$Kind, [string]$Label = '', [switch]$Commit) {
    $L = Get-GtLearned $Game.id
    if (@($L.Baseline).Count -eq 0) { throw 'Take a snapshot first, before you change anything in the game.' }
    $found = New-Object System.Collections.ArrayList
    $newBase = New-Object System.Collections.ArrayList
    foreach ($f in $Files) {
        foreach ($e in $f.Entries) {
            if ($e.Section -ne $Game.learn.section) { continue }
            [void]$newBase.Add([pscustomobject]@{ File = $f.Path; Section = $e.Section; Key = $e.Key; Value = $e.Value })
            $old = $L.Baseline | Where-Object { $_.File -eq $f.Path -and $_.Key -eq $e.Key } | Select-Object -First 1
            if ($old -and -not (Test-GtSame $old.Value $e.Value)) {
                [void]$found.Add([pscustomobject]@{ Section = $e.Section; Key = $e.Key; Old = "$($old.Value)"; New = $e.Value })
            }
        }
    }
    if (-not $Commit) { return @($found) }

    $recs = New-Object System.Collections.ArrayList
    foreach ($r in @($L.Records)) { [void]$recs.Add($r) }
    foreach ($c in $found) {
        $rec = $recs | Where-Object { $_.Section -eq $c.Section -and $_.Key -eq $c.Key } | Select-Object -First 1
        if (-not $rec) {
            $rec = [pscustomobject]@{ Section = $c.Section; Key = $c.Key; Label = ''; Cat = ''; Low = $null; High = $null; Seen = @() }
            [void]$recs.Add($rec)
        }
        if ($Kind -eq 'high') { $rec.High = $c.New } else { $rec.Low = $c.New }
        $seen = @($rec.Seen)
        foreach ($v in @($c.Old, $c.New)) { if (-not ($seen | Where-Object { Test-GtSame $_ $v })) { $seen += "$v" } }
        $rec.Seen = @($seen)
        if ($Label -and $found.Count -eq 1) { $rec.Label = $Label; $rec.Cat = (Get-GtLearnCat $Label) }
    }
    $L.Records = @($recs)
    $L.Baseline = @($newBase)
    Save-GtLearned $Game.id $L
    return @($found)
}

function ConvertTo-GtNum($s) {
    $d = 0.0
    if ([double]::TryParse("$s", [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return [double]::NaN
}

# values ordered lowest quality first, built only from numbers that were really seen in the file
function Get-GtLearnedLadder($rec) {
    $lo = $rec.Low; $hi = $rec.High
    $mid = @($rec.Seen | Where-Object { -not (Test-GtSame $_ $lo) -and -not (Test-GtSame $_ $hi) } | Select-Object -Unique)
    if ($null -ne $lo) { $mid = @($mid | Sort-Object { [math]::Abs((ConvertTo-GtNum $_) - (ConvertTo-GtNum $lo)) }) }
    elseif ($null -ne $hi) { $mid = @($mid | Sort-Object { [math]::Abs((ConvertTo-GtNum $_) - (ConvertTo-GtNum $hi)) } -Descending) }
    $vals = @()
    if ($null -ne $lo) { $vals += "$lo" }
    foreach ($m in $mid) { $vals += "$m" }
    if ($null -ne $hi) { $vals += "$hi" }
    return , @($vals | Select-Object -Unique)
}

# Returns the game with every learned 'advice' option promoted to a real tunable ladder.
function Merge-GtLearned($Game) {
    if (-not $Game.learn) { return $Game }
    $L = Get-GtLearned $Game.id
    if (@($L.Records).Count -eq 0) { return $Game }
    $out = New-Object System.Collections.ArrayList
    foreach ($def in @($Game.settings)) {
        $use = $def
        if ($def.role -eq 'advice' -and ($def.learnCat -or $def.learnRole)) {
            $rec = $L.Records | Where-Object { $_.Section -eq $def.section -and $_.Key -eq $def.key } | Select-Object -First 1
            if ($rec) {
                $cat = "$($def.learnCat)"; if ($rec.Cat) { $cat = $rec.Cat }
                $role = 'ladder'; if ($def.learnRole -eq 'aniso' -or $cat -eq 'aniso') { $role = 'aniso' }
                $vals = Get-GtLearnedLadder $rec
                $ok = (@($vals).Count -ge 2) -and ($cat -ne 'texture')
                if ($ok -and $role -eq 'aniso' -and $null -eq $rec.High) { $ok = $false }
                if ($ok -and $role -eq 'ladder' -and -not $script:GtCats.ContainsKey($cat)) { $ok = $false }
                if ($ok) {
                    $use = [pscustomobject]@{ key = $def.key; section = $def.section; role = $role; cat = $cat; values = @($vals); verified = $true; why = $def.why; v = $def.v; learned = $true }
                }
            }
        }
        [void]$out.Add($use)
    }
    $clone = $Game.PSObject.Copy()
    $clone.settings = @($out)
    return $clone
}

# ---------------------------------------------------------------- optimizer
function Get-GtLadderValues($def, $entry) {
    if ($def.values) { return , @($def.values | ForEach-Object { "$_" }) }
    $vals = $null
    if ($entry.Allowed) { $vals = @($entry.Allowed) }
    elseif ($null -ne $entry.Min -and $null -ne $entry.Max) {
        $span = $entry.Max - $entry.Min
        if ($span -ge 1 -and $span -le 8 -and $entry.Min -eq [math]::Floor($entry.Min)) {
            $vals = @(([int]$entry.Min)..([int]$entry.Max) | ForEach-Object { "$_" })
        }
    }
    if (-not $vals) { return $null }
    if ($def.order -eq 'desc') { $arr = [string[]]$vals; [array]::Reverse($arr); $vals = $arr }
    return , @($vals)
}

function Get-GtNorm($tuns, $lev, [double]$fixed) {
    $s = $fixed
    foreach ($m in $tuns) { $s += $m.W * ($m.C0 + (1 - $m.C0) * $m.F[$m.Idx]) }
    if ($lev) { $sc = $lev.Scales[$lev.Idx]; $s = $s * (0.35 + 0.65 * $sc * $sc) }
    return $s
}

function Invoke-GtOptimize {
    param($Profile, $Game, $Files, [double]$Observed = 0, [string]$Mode = 'Balanced')

    $Game = Merge-GtLearned $Game
    $notes = New-Object System.Collections.ArrayList
    $changes = New-Object System.Collections.ArrayList
    $kept = New-Object System.Collections.ArrayList
    $tuns = New-Object System.Collections.ArrayList
    $levers = New-Object System.Collections.ArrayList
    $target = [double]$Profile.TargetFps
    if ($target -le 0) { $target = 144 }

    function Add-Change($file, $e, $def, [string]$new, [string]$conf, [string]$why, [string]$label) {
        [void]$changes.Add([pscustomobject]@{
            Path = $file.Path; File = $file.Name; Format = $file.Format; Line = $e.Line; Section = $e.Section
            Key = $e.FullKey; KeyBase = $e.Key; Old = $e.Value; New = $new; Conf = $conf; Why = $why
            Label = $label; Apply = ($conf -ne 'Low'); GainFps = 0
        })
    }

    foreach ($file in $Files) {
        foreach ($def in @($Game.settings)) {
            foreach ($e in $file.Entries) {
                if ($e.Key -ne $def.key) { continue }
                if ($def.section -and $e.Section -ne $def.section) { continue }
                $verified = [bool]$def.verified
                $dirConf = 'Medium'; if ($verified) { $dirConf = 'High' }
                switch ($def.role) {
                    'vsync' {
                        if (-not (Test-GtSame $e.Value $def.off)) {
                            Add-Change $file $e $def $def.off $dirConf 'V-Sync adds input lag and locks FPS to divisors of your refresh rate.' 'V-Sync'
                        }
                    }
                    'cap' {
                        $cur = 0.0
                        if ([double]::TryParse($e.Value, [ref]$cur) -and $cur -gt 0 -and $cur -lt $target) {
                            Add-Change $file $e $def ([string][int]$target) $dirConf "FPS cap ($($e.Value)) is below your $([int]$target) FPS target." 'FPS cap'
                        }
                    }
                    'off' {
                        $when = 'all'; if ($def.when) { $when = $def.when }
                        $skip = ($when -eq 'balanced' -and $Mode -eq 'Quality') -or ($when -eq 'visibility' -and $Mode -ne 'Visibility')
                        if (-not $skip -and -not (Test-GtSame $e.Value $def.off)) {
                            Add-Change $file $e $def $def.off $dirConf $def.why $def.key
                        }
                    }
                    'aniso' {
                        $v = Get-GtLadderValues $def $e
                        if ($v -and $v.Count -ge 2) {
                            $top = $v[$v.Count - 1]
                            if ($def.order -eq 'desc') { $top = $v[0] }
                            if (-not (Test-GtSame $e.Value $top)) { Add-Change $file $e $def $top $dirConf $def.why 'Texture filtering' }
                        }
                    }
                    'keep' { [void]$kept.Add([pscustomobject]@{ Key = $e.FullKey; Value = $e.Value; Note = $def.why; File = $file.Name }) }
                    'advice' {
                        $nt = $def.why
                        if ($def.learnCat -or $def.learnRole) { $nt += ' (Not learned yet: use Teach scales to let the app tune this one.)' }
                        [void]$kept.Add([pscustomobject]@{ Key = $e.FullKey; Value = $e.Value; Note = $nt; File = $file.Name })
                    }
                    { $_ -eq 'ladder' -or $_ -eq 'lever' } {
                        if ($def.requires) {
                            $rv = Get-GtEntryValue $file $def.requires.key
                            if (-not (Test-GtSame $rv $def.requires.equals)) { continue }
                        }
                        $vals = Get-GtLadderValues $def $e
                        if (-not $vals -or $vals.Count -lt 2) { continue }
                        $cur = -1
                        for ($k = 0; $k -lt $vals.Count; $k++) { if (Test-GtSame $vals[$k] $e.Value) { $cur = $k; break } }
                        if ($cur -lt 0) {
                            [void]$kept.Add([pscustomobject]@{ Key = $e.FullKey; Value = $e.Value; Note = "Value is not in the game's own list ($($vals -join ', ')) - left alone."; File = $file.Name })
                            continue
                        }
                        $n = $vals.Count
                        $catKey = 'lever'; if ($def.role -eq 'ladder') { $catKey = $def.cat }
                        $cat = $script:GtCats[$catKey]
                        $F = @(); for ($k = 0; $k -lt $n; $k++) { $F += ([double]$k / ($n - 1)) }
                        $scales = $null; $minIdx = 0
                        if ($def.role -eq 'lever') {
                            $scales = @()
                            foreach ($v in $vals) {
                                $p = $def.scaleMap.PSObject.Properties[$v]
                                if ($p) { $scales += [double]$p.Value } else { $scales += 1.0 }
                            }
                            $F = @(); foreach ($s in $scales) { $F += [math]::Max(0.0, ($s - 0.333) / 0.667) }
                            $floor = 0.5; if ($Mode -eq 'Quality') { $floor = 0.66 }
                            for ($k = 0; $k -lt $n; $k++) { if ($scales[$k] -ge $floor) { $minIdx = $k; break } }
                        }
                        $raiseOK = (-not $def.noraise) -and ($verified -or $e.Allowed) -and ($Observed -gt 0)
                        $top = $cur; if ($raiseOK) { $top = $n - 1 }
                        $mult = 1.0
                        if ($Mode -eq 'Visibility') { $mult = $cat.Vis } elseif ($Mode -eq 'Quality') { $mult = $cat.Qual }
                        $vv = $cat.V; if ($def.v) { $vv = [double]$def.v }
                        $conf = 'Low'; if ($verified) { $conf = 'High' } elseif ($n -eq 2) { $conf = 'Medium' }
                        $model = [pscustomobject]@{
                            Def = $def; Entry = $e; File = $file; Values = $vals; CurIdx = $cur; Idx = $cur; Top = $top
                            MinIdx = [math]::Min($minIdx, $cur); F = $F; Scales = $scales; Cat = $catKey; Label = $cat.L
                            W = $cat.W; C0 = $cat.C0; P = ($vv * $mult); Conf = $conf
                        }
                        if ($def.role -eq 'lever') { [void]$levers.Add($model) } else { [void]$tuns.Add($model) }
                    }
                }
            }
        }
    }

    # ---- performance model
    $lev = $null; if ($levers.Count -gt 0) { $lev = $levers[0] }
    $byCat = @{}
    foreach ($m in $tuns) { if (-not $byCat.ContainsKey($m.Cat)) { $byCat[$m.Cat] = 0 }; $byCat[$m.Cat]++ }
    $sum = 0.0
    foreach ($m in $tuns) { $m.W = $m.W / $byCat[$m.Cat]; $sum += $m.W }
    if ($sum -gt 0.9) { foreach ($m in $tuns) { $m.W = $m.W * 0.9 / $sum }; $sum = 0.9 }
    $fixed = [math]::Max(0.1, 1.0 - $sum)

    $normCur = Get-GtNorm $tuns $lev $fixed
    $res = [double]$Profile.ResX * [double]$Profile.ResY; if ($res -le 0) { $res = 2560.0 * 1440.0 }
    $ref = 70.0; if ($Game.refFps) { $ref = [double]$Game.refFps }
    $gpu = [double]$Profile.GpuScore; if ($gpu -le 0) { $gpu = 100.0 }
    $cpuScore = [double]$Profile.CpuScore; if ($cpuScore -le 0) { $cpuScore = 100.0 }
    $cpuFps = 220.0; if ($Game.cpuFps) { $cpuFps = [double]$Game.cpuFps }
    $cpuFps = $cpuFps * $cpuScore / 100.0
    $T0 = (1000.0 / $ref) * (100.0 / $gpu) * [math]::Pow($res / (2560.0 * 1440.0), 0.85)
    $calibrated = $false
    if ($Observed -gt 0) { $T0 = (1000.0 / $Observed) / $normCur; $calibrated = $true }

    $targetEff = $target
    if ($Game.fpsCap -and [double]$Game.fpsCap -lt $targetEff) { $targetEff = [double]$Game.fpsCap; [void]$notes.Add("This game is locked to $($Game.fpsCap) FPS by its developer.") }
    $cpuLimited = $false
    if ($cpuFps * 0.97 -lt $targetEff) {
        $targetEff = $cpuFps * 0.97; $cpuLimited = $true
        [void]$notes.Add(("Your CPU is likely the limit in this game at roughly {0:N0} FPS - lowering graphics will not get past that." -f $cpuFps))
    }
    $budget = (1000.0 / $targetEff) / 1.03

    $cands = New-Object System.Collections.ArrayList
    foreach ($m in $tuns) { [void]$cands.Add($m) }
    if ($lev) { [void]$cands.Add($lev) }
    foreach ($m in $cands) { $m.Idx = $m.Top }

    $guard = 0
    while ($guard++ -lt 400) {
        $t = $T0 * (Get-GtNorm $tuns $lev $fixed)
        if ($t -le $budget) { break }
        $best = $null; $bestR = -1.0
        foreach ($m in $cands) {
            if ($m.Idx -le $m.MinIdx) { continue }
            $m.Idx--; $t2 = $T0 * (Get-GtNorm $tuns $lev $fixed); $m.Idx++
            $dP = $m.P * ($m.F[$m.Idx] - $m.F[$m.Idx - 1]); if ($dP -lt 0.0005) { $dP = 0.0005 }
            $r = ($t - $t2) / $dP
            if ($r -gt $bestR) { $bestR = $r; $best = $m }
        }
        if (-not $best) { break }
        $best.Idx--
    }
    $guard = 0
    while ($guard++ -lt 400) {
        $t = $T0 * (Get-GtNorm $tuns $lev $fixed)
        $best = $null; $bestR = -1.0
        foreach ($m in $cands) {
            if ($m.Idx -ge $m.Top) { continue }
            $m.Idx++; $t2 = $T0 * (Get-GtNorm $tuns $lev $fixed); $m.Idx--
            if ($t2 -gt $budget) { continue }
            $dP = $m.P * ($m.F[$m.Idx + 1] - $m.F[$m.Idx]); $dT = [math]::Max($t2 - $t, 1e-6)
            $r = $dP / $dT
            if ($r -gt $bestR) { $bestR = $r; $best = $m }
        }
        if (-not $best) { break }
        $best.Idx++
    }
    $tFinal = $T0 * (Get-GtNorm $tuns $lev $fixed)
    $fpsGpuAfter = 1000.0 / $tFinal
    if ($tFinal -gt $budget * 1.03 -and $cands.Count -gt 0) {
        [void]$notes.Add(("Even with every tunable setting at its lowest the estimate is only ~{0:N0} FPS - the rest is CPU, engine or settings this game does not expose." -f $fpsGpuAfter))
    }

    # ---- turn models into changes
    foreach ($m in $cands) {
        if ($m.Idx -eq $m.CurIdx) { continue }
        $saveIdx = $m.Idx
        $m.Idx = $m.CurIdx; $fpsWithout = 1000.0 / ($T0 * (Get-GtNorm $tuns $lev $fixed)); $m.Idx = $saveIdx
        $gain = $fpsGpuAfter - $fpsWithout
        $new = $m.Values[$m.Idx]
        if ($m.Idx -lt $m.CurIdx) {
            $why = ("{0}: lowered to hit {1:N0} FPS - about +{2:N0} FPS for the least visual loss." -f $m.Label, $target, [math]::Abs($gain))
        } else {
            $why = ("{0}: raised - you have GPU headroom (costs about {1:N0} FPS)." -f $m.Label, [math]::Abs($gain))
        }
        $c = [pscustomobject]@{
            Path = $m.File.Path; File = $m.File.Name; Format = $m.File.Format; Line = $m.Entry.Line; Section = $m.Entry.Section
            Key = $m.Entry.FullKey; KeyBase = $m.Entry.Key; Old = $m.Entry.Value; New = $new; Conf = $m.Conf; Why = $why
            Label = $m.Label; Apply = ($m.Conf -ne 'Low'); GainFps = $gain
        }
        [void]$changes.Add($c)
    }

    # ---- summary numbers
    $fpsBefore = $Observed
    if (-not $calibrated) { $fpsBefore = [math]::Min(1000.0 / ($T0 * $normCur), $cpuFps) }
    $fpsAfter = [math]::Min($fpsGpuAfter, $cpuFps)
    if ($Game.fpsCap) { $fpsAfter = [math]::Min($fpsAfter, [double]$Game.fpsCap) }
    if (-not $calibrated) {
        [void]$notes.Add('FPS numbers are estimates from this game''s rough built-in profile. Enter your current average FPS (Observed FPS box) to calibrate them - the app can then also raise settings if you have spare headroom.')
    }
    if ([double]$Profile.RefreshHz -gt 0 -and [double]$Profile.RefreshHz -lt ($target - 1)) {
        $msg = "Windows is running your display at $([int]$Profile.RefreshHz) Hz, so you will never see $([int]$target) FPS."
        if ([double]$Profile.MaxRefreshHz -ge $target) { $msg += " Your monitor supports $([int]$Profile.MaxRefreshHz) Hz - set it in Settings > System > Display > Advanced display." }
        [void]$notes.Insert(0, $msg)
    }
    if ($Profile.HasIntegratedGpu) { [void]$notes.Add('This PC also has an integrated GPU. Make sure the game runs on your graphics card: Settings > System > Display > Graphics > add the game > High performance.') }

    return [pscustomobject]@{
        Changes = @($changes | Sort-Object @{ e = { switch ($_.Conf) { 'High' { 0 } 'Medium' { 1 } default { 2 } } } }, Label)
        Kept = @($kept); Notes = @($notes); FpsBefore = $fpsBefore; FpsAfter = $fpsAfter
        Calibrated = $calibrated; CpuLimited = $cpuLimited; Target = $target; Tunables = $cands.Count
    }
}

# ---------------------------------------------------------------- backup / apply / restore
function New-GtBackup([string]$GameName, [string[]]$Paths) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $slug = ($GameName -replace '[^\w\-]', '_')
    $dir = Join-Path (Join-Path (Get-GtDataDir) 'backups') "$stamp-$slug"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $items = @(); $i = 0
    foreach ($p in $Paths) {
        $i++; $n = ('{0:D3}.bak' -f $i)
        Copy-Item -LiteralPath $p -Destination (Join-Path $dir $n) -Force
        $items += [pscustomobject]@{ Original = $p; Backup = $n }
    }
    [pscustomobject]@{ Game = $GameName; Created = (Get-Date).ToString('s'); Items = $items } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'manifest.json') -Encoding UTF8
    return $dir
}

function Get-GtBackups([string]$GameName = '') {
    $root = Join-Path (Get-GtDataDir) 'backups'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $out = @()
    foreach ($d in (Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name -Descending)) {
        $mf = Join-Path $d.FullName 'manifest.json'
        if (-not (Test-Path -LiteralPath $mf)) { continue }
        $m = Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json
        if ($GameName -and $m.Game -ne $GameName) { continue }
        $out += [pscustomobject]@{ Dir = $d.FullName; Game = $m.Game; Created = $m.Created; Items = @($m.Items) }
    }
    return $out
}

function Restore-GtBackup([string]$Dir) {
    $m = Get-Content -LiteralPath (Join-Path $Dir 'manifest.json') -Raw | ConvertFrom-Json
    $n = 0
    foreach ($it in @($m.Items)) {
        Copy-Item -LiteralPath (Join-Path $Dir $it.Backup) -Destination $it.Original -Force
        $n++
    }
    return $n
}

function Invoke-GtApply($Changes, [string]$GameName) {
    $result = [pscustomobject]@{ Applied = 0; Errors = @(); BackupDir = $null }
    $errors = @()
    $groups = @($Changes | Group-Object Path)
    if ($groups.Count -eq 0) { return $result }
    $result.BackupDir = New-GtBackup $GameName @($groups | ForEach-Object { $_.Name })
    foreach ($g in $groups) {
        try {
            $first = $g.Group[0]
            $cfg = Read-GtConfig $g.Name $first.Format
            $did = 0
            foreach ($c in $g.Group) {
                $entry = $null
                foreach ($e in $cfg.Entries) {
                    if ($e.Line -eq $c.Line -and $e.Key -eq $c.KeyBase -and (Test-GtSame $e.Value $c.Old)) { $entry = $e; break }
                }
                if (-not $entry) { $errors += "$($c.Key): file changed since the scan - rescan first."; continue }
                $cfg.Lines[$entry.Line] = $entry.Pre + $c.New + $entry.Post
                $did++
            }
            if ($did -gt 0) { Write-GtConfig $cfg; $result.Applied += $did }
        } catch {
            $errors += "$($g.Name): $($_.Exception.Message)"
        }
    }
    $result.Errors = $errors
    return $result
}

# ---------------------------------------------------------------- profile storage
function Get-GtProfile {
    $p = Join-Path (Get-GtDataDir) 'profile.json'
    if (Test-Path -LiteralPath $p) { try { return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json) } catch { } }
    return $null
}
function Save-GtProfile($Profile) {
    $Profile | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path (Get-GtDataDir) 'profile.json') -Encoding UTF8
}
