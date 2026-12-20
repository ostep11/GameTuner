# Update.ps1 - checks a GitHub repository for a newer version and installs it on request.
# Nothing is downloaded or changed without the user saying yes. User data (profile, backups,
# learned scales, update source) lives in %LOCALAPPDATA%\GameTuner and is never touched.
$script:GtRawBase = 'https://raw.githubusercontent.com/{repo}/{branch}'
$script:GtZipUrl  = 'https://github.com/{repo}/archive/refs/heads/{branch}.zip'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

function Get-GtLocalVersion {
    $p = Join-Path $script:Root 'version.txt'
    if (Test-Path -LiteralPath $p) {
        try { return [version]((Get-Content -LiteralPath $p -Raw).Trim()) } catch { }
    }
    return [version]'0.0.0'
}

function Get-GtUpdateSource {
    $p = Join-Path (Get-GtDataDir) 'update.json'
    if (Test-Path -LiteralPath $p) {
        try {
            $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.Repo) {
                $b = 'main'; if ($j.Branch) { $b = "$($j.Branch)" }
                return [pscustomobject]@{ Repo = "$($j.Repo)"; Branch = $b }
            }
        } catch { }
    }
    # default shipped with the app (the repository the app was published from)
    $d = Join-Path $script:Root 'update-source.txt'
    if (Test-Path -LiteralPath $d) {
        $r = (Get-Content -LiteralPath $d -Raw).Trim()
        if ($r -match '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { return [pscustomobject]@{ Repo = $r; Branch = 'main' } }
    }
    return $null
}

# accepts "owner/name" or a github.com link to the repository
function Set-GtUpdateSource([string]$text) {
    $t = $text.Trim() -replace '^https?://github\.com/', '' -replace '\.git$', '' -replace '/+$', ''
    if ($t -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { throw "That doesn't look like a GitHub repository. Use the form owner/name, for example myname/GameTuner." }
    [pscustomobject]@{ Repo = $t; Branch = 'main' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path (Get-GtDataDir) 'update.json') -Encoding UTF8
    return (Get-GtUpdateSource)
}

function Expand-GtTemplate([string]$tpl, $src) { return $tpl.Replace('{repo}', $src.Repo).Replace('{branch}', $src.Branch) }

function Get-GtRemoteVersion($src) {
    $url = (Expand-GtTemplate $script:GtRawBase $src) + '/version.txt'
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 8
    $c = $r.Content
    if ($c -is [byte[]]) { $c = [Text.Encoding]::UTF8.GetString($c) }
    return [version](("$c").Trim([char]0xFEFF, ' ', "`r", "`n", "`t"))
}

# downloads the repository zip, checks it, and copies the new files over the app folder
function Install-GtUpdate($src) {
    $work = Join-Path ([IO.Path]::GetTempPath()) ('gt-update-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        $zip = Join-Path $work 'update.zip'
        Invoke-WebRequest -Uri (Expand-GtTemplate $script:GtZipUrl $src) -OutFile $zip -UseBasicParsing -TimeoutSec 60
        $dest = Join-Path $work 'x'
        New-Item -ItemType Directory -Path $dest | Out-Null
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $destFull = [IO.Path]::GetFullPath($dest).TrimEnd('\') + '\'
        $arc = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            foreach ($en in $arc.Entries) {
                $name = $en.FullName.Replace('\', '/')
                $target = [IO.Path]::GetFullPath((Join-Path $dest $name))
                if (-not $target.StartsWith($destFull, [StringComparison]::OrdinalIgnoreCase)) { throw 'The update file is not safe to unpack, so nothing was changed.' }
                if ($name.EndsWith('/')) { New-Item -ItemType Directory -Path $target -Force | Out-Null; continue }
                New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($en, $target, $true)
            }
        } finally { $arc.Dispose() }
        $main = Get-ChildItem -LiteralPath $dest -Filter 'GameTuner.ps1' -Recurse -File | Select-Object -First 1
        if (-not $main) { throw 'The repository does not contain GameTuner.ps1, so nothing was changed.' }
        $srcDir = $main.Directory.FullName
        $vf = Join-Path $srcDir 'version.txt'
        if (-not (Test-Path -LiteralPath $vf)) { throw 'The repository has no version.txt, so nothing was changed.' }
        $newVer = [version]((Get-Content -LiteralPath $vf -Raw).Trim())
        # a syntax error in the new script would leave the app unable to start, so check first
        foreach ($ps in (Get-ChildItem -LiteralPath $srcDir -Filter '*.ps1' -Recurse -File)) {
            $err = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($ps.FullName, [ref]$null, [ref]$err)
            if ($err -and $err.Count -gt 0) { throw "The new version has an error in $($ps.Name), so nothing was changed." }
        }
        foreach ($item in (Get-ChildItem -LiteralPath $srcDir -Force | Where-Object { $_.Name -notin @('.git', '.github', '.gitignore') })) {
            Copy-Item -LiteralPath $item.FullName -Destination $script:Root -Recurse -Force
        }
        return $newVer
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
