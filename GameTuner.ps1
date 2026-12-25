# SM Tuner (file names keep "GameTuner" so installed copies can still update) - scans a game's real settings files and tunes them toward your FPS target.
#   GUI:  Start-GameTuner.bat
#   CLI:  powershell -File GameTuner.ps1 -Cli -GameId cod -Observed 110 [-Mode Balanced|Visibility|Quality] [-Apply]
#         powershell -File GameTuner.ps1 -MonitorReport [-MainMonitor 2]   (reads only)
param(
    [switch]$Cli,
    [string]$GameId = '',
    [double]$Observed = 0,
    [string]$Mode = '',
    [switch]$Apply,
    [string]$Screenshot = '',
    [string]$Dialog = '',
    [switch]$MonitorReport,
    [int]$MainMonitor = 0
)
$ErrorActionPreference = 'Stop'
$script:Root = $PSScriptRoot
. (Join-Path $script:Root 'lib\Hardware.ps1')
. (Join-Path $script:Root 'lib\Engine.ps1')
. (Join-Path $script:Root 'lib\Sens.ps1')
. (Join-Path $script:Root 'lib\Update.ps1')
. (Join-Path $script:Root 'lib\Monitor.ps1')
. (Join-Path $script:Root 'lib\MonitorSpecs.ps1')
. (Join-Path $script:Root 'lib\MonitorUi.ps1')

# ----------------------------------------------------------------- shared
function Get-GtActiveProfile {
    $p = Get-GtProfile
    if (-not $p) { $p = Get-GtHardware; Save-GtProfile $p }
    return $p
}

function Show-GtFriendlyKey([string]$k) { return ($k -replace '@.*$', '') }

# ----------------------------------------------------------------- monitor report
if ($MonitorReport) {
    $mons = @(Get-GtMonitors)
    if ($mons.Count -eq 0) { 'No monitors could be read.'; exit 1 }
    $main = $mons | Where-Object { $_.Number -eq $MainMonitor } | Select-Object -First 1
    if (-not $main) { $main = $mons | Where-Object { $_.Key -eq (Get-GtMainMonitorKey) } | Select-Object -First 1 }
    if (-not $main) { $main = $mons | Where-Object { $_.Primary } | Select-Object -First 1 }
    if (-not $main) { $main = $mons[0] }
    Format-GtMonitorReport $mons $main
    Close-GtMonitors $mons
    exit 0
}

# ----------------------------------------------------------------- CLI
if ($Cli) {
    $prof = Get-GtActiveProfile
    if ($Mode) { $prof.Mode = $Mode }
    $games = Get-GtGames $script:Root
    if (-not $GameId) { $games | ForEach-Object { '{0,-10} {1}  (config files found: {2})' -f $_.id, $_.name, @(Find-GtGameFiles $_).Count }; exit 0 }
    $g = $games | Where-Object { $_.id -eq $GameId }
    if (-not $g) { throw "Unknown game id '$GameId'" }
    $files = @(Find-GtGameFiles $g | ForEach-Object { Read-GtConfig $_ $g.format })
    if ($files.Count -eq 0) { throw "No config files found for $($g.name)." }
    $r = Invoke-GtOptimize -Profile $prof -Game $g -Files $files -Observed $Observed -Mode $prof.Mode
    '{0}: {1:N0} FPS -> ~{2:N0} FPS (target {3})' -f $g.name, $r.FpsBefore, $r.FpsAfter, $r.Target
    $r.Changes | Format-Table Conf, @{ n = 'Setting'; e = { Show-GtFriendlyKey $_.Key } }, Old, New, Why -AutoSize -Wrap
    $r.Notes | ForEach-Object { "NOTE: $_" }
    if ($Apply) {
        $res = Invoke-GtApply @($r.Changes | Where-Object { $_.Apply }) $g.name
        "Applied $($res.Applied) change(s). Backup: $($res.BackupDir)"
        $res.Errors | ForEach-Object { "ERROR: $_" }
    }
    exit 0
}

# ----------------------------------------------------------------- GUI bootstrap
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$PSCommandPath`"")
    if ($Screenshot) { $a += @('-Screenshot', "`"$Screenshot`"") }
    if ($Dialog) { $a += @('-Dialog', $Dialog) }
    & powershell.exe @a
    exit $LASTEXITCODE
}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
# without its own id the taskbar would file the window under PowerShell and show that icon
try {
    Add-Type -Namespace GtShell -Name Taskbar -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);'
    [void][GtShell.Taskbar]::SetCurrentProcessExplicitAppUserModelID('SMTuner')
} catch { }

Add-Type -TypeDefinition @'
public class GtRow {
    public bool Apply { get; set; }
    public string Setting { get; set; }
    public string Current { get; set; }
    public string Recommended { get; set; }
    public string Why { get; set; }
    public string Confidence { get; set; }
    public object Change { get; set; }
}
public class GtGameItem {
    public string Name { get; set; }
    public string Status { get; set; }
    public object Game { get; set; }
}
'@

$xaml = Get-Content -LiteralPath (Join-Path $script:Root 'lib\Window.xaml') -Raw -Encoding UTF8

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$xaml)))
function UI([string]$n) { return $win.FindName($n) }

$script:IconFile = Join-Path $script:Root 'lib\sm-tuner.ico'
if (Test-Path -LiteralPath $script:IconFile) { $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$script:IconFile) }

$script:Games = @(Get-GtGames $script:Root)
$script:Last = $null      # last optimizer result
$script:LastFiles = @()
$script:Busy = $false

function Set-Status([string]$t) { (UI 'tbStatus').Text = $t }

function Set-UiFromProfile($p) {
    (UI 'tbGpu').Text = "$($p.GpuName)"
    (UI 'tbGpuScore').Text = "$($p.GpuScore)"
    (UI 'tbVram').Text = "$($p.VramGB)"
    (UI 'tbCpu').Text = "$($p.CpuName)"
    (UI 'tbCpuScore').Text = "$($p.CpuScore)"
    (UI 'tbRam').Text = "$($p.RamGB)"
    (UI 'tbRes').Text = "$($p.ResX)x$($p.ResY)"
    (UI 'tbHz').Text = "$($p.RefreshHz)"
    (UI 'tbTarget').Text = "$($p.TargetFps)"
    switch ($p.Mode) { 'Visibility' { (UI 'rbVis').IsChecked = $true } 'Quality' { (UI 'rbQual').IsChecked = $true } default { (UI 'rbBal').IsChecked = $true } }
    $script:MaxHz = [double]$p.MaxRefreshHz
    $script:HasIgpu = [bool]$p.HasIntegratedGpu
    $w = @()
    if ([double]$p.RefreshHz -gt 0 -and [double]$p.RefreshHz -lt ([double]$p.TargetFps - 1)) {
        $w += "Windows has your display at $($p.RefreshHz) Hz. " + $(if ([double]$p.MaxRefreshHz -ge [double]$p.TargetFps) { "Your monitor can do $($p.MaxRefreshHz) Hz - set it in Settings > System > Display > Advanced display." } else { 'Check your monitor''s refresh rate.' })
    }
    (UI 'tbPcWarn').Text = ($w -join ' ')
}

function Get-UiProfile {
    $p = Get-GtProfile
    if (-not $p) { $p = Get-GtHardware }
    $p.GpuName = (UI 'tbGpu').Text.Trim()
    $p.CpuName = (UI 'tbCpu').Text.Trim()
    $d = 0.0
    $ci = [Globalization.CultureInfo]::InvariantCulture
    $ns = [Globalization.NumberStyles]::Float
    if ([double]::TryParse((UI 'tbGpuScore').Text, $ns, $ci, [ref]$d)) { $p.GpuScore = $d }
    if ([double]::TryParse((UI 'tbVram').Text, $ns, $ci, [ref]$d)) { $p.VramGB = $d }
    if ([double]::TryParse((UI 'tbCpuScore').Text, $ns, $ci, [ref]$d)) { $p.CpuScore = $d }
    if ([double]::TryParse((UI 'tbRam').Text, $ns, $ci, [ref]$d)) { $p.RamGB = $d }
    if ([double]::TryParse((UI 'tbHz').Text, $ns, $ci, [ref]$d)) { $p.RefreshHz = $d }
    if ([double]::TryParse((UI 'tbTarget').Text, $ns, $ci, [ref]$d) -and $d -gt 0) { $p.TargetFps = $d }
    if ((UI 'tbRes').Text -match '^\s*(\d+)\s*[xX]\s*(\d+)\s*$') { $p.ResX = [int]$matches[1]; $p.ResY = [int]$matches[2] }
    if ((UI 'rbVis').IsChecked) { $p.Mode = 'Visibility' } elseif ((UI 'rbQual').IsChecked) { $p.Mode = 'Quality' } else { $p.Mode = 'Balanced' }
    return $p
}

function Update-GameTiles {
    $items = New-Object System.Collections.Generic.List[GtGameItem]
    foreach ($g in $script:Games) {
        $n = @(Find-GtGameFiles $g).Count
        $it = New-Object GtGameItem
        $it.Name = $g.name; $it.Game = $g
        if ($n -gt 0) { $it.Status = "Settings found on this PC" } else { $it.Status = "No settings file found yet" }
        $items.Add($it)
    }
    (UI 'lbGames').ItemsSource = $items
}

# ---- the dial: 270 degree sweep, starts bottom-left (135 deg on screen) and runs clockwise
function New-GtArc([double]$a0, [double]$a1) {
    $cx = 135.0; $cy = 135.0; $r = 112.0
    if ($a1 - $a0 -lt 0.5) { $a1 = $a0 + 0.5 }
    $r0 = $a0 * [math]::PI / 180; $r1 = $a1 * [math]::PI / 180
    $fig = New-Object Windows.Media.PathFigure
    $fig.StartPoint = New-Object Windows.Point(($cx + $r * [math]::Cos($r0)), ($cy + $r * [math]::Sin($r0)))
    $end = New-Object Windows.Point(($cx + $r * [math]::Cos($r1)), ($cy + $r * [math]::Sin($r1)))
    $seg = New-Object Windows.Media.ArcSegment($end, (New-Object Windows.Size($r, $r)), 0, (($a1 - $a0) -gt 180), [Windows.Media.SweepDirection]::Clockwise, $true)
    $fig.Segments.Add($seg)
    $geo = New-Object Windows.Media.PathGeometry
    $geo.Figures.Add($fig)
    return $geo
}

function Set-Gauge([double]$now, [double]$after, [double]$target, [double]$scaleMax) {
    $ang = { param($v) 135.0 + 270.0 * [math]::Min([math]::Max($v / $scaleMax, 0), 1) }
    (UI 'pTrack').Data = New-GtArc 135 404.5
    (UI 'pAfter').Data = New-GtArc 135 (& $ang $after)
    (UI 'pNow').Data = New-GtArc 135 (& $ang $now)
    $ta = (& $ang $target) * [math]::PI / 180
    $ln = UI 'lnTarget'
    $ln.Visibility = 'Visible'
    $ln.X1 = 135 + 100 * [math]::Cos($ta); $ln.Y1 = 135 + 100 * [math]::Sin($ta)
    $ln.X2 = 135 + 124 * [math]::Cos($ta); $ln.Y2 = 135 + 124 * [math]::Sin($ta)
}

function Start-GaugeSweep([double]$now, [double]$after, [double]$target) {
    $top = [math]::Max([math]::Max($now, $after), $target) * 1.2
    $script:G = @{ Now = $now; After = $after; Target = $target; Max = ([math]::Ceiling($top / 50.0) * 50.0); T = 0 }
    if ($script:GTimer) { $script:GTimer.Stop() }
    $script:GTimer = New-Object Windows.Threading.DispatcherTimer
    $script:GTimer.Interval = [TimeSpan]::FromMilliseconds(16)
    $script:GTimer.Add_Tick({
        $script:G.T += 1
        $p = [math]::Min($script:G.T / 36.0, 1.0)
        $e = 1 - [math]::Pow(1 - $p, 3)      # ease-out: the needle settles instead of stopping dead
        Set-Gauge ($script:G.Now * $e) ($script:G.After * $e) $script:G.Target $script:G.Max
        (UI 'tbBig').Text = ('{0:N0}' -f ($script:G.After * $e))
        if ($p -ge 1.0) { $script:GTimer.Stop() }
    })
    (UI 'tbBigSub').Text = "FPS after tuning`ntarget $([int]$target)"
    $script:GTimer.Start()
}

function Show-Result($r, $game) {
    $rows = New-Object System.Collections.Generic.List[GtRow]
    foreach ($c in $r.Changes) {
        $row = New-Object GtRow
        $row.Apply = [bool]$c.Apply
        $row.Setting = (Show-GtFriendlyKey $c.Key)
        $row.Current = $c.Old; $row.Recommended = $c.New; $row.Why = $c.Why
        $row.Confidence = $c.Conf; $row.Change = $c
        $rows.Add($row)
    }
    (UI 'dgChanges').ItemsSource = $null
    (UI 'dgChanges').ItemsSource = $rows
    if ($r.Changes.Count -eq 0) { $sum = ('{0} is already set up for {1:N0} FPS.' -f $game.name, $r.Target) }
    else { $sum = ('{0}: {1:N0} to {2:N0} FPS' -f $game.name, $r.FpsBefore, $r.FpsAfter) }
    (UI 'tbSummary').Text = $sum
    $leg = ('Dark line is now, amber is after tuning, the tick is your {0:N0} FPS target.' -f $r.Target)
    if (-not $r.Calibrated) { $leg += ' These are estimates until you enter your current FPS.' }
    (UI 'tbLegend').Text = $leg
    (UI 'tbNotes').Text = (($r.Notes | ForEach-Object { [string][char]0x2013 + ' ' + $_ }) -join "`n")
    Start-GaugeSweep $r.FpsBefore $r.FpsAfter $r.Target
    $k = @($r.Kept | ForEach-Object { '{0} = {1}  -  {2}' -f (Show-GtFriendlyKey $_.Key), $_.Value, $_.Note })
    if ($k.Count -gt 0) { (UI 'tbKept').Text = "Advice / left alone:`n" + ($k -join "`n") } else { (UI 'tbKept').Text = '' }
    $script:Last = $r
}

function Invoke-Scan {
    $sel = (UI 'lbGames').SelectedItem
    if (-not $sel) { [void]$script:Box.Show('Pick a game tile first.', 'SM Tuner'); return }
    $g = $sel.Game
    $prof = Get-UiProfile; Save-GtProfile $prof
    $paths = @(Find-GtGameFiles $g)
    if ($paths.Count -eq 0) {
        (UI 'tbSummary').Text = "$($g.name): no settings file found"
        (UI 'tbNotes').Text = "Launch the game once and change a graphics option so it writes its config, then scan again."
        (UI 'dgChanges').ItemsSource = $null; (UI 'tbKept').Text = ''
        return
    }
    $files = @($paths | ForEach-Object { Read-GtConfig $_ $g.format })
    $script:LastFiles = $files
    $obs = 0.0
    [void][double]::TryParse((UI 'tbObserved').Text, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$obs)
    $r = Invoke-GtOptimize -Profile $prof -Game $g -Files $files -Observed $obs -Mode $prof.Mode
    Show-Result $r $g
    $entryCount = ($files | ForEach-Object { $_.Entries.Count } | Measure-Object -Sum).Sum
    Set-Status ("Read {0} setting(s) from {1} file(s). Nothing is written until you press Apply (a backup is made first)." -f $entryCount, $files.Count)
}

# ----------------------------------------------------------------- events
(UI 'btnDetect').Add_Click({
    try {
        Set-Status 'Detecting hardware...'
        $p = Get-GtHardware; Save-GtProfile $p; Set-UiFromProfile $p
        Set-Status 'PC re-detected and saved.'
    } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
(UI 'btnSaveProfile').Add_Click({
    try { Save-GtProfile (Get-UiProfile); Set-Status 'Profile saved.' } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
(UI 'lbGames').Add_SelectionChanged({
    $sel = (UI 'lbGames').SelectedItem
    if ($sel) {
        (UI 'tbGameTip').Text = (@($sel.Game.tips) | Select-Object -First 1)
        if ($sel.Game.learn) { (UI 'btnLearn').Visibility = 'Visible' } else { (UI 'btnLearn').Visibility = 'Collapsed' }
    }
})
(UI 'btnScan').Add_Click({
    try { Invoke-Scan } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
(UI 'btnApply').Add_Click({
    try {
        $sel = (UI 'lbGames').SelectedItem
        if (-not $sel -or -not $script:Last) { [void]$script:Box.Show('Scan a game first.', 'SM Tuner'); return }
        $chosen = @((UI 'dgChanges').ItemsSource | Where-Object { $_.Apply } | ForEach-Object { $_.Change })
        if ($chosen.Count -eq 0) { [void]$script:Box.Show('No changes are ticked.', 'SM Tuner'); return }
        $ans = $script:Box.Show("Apply $($chosen.Count) change(s) to $($sel.Name)?`n`nClose the game and its launcher first, or it will overwrite them when it exits. A backup is saved before anything is written.", 'SM Tuner', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { return }
        $res = Invoke-GtApply $chosen $sel.Name
        $msg = "Applied $($res.Applied) change(s). Backup: $($res.BackupDir)"
        if ($res.Errors.Count -gt 0) { $msg += "`n" + ($res.Errors -join "`n") }
        Set-Status $msg
        Invoke-Scan
        Set-Status $msg
    } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
(UI 'btnRestore').Add_Click({
    try {
        $sel = (UI 'lbGames').SelectedItem
        $name = ''; if ($sel) { $name = $sel.Name }
        $bk = @(Get-GtBackups $name) | Select-Object -First 1
        if (-not $bk) { [void]$script:Box.Show('No backup found for this game yet.', 'SM Tuner'); return }
        $ans = $script:Box.Show("Restore the backup from $($bk.Created)?`nThis overwrites the game's current settings file.", 'SM Tuner', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { return }
        $n = Restore-GtBackup $bk.Dir
        Invoke-Scan
        Set-Status "Restored $n file(s) from $($bk.Created)."
    } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
(UI 'btnFolder').Add_Click({
    $d = Join-Path (Get-GtDataDir) 'backups'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    Start-Process explorer.exe $d
})

# ----------------------------------------------------------------- dialogs
function New-GtDialog([string]$file) {
    $x = Get-Content -LiteralPath (Join-Path $script:Root "lib\$file") -Raw -Encoding UTF8
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$x)))
    $w.Resources.MergedDictionaries.Add($win.Resources)
    $w.Owner = $win
    return $w
}

# message boxes in the app's own look, in place of the plain Windows ones
function Show-GtMessage([string]$text, [string]$title = 'SM Tuner', [string]$buttons = 'OK', [string]$icon = '', [switch]$AskText) {
    try {
        $w = New-GtDialog 'Message.xaml'
        if ($script:LW -and $script:LW.IsVisible) { $w.Owner = $script:LW }
        $w.Title = $title
        $w.FindName('tbMessage').Text = $text
        $yes = $w.FindName('btnYes'); $no = $w.FindName('btnNo')
        if ($buttons -eq 'YesNo') { $yes.Content = 'Yes' }
        elseif ($AskText) { $no.Content = 'Cancel'; $w.FindName('tbInput').Visibility = 'Visible'; $w.Add_ContentRendered({ [void]$this.FindName('tbInput').Focus() }) }
        else { $no.Visibility = 'Collapsed'; $yes.IsCancel = $true }
        $yes.Add_Click({ [Windows.Window]::GetWindow($this).DialogResult = $true })
        $ok = $w.ShowDialog()
    } catch {
        # if the styled box cannot be shown, the message still has to reach the user
        if ($AskText) { return '' }
        return "$([Windows.MessageBox]::Show($text, $title, $buttons))"
    }
    if ($AskText) { if ($ok) { return $w.FindName('tbInput').Text } else { return '' } }
    if ($buttons -eq 'YesNo') { if ($ok) { return 'Yes' } else { return 'No' } }
    return 'OK'
}
# the same call shape as [Windows.MessageBox]::Show
$script:Box = New-Object PSObject
$script:Box | Add-Member -MemberType ScriptMethod -Name Show -Value { Show-GtMessage @args }

# render a dialog to a PNG after it has been laid out, then close it (used to check the design)
function Add-GtDialogShot($w, [string]$path) {
    if (-not $path) { return }
    $script:DlgWin = $w; $script:DlgPath = $path
    $w.Add_ContentRendered({
        $script:DlgTimer = New-Object Windows.Threading.DispatcherTimer
        $script:DlgTimer.Interval = [TimeSpan]::FromMilliseconds(900)
        $script:DlgTimer.Add_Tick({
            $script:DlgTimer.Stop()
            $dw = $script:DlgWin
            $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$dw.ActualWidth, [int]$dw.ActualHeight, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
            $rtb.Render($dw)
            $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
            $fs = [IO.File]::Create($script:DlgPath); $enc.Save($fs); $fs.Close()
            $dw.Close()
        })
        $script:DlgTimer.Start()
    })
}

# ---- learn mode
function LUI([string]$n) { return $script:LW.FindName($n) }

function Read-LearnFiles {
    $g = $script:LG
    return @(Find-GtGameFiles $g | ForEach-Object { Read-GtConfig $_ $g.format })
}

function Update-LearnView {
    $g = $script:LG
    $L = Get-GtLearned $g.id
    $lines = @()
    foreach ($r in @($L.Records)) {
        $name = $r.Key; if ($r.Label) { $name = "$($r.Label) ($($r.Key))" }
        $bits = @()
        if ($null -ne $r.Low) { $bits += "lowest $($r.Low)" }
        if ($null -ne $r.High) { $bits += "highest $($r.High)" }
        $lines += ('{0}: {1}. Values seen: {2}' -f $name, ($bits -join ', '), ($r.Seen -join ', '))
    }
    if ($lines.Count -gt 0) { (LUI 'tbLearned').Text = "Learned so far`n" + ($lines -join "`n") }
    else { (LUI 'tbLearned').Text = 'Nothing learned yet. Each option you teach it is listed here.' }
}

function Invoke-LearnRecord([string]$kind) {
    $g = $script:LG
    try {
        $files = Read-LearnFiles
        if ($files.Count -eq 0) { (LUI 'tbLearnLog').Text = "No settings file found. Start $($g.name) once so it writes one."; return }
        $label = (LUI 'tbLearnLabel').Text.Trim()
        $found = @(Compare-GtSnapshot $g $files $kind $label)
        if ($found.Count -eq 0) {
            (LUI 'tbLearnLog').Text = 'Nothing changed since the snapshot. Check that you applied the option and quit the game, then try again.'
            return
        }
        $names = @($found | ForEach-Object { $_.Key } | Select-Object -Unique)
        if ($names.Count -gt 1) {
            $ans = $script:Box.Show("These $($names.Count) options changed: $($names -join ', ').`n`nRecord all of them as $kind? Choose No if you changed more than one thing and want to start over with a new snapshot.", 'SM Tuner', 'YesNo', 'Question')
            if ($ans -ne 'Yes') { (LUI 'tbLearnLog').Text = 'Nothing recorded. Take a new snapshot and change one option at a time.'; return }
        }
        $done = @(Compare-GtSnapshot $g $files $kind $label -Commit)
        $first = $done | Select-Object -First 1
        $what = ($done | ForEach-Object { "$($_.Key) $($_.Old) to $($_.New)" } | Select-Object -Unique) -join '; '
        (LUI 'tbLearnLog').Text = "Recorded as $($kind): $what. Change the next option in the game, or press Done."
        (LUI 'tbLearnLabel').Text = ''
        Update-LearnView
    } catch { (LUI 'tbLearnLog').Text = $_.Exception.Message }
}

function Show-LearnDialog($g, [string]$shot = '') {
    $w = New-GtDialog 'Learn.xaml'
    $script:LW = $w; $script:LG = $g
    $w.Title = 'Teach scales: ' + $g.name
    (LUI 'tbLearnTitle').Text = "Teach the app $($g.name)'s scales"
    (LUI 'tbLearnIntro').Text = "$($g.name) saves graphics quality as plain numbers and does not say which number is best. Show the app by changing one option at a time in the game. It only ever writes numbers it has seen the game write itself."
    $L = Get-GtLearned $g.id
    if (@($L.Baseline).Count -gt 0) { (LUI 'tbLearnLog').Text = "A snapshot of $(@($L.Baseline).Count) settings is saved. Change one option in the game, quit it, then use step 3." }
    Update-LearnView
    (LUI 'btnSnap').Add_Click({
        try {
            $files = Read-LearnFiles
            if ($files.Count -eq 0) { (LUI 'tbLearnLog').Text = "No settings file found. Start $($script:LG.name) once so it writes one."; return }
            $n = New-GtSnapshot $script:LG $files
            (LUI 'tbLearnLog').Text = "Snapshot saved at $((Get-Date).ToString('HH:mm')) ($n settings). Now change one option in the game and quit it."
        } catch { (LUI 'tbLearnLog').Text = $_.Exception.Message }
    })
    (LUI 'btnLow').Add_Click({ Invoke-LearnRecord 'low' })
    (LUI 'btnHigh').Add_Click({ Invoke-LearnRecord 'high' })
    (LUI 'btnForget').Add_Click({
        $ans = $script:Box.Show("Forget everything the app learned about $($script:LG.name)?", 'SM Tuner', 'YesNo', 'Question')
        if ($ans -eq 'Yes') { Clear-GtLearned $script:LG.id; (LUI 'tbLearnLog').Text = 'Forgotten. Take a new snapshot to start again.'; Update-LearnView }
    })
    (LUI 'btnLearnClose').Add_Click({ $script:LW.Close() })
    Add-GtDialogShot $w $shot
    [void]$w.ShowDialog()
}

# ---- mouse sensitivity
function SUI([string]$n) { return $script:SW.FindName($n) }

function Update-SensView {
    $ci = [Globalization.CultureInfo]::InvariantCulture; $ns = [Globalization.NumberStyles]::Float
    $dpi = 0.0; $sens = 0.0
    [void][double]::TryParse((SUI 'tbDpi').Text, $ns, $ci, [ref]$dpi)
    [void][double]::TryParse((SUI 'tbSens').Text.Replace(',', '.'), $ns, $ci, [ref]$sens)
    $src = 'apex'; if ((SUI 'rbSR6').IsChecked) { $src = 'r6' } elseif ((SUI 'rbSCod').IsChecked) { $src = 'cod' }
    $sg = Get-GtSensGame $src
    switch ($src) { 'r6' { (SUI 'lblSens').Text = 'Siege horizontal sensitivity' } 'cod' { (SUI 'lblSens').Text = 'Call of Duty Mouse Sensitivity' } default { (SUI 'lblSens').Text = 'Apex Mouse Sensitivity' } }
    $cm = Get-GtCm360 $dpi $sens $sg.Yaw
    if ($cm -le 0) {
        (SUI 'tbCm').Text = '--'; (SUI 'tbEdpi').Text = '--'
        foreach ($n in 'tbOutApex', 'tbOutR6', 'tbOutCod') { (SUI $n).Text = '' }
        return
    }
    (SUI 'tbCm').Text = ('{0:N1} cm' -f $cm)
    (SUI 'tbEdpi').Text = ('{0:N0}' -f ($dpi * $sens))
    $ctl = @{ apex = 'tbOutApex'; r6 = 'tbOutR6'; cod = 'tbOutCod' }
    foreach ($g in $script:GtSensGames) {
        $v = Get-GtSensForCm $dpi $cm $g.Yaw
        $suffix = ''; if ($g.Id -eq $src) { $suffix = '   (the one you entered)' }
        (SUI $ctl[$g.Id]).Text = ('{0}:  {1:N2}{2}' -f $g.Name, $v, $suffix)
    }
}

function Initialize-GtSensPage($page) {
    $script:SW = $page
    $d = Get-GtSensSaved
    (SUI 'tbDpi').Text = "$($d.Dpi)"; (SUI 'tbSens').Text = "$($d.Sens)"
    switch ($d.Game) { 'r6' { (SUI 'rbSR6').IsChecked = $true } 'cod' { (SUI 'rbSCod').IsChecked = $true } default { (SUI 'rbSApex').IsChecked = $true } }
    Update-SensView
    (SUI 'tbDpi').Add_TextChanged({ Update-SensView })
    (SUI 'tbSens').Add_TextChanged({ Update-SensView })
    foreach ($n in 'rbSApex', 'rbSR6', 'rbSCod') { (SUI $n).Add_Checked({ Update-SensView }) }
}

# remembers what was typed, if it is usable
function Save-GtSensPage {
    $ci = [Globalization.CultureInfo]::InvariantCulture; $ns = [Globalization.NumberStyles]::Float
    $dpi = 0.0; $sens = 0.0
    if ([double]::TryParse((SUI 'tbDpi').Text, $ns, $ci, [ref]$dpi) -and [double]::TryParse((SUI 'tbSens').Text.Replace(',', '.'), $ns, $ci, [ref]$sens) -and $dpi -gt 0 -and $sens -gt 0) {
        $src = 'apex'; if ((SUI 'rbSR6').IsChecked) { $src = 'r6' } elseif ((SUI 'rbSCod').IsChecked) { $src = 'cod' }
        Save-GtSens ([pscustomobject]@{ Dpi = $dpi; Game = $src; Sens = $sens })
    }
}

# ---- the three areas of the window
function New-GtPage([string]$file, [string]$slot) {
    $x = Get-Content -LiteralPath (Join-Path $script:Root "lib\$file") -Raw -Encoding UTF8
    $page = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$x)))
    [void](UI $slot).Children.Add($page)
    return $page
}

function Show-GtArea([string]$area) {
    if ((UI 'pageSens').Visibility -eq 'Visible' -and $area -ne 'Sens') { Save-GtSensPage }
    foreach ($n in 'Game', 'Sens', 'Monitor') {
        $v = 'Collapsed'; if ($n -eq $area) { $v = 'Visible' }
        (UI "page$n").Visibility = $v
    }
    if ($area -eq 'Monitor') { Open-GtMonitorPage }
}

# ---- updates: only ever from the GitHub repository the user entered, and only after a yes
function Invoke-UpdateCheck([bool]$silent) {
    $src = Get-GtUpdateSource
    if (-not $src) {
        if ($silent) { return }
        $ans = Show-GtMessage "Enter the GitHub repository that holds SM Tuner, as owner/name (for example yourname/GameTuner). The app will check it for new versions." 'Where should updates come from?' -AskText
        if (-not $ans.Trim()) { return }
        $src = Set-GtUpdateSource $ans
    }
    $mine = Get-GtLocalVersion
    try { $theirs = Get-GtRemoteVersion $src }
    catch {
        if (-not $silent) { [void]$script:Box.Show("Could not reach $($src.Repo). Check the name and your connection.`n`n$($_.Exception.Message)", 'SM Tuner') }
        return
    }
    if ($theirs -le $mine) {
        if (-not $silent) { [void]$script:Box.Show("You are up to date (version $mine).", 'SM Tuner') }
        return
    }
    $ans = $script:Box.Show("Version $theirs is available (you have $mine).`n`nInstall it now? Your PC profile, backups and learned scales are kept. The app restarts afterwards.", 'SM Tuner', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    (UI 'navGame').IsChecked = $true
    Set-Status 'Downloading the update...'
    $win.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Render)
    try { [void](Install-GtUpdate $src) }
    catch { [void]$script:Box.Show("The update was not installed.`n`n$($_.Exception.Message)", 'SM Tuner'); Set-Status 'Update failed. Nothing was changed.'; return }
    Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    $win.Close()
}

(UI 'btnUpdate').Add_Click({
    try { Invoke-UpdateCheck $false } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})

(UI 'btnLearn').Add_Click({
    try {
        $sel = (UI 'lbGames').SelectedItem
        if ($sel -and $sel.Game.learn) { Show-LearnDialog $sel.Game }
    } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})
Initialize-GtSensPage (New-GtPage 'Sens.xaml' 'pageSens')
Initialize-GtMonitorPage (New-GtPage 'Monitor.xaml' 'pageMonitor')
foreach ($n in 'Game', 'Sens', 'Monitor') {
    (UI "nav$n").Tag = $n
    (UI "nav$n").Add_Checked({ try { Show-GtArea $this.Tag } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') } })
}
$win.Add_Closing({
    try { Save-GtSensPage } catch { }
    Close-GtMonitors $script:Monitors; $script:Monitors = @()
})

# ----------------------------------------------------------------- start
$win.Add_Loaded({
    try {
        $p = Get-GtProfile
        if (-not $p) { Set-Status 'First run: detecting your PC...'; $p = Get-GtHardware; Save-GtProfile $p }
        Set-UiFromProfile $p
        Update-GameTiles
        $tiles = (UI 'lbGames').Items
        for ($i = 0; $i -lt $tiles.Count; $i++) { if ($tiles[$i].Status -like 'Settings found*') { (UI 'lbGames').SelectedIndex = $i; break } }
        Set-Status 'Ready. Pick a game and press Scan & optimize.'
        $win.Title = "SM Tuner $(Get-GtLocalVersion)"
        if (-not $Screenshot -and -not $Dialog) {
            $win.Dispatcher.BeginInvoke([Action]{ try { Invoke-UpdateCheck $true } catch { } }, [Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
        }
        if ($Dialog -eq 'learn') {
            $win.Dispatcher.BeginInvoke([Action]{
                $g = $script:Games | Where-Object { $_.id -eq 'r6siege' } | Select-Object -First 1
                Show-LearnDialog $g $Screenshot
                $win.Close()
            }, [Windows.Threading.DispatcherPriority]::ApplicationIdle) | Out-Null
        } elseif ($Dialog -eq 'sens') { (UI 'navSens').IsChecked = $true }
        elseif ($Dialog -eq 'monitor') { (UI 'navMonitor').IsChecked = $true }
        elseif ($Screenshot) {
            (UI 'tbObserved').Text = '110'
            Invoke-Scan
        }
    } catch { [void]$script:Box.Show($_.Exception.Message, 'SM Tuner') }
})

if ($Screenshot -and $Dialog -ne 'learn') {
    $win.Add_ContentRendered({
        $script:ShotTimer = New-Object Windows.Threading.DispatcherTimer
        $script:ShotTimer.Interval = [TimeSpan]::FromMilliseconds(1200)
        $script:ShotTimer.Add_Tick({
            $script:ShotTimer.Stop()
            $w = [int]$win.ActualWidth; $h = [int]$win.ActualHeight
            $rtb = New-Object Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
            $rtb.Render($win)
            $enc = New-Object Windows.Media.Imaging.PngBitmapEncoder
            $enc.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($rtb))
            $fs = [IO.File]::Create($Screenshot); $enc.Save($fs); $fs.Close()
            $win.Close()
        })
        $script:ShotTimer.Start()
    })
}

[void]$win.ShowDialog()
