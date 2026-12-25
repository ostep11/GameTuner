# MonitorUi.ps1 - the "Monitor color match" area and the side by side test screen.

function MUI([string]$n) { return $script:MW.FindName($n) }

# puts a borderless window over one monitor. Positions are set through Windows itself because
# WPF units differ from pixels when the monitors use different scaling.
function Show-GtOnMonitor($w, $m) {
    $w.WindowStartupLocation = 'Manual'
    $helper = New-Object Windows.Interop.WindowInteropHelper($w)
    $h = $helper.EnsureHandle()
    [void][GtDdc]::SetWindowPos($h, [IntPtr]::Zero, $m.X, $m.Y, $m.Width, $m.Height, 0x0014)
    $w.Show()
    [void][GtDdc]::SetWindowPos($h, [IntPtr]::Zero, $m.X, $m.Y, $m.Width, $m.Height, 0x0014)
}

function New-GtPlainWindow {
    $w = New-Object Windows.Window
    $w.WindowStyle = 'None'; $w.ResizeMode = 'NoResize'; $w.ShowInTaskbar = $false
    $w.Background = [Windows.Media.Brushes]::Black
    return $w
}

# the same colours on both screens, so the eye compares like with like
function New-GtPatchWindow([string]$caption) {
    $w = New-GtPlainWindow
    $root = New-Object Windows.Controls.DockPanel
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $caption; $t.Foreground = [Windows.Media.Brushes]::Gray; $t.FontSize = 16
    $t.HorizontalAlignment = 'Center'; $t.Margin = '0,10,0,10'
    [Windows.Controls.DockPanel]::SetDock($t, 'Top')
    [void]$root.Children.Add($t)
    $grid = New-Object Windows.Controls.Primitives.UniformGrid
    $grid.Columns = 4; $grid.Rows = 2; $grid.Margin = '40,0,40,230'
    foreach ($hex in '#FFFFFF', '#BFBFBF', '#808080', '#262626', '#D03030', '#30A040', '#3050D0', '#D8A58A') {
        $b = New-Object Windows.Controls.Border
        $b.Background = [Windows.Media.BrushConverter]::new().ConvertFromString($hex)
        [void]$grid.Children.Add($b)
    }
    [void]$root.Children.Add($grid)
    $w.Content = $root
    return $w
}

function Show-GtIdentify {
    $script:IdWins = @()
    foreach ($m in $script:Monitors) {
        $w = New-GtPlainWindow
        $w.Topmost = $true
        $t = New-Object Windows.Controls.TextBlock
        $t.Text = "$($m.Number)`n$($m.Name)"; $t.Foreground = [Windows.Media.Brushes]::White
        $t.FontSize = 64; $t.TextAlignment = 'Center'
        $t.HorizontalAlignment = 'Center'; $t.VerticalAlignment = 'Center'
        $w.Content = $t
        Show-GtOnMonitor $w $m
        $script:IdWins += $w
    }
    $script:IdTimer = New-Object Windows.Threading.DispatcherTimer
    $script:IdTimer.Interval = [TimeSpan]::FromSeconds(3)
    $script:IdTimer.Add_Tick({ $script:IdTimer.Stop(); foreach ($w in $script:IdWins) { $w.Close() } })
    $script:IdTimer.Start()
}

function Get-GtSelectedMain {
    $i = (MUI 'cbMain').SelectedIndex
    if ($i -lt 0) { return $null }
    return $script:Monitors[$i]
}

function Get-GtSelectedSide {
    $i = (MUI 'cbSide').SelectedIndex
    if ($i -lt 0) { return $null }
    return $script:SideMonitors[$i]
}

function Update-GtMonitorPlan {
    $main = Get-GtSelectedMain
    if (-not $main) { return }
    $script:SideMonitors = @($script:Monitors | Where-Object { $_.Number -ne $main.Number })
    $rows = New-Object System.Collections.Generic.List[GtMonRow]
    foreach ($t in $script:SideMonitors) {
        foreach ($r in (Get-GtMonitorPlan $main $t)) {
            $row = New-Object GtMonRow
            $row.Apply = $r.CanApply -and $r.Tick; $row.Monitor = $t.Label; $row.Setting = $r.Setting
            $row.Main = $r.Main; $row.Now = $r.Now; $row.SetTo = $r.SetTo; $row.Note = $r.Note
            $row.Plan = $r; $row.Target = $t
            $rows.Add($row)
        }
    }
    (MUI 'dgMon').ItemsSource = $null
    (MUI 'dgMon').ItemsSource = $rows
    $keep = (MUI 'cbSide').SelectedIndex
    (MUI 'cbSide').ItemsSource = @($script:SideMonitors | ForEach-Object { $_.Label })
    if ($keep -lt 0 -or $keep -ge $script:SideMonitors.Count) { $keep = 0 }
    (MUI 'cbSide').SelectedIndex = $keep

    $msg = @()
    if ($main.Values.Count -eq 0) { $msg += "$($main.Name) does not answer the PC. Turn on DDC/CI in its on-screen menu, then press Scan again." }
    elseif ($script:SideMonitors.Count -eq 0) { $msg += 'Only one monitor was found, so there is nothing to match yet.' }
    else {
        $deaf = @($script:SideMonitors | Where-Object { $_.Values.Count -eq 0 })
        foreach ($d in $deaf) { $msg += "$($d.Label) does not answer the PC. Turn on DDC/CI in its menu if it has that option. If not, type the numbers in with its buttons." }
        if (@($rows | Where-Object { $_.Plan.CanApply -and $_.Plan.Tick }).Count -eq 0 -and $deaf.Count -eq 0) { $msg += 'The other monitors already have these numbers. If they still look different, use Match by eye.' }
        else { $msg += 'These numbers are a starting point. Two different panels can show the same number differently, so finish with Match by eye.' }
    }
    if ($main.Values.Count -gt 0) { $msg += Get-GtMatchFactors $script:Monitors $main }
    (MUI 'tbMonStatus').Text = ($msg -join ' ')
}

function Invoke-GtMonitorScan {
    (MUI 'tbMonStatus').Text = 'Reading your monitors. This takes a few seconds...'
    $script:MW.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Render)
    $wanted = Get-GtMainMonitorKey
    $now = Get-GtSelectedMain
    if ($now) { $wanted = $now.Key }
    Close-GtMonitors $script:Monitors
    $script:Monitors = @(Get-GtMonitors)
    $script:Filling = $true
    (MUI 'cbMain').ItemsSource = @($script:Monitors | ForEach-Object { $_.Label })
    $pick = -1
    for ($i = 0; $i -lt $script:Monitors.Count; $i++) { if ($script:Monitors[$i].Key -eq $wanted) { $pick = $i } }
    if ($pick -lt 0) { for ($i = 0; $i -lt $script:Monitors.Count; $i++) { if ($script:Monitors[$i].Primary) { $pick = $i } } }
    if ($pick -lt 0 -and $script:Monitors.Count -gt 0) { $pick = 0 }
    (MUI 'cbMain').SelectedIndex = $pick
    $script:Filling = $false
    if ($script:Monitors.Count -eq 0) { (MUI 'tbMonStatus').Text = 'No monitors could be read.'; return }
    Update-GtMonitorPlan
}

function Invoke-GtMonitorApplyChecked {
    $chosen = @((MUI 'dgMon').ItemsSource | Where-Object { $_.Apply -and $null -ne $_.Plan.Value })
    if ($chosen.Count -eq 0) { [void][Windows.MessageBox]::Show('No changes are ticked.', 'SM Tuner'); return }
    $names = @($chosen | ForEach-Object { $_.Monitor } | Select-Object -Unique)
    $ans = [Windows.MessageBox]::Show("Change $($chosen.Count) setting(s) on $($names -join ' and ')?`n`nThe current values are saved first, and Undo puts them back.", 'SM Tuner', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    (MUI 'tbMonStatus').Text = 'Writing to the monitors...'
    $script:MW.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Render)
    $failed = @()
    foreach ($n in $names) {
        $mine = @($chosen | Where-Object { $_.Monitor -eq $n })
        $bad = @(Invoke-GtMonitorApply $mine[0].Target @($mine | ForEach-Object { $_.Plan }))
        if ($bad.Count -gt 0) { $failed += "$n did not accept: $($bad -join ', ')." }
    }
    Update-GtMonitorPlan
    if ($failed.Count -gt 0) { (MUI 'tbMonStatus').Text = ($failed -join ' ') }
    else { (MUI 'tbMonStatus').Text = 'Done. Now press Match by eye to check the two screens side by side.' }
}

function Invoke-GtMonitorUndo {
    $t = Get-GtSelectedSide
    if (-not $t) { return }
    $b = @(Get-GtMonitorBackups $t) | Select-Object -First 1
    if (-not $b) { [void][Windows.MessageBox]::Show("Nothing to undo for $($t.Label).", 'SM Tuner'); return }
    $ans = [Windows.MessageBox]::Show("Put $($t.Label) back to how it was at $($b.Data.Created)?", 'SM Tuner', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    Restore-GtMonitorBackup $t $b
    Update-GtMonitorPlan
    (MUI 'tbMonStatus').Text = "$($t.Label) is back to how it was at $($b.Data.Created)."
}

# side by side test colours plus live sliders for the monitor being matched
function Show-GtEyeMatch {
    $main = Get-GtSelectedMain
    $side = Get-GtSelectedSide
    if (-not $main -or -not $side) { return }
    $backup = $null
    if ($side.Values.Count -gt 0) {
        $backup = Save-GtMonitorBackup $side
        $user = @($side.Presets | Where-Object { $script:GtUserPresets -contains $_ }) | Select-Object -First 1
        if ($user -and ($script:GtUserPresets -notcontains (Get-GtPresetValue $side))) {
            $ans = [Windows.MessageBox]::Show("Switch $($side.Label) to its User color mode?`n`nRed, green and blue can usually only be adjusted in that mode. Undo puts it back.", 'SM Tuner', 'YesNo', 'Question')
            if ($ans -eq 'Yes') { [void](Set-GtMonitorPreset $side $user $backup) }
        }
    }

    $script:EyeSide = $side
    $script:EyePending = @{}
    $script:EyeWins = @()
    $a = New-GtPatchWindow "Your main monitor: $($main.Name). Leave this one alone."
    $b = New-GtPatchWindow "Matching this one: $($side.Name)"
    Show-GtOnMonitor $a $main
    Show-GtOnMonitor $b $side
    $script:EyeWins = @($a, $b)

    $panel = New-GtDialog 'MonitorEye.xaml'
    $script:EyePanel = $panel
    $panel.WindowStartupLocation = 'Manual'
    $panel.Owner = $a
    $host2 = $panel.FindName('spSliders')
    $count = 0
    foreach ($s in $script:GtVcp) {
        $code = [int]$s.Code
        if ($code -eq 0x14 -or $code -eq 0x87 -or -not $side.Values.ContainsKey($code)) { continue }
        $v = $side.Values[$code]
        $line = New-Object Windows.Controls.DockPanel
        $line.Margin = '0,3,0,3'
        $name = New-Object Windows.Controls.TextBlock
        $name.Text = $s.Name; $name.Width = 120; $name.VerticalAlignment = 'Center'
        $val = New-Object Windows.Controls.TextBlock
        $val.Width = 170; $val.TextAlignment = 'Right'; $val.VerticalAlignment = 'Center'
        $hint = ''
        if ($main.Values.ContainsKey($code)) { $hint = "   main: $(Format-GtLevel $main.Values[$code])" }
        $val.Text = "$($v.Cur)$hint"
        [Windows.Controls.DockPanel]::SetDock($name, 'Left')
        [Windows.Controls.DockPanel]::SetDock($val, 'Right')
        $sl = New-Object Windows.Controls.Slider
        $sl.Minimum = 0; $sl.Maximum = $v.Max; $sl.Value = $v.Cur
        $sl.IsSnapToTickEnabled = $true; $sl.TickFrequency = 1; $sl.SmallChange = 1; $sl.LargeChange = 5
        $sl.Tag = @{ Code = $code; Text = $val; Hint = $hint }
        $sl.Add_ValueChanged({
            $tag = $this.Tag
            $tag.Text.Text = "$([int]$this.Value)$($tag.Hint)"
            $script:EyePending[$tag.Code] = [int]$this.Value
        })
        [void]$line.Children.Add($name); [void]$line.Children.Add($val); [void]$line.Children.Add($sl)
        [void]$host2.Children.Add($line)
        $count++
    }
    if ($count -eq 0) {
        $panel.FindName('tbEyeHelp').Text = "The PC cannot adjust $($side.Name). Use the buttons on the monitor until the two screens look the same. Start from these numbers:`n" + ((Get-GtMonitorPlan $main $side | ForEach-Object { "$($_.Setting): $($_.SetTo)" }) -join '   ')
    }

    # sliders move faster than a monitor can take new values, so send only the latest ones
    $script:EyeTimer = New-Object Windows.Threading.DispatcherTimer
    $script:EyeTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:EyeTimer.Add_Tick({
        foreach ($code in @($script:EyePending.Keys)) {
            $value = $script:EyePending[$code]
            $script:EyePending.Remove($code)
            [void][GtDdc]::Write($script:EyeSide.Handle, [byte]$code, $value)
        }
    })
    $script:EyeTimer.Start()

    $script:EyeRevert = $false
    $panel.FindName('btnEyeKeep').Add_Click({ $script:EyePanel.Close() })
    $panel.FindName('btnEyeRevert').Add_Click({ $script:EyeRevert = $true; $script:EyePanel.Close() })
    $panel.Add_ContentRendered({
        $src = [Windows.PresentationSource]::FromVisual($script:EyePanel)
        $scale = $src.CompositionTarget.TransformToDevice.M11
        $m = Get-GtSelectedMain
        $pw = [int]($script:EyePanel.ActualWidth * $scale); $ph = [int]($script:EyePanel.ActualHeight * $scale)
        $h = (New-Object Windows.Interop.WindowInteropHelper($script:EyePanel)).Handle
        [void][GtDdc]::SetWindowPos($h, [IntPtr]::Zero, $m.X + [int](($m.Width - $pw) / 2), $m.Y + $m.Height - $ph - 60, 0, 0, 0x0015)
    })
    try { [void]$panel.ShowDialog() }
    finally {
        $script:EyeTimer.Stop()
        foreach ($w in $script:EyeWins) { $w.Close() }
    }
    [void]$win.Activate()

    if ($side.Values.Count -gt 0) {
        if ($script:EyeRevert) {
            Restore-GtMonitorBackup $side ([pscustomobject]@{ Path = $backup.Path; Data = $backup.Data })
        } else {
            foreach ($code in @($script:EyePending.Keys)) { [void][GtDdc]::Write($side.Handle, [byte]$code, $script:EyePending[$code]) }
            Read-GtMonitorValues $side
        }
    }
    Update-GtMonitorPlan
    if ($script:EyeRevert) { (MUI 'tbMonStatus').Text = "$($side.Label) was put back." }
    elseif ($side.Values.Count -gt 0) { (MUI 'tbMonStatus').Text = "Kept your changes on $($side.Label). The Now column shows its settings." }
}

# wires up the monitor area once, when the app starts. The monitors are not read until it is opened.
function Initialize-GtMonitorPage($page) {
    if (-not ('GtMonRow' -as [type])) {
        Add-Type -TypeDefinition @'
public class GtMonRow {
    public bool Apply { get; set; }
    public string Monitor { get; set; }
    public string Setting { get; set; }
    public string Main { get; set; }
    public string Now { get; set; }
    public string SetTo { get; set; }
    public string Note { get; set; }
    public object Plan { get; set; }
    public object Target { get; set; }
}
'@
    }
    $script:MW = $page
    $script:Monitors = @()
    $script:SideMonitors = @()
    $script:Filling = $false
    (MUI 'cbMain').Add_SelectionChanged({
        if ($script:Filling) { return }
        try {
            $m = Get-GtSelectedMain
            if ($m) { Save-GtMainMonitorKey $m.Key; Update-GtMonitorPlan }
        } catch { (MUI 'tbMonStatus').Text = $_.Exception.Message }
    })
    (MUI 'btnMonScan').Add_Click({ try { Invoke-GtMonitorScan } catch { (MUI 'tbMonStatus').Text = $_.Exception.Message } })
    (MUI 'btnIdentify').Add_Click({ try { Show-GtIdentify } catch { (MUI 'tbMonStatus').Text = $_.Exception.Message } })
    (MUI 'btnMonApply').Add_Click({ try { Invoke-GtMonitorApplyChecked } catch { [void][Windows.MessageBox]::Show($_.Exception.Message, 'SM Tuner') } })
    (MUI 'btnMonUndo').Add_Click({ try { Invoke-GtMonitorUndo } catch { [void][Windows.MessageBox]::Show($_.Exception.Message, 'SM Tuner') } })
    (MUI 'btnEye').Add_Click({ try { Show-GtEyeMatch } catch { [void][Windows.MessageBox]::Show($_.Exception.Message, 'SM Tuner') } })
    (MUI 'btnMonCopy').Add_Click({
        try {
            $m = Get-GtSelectedMain
            if ($m) { [Windows.Clipboard]::SetText((Format-GtMonitorReport $script:Monitors $m)); (MUI 'tbMonStatus').Text = 'Settings list copied.' }
        } catch { (MUI 'tbMonStatus').Text = $_.Exception.Message }
    })
    $script:MonitorsRead = $false
}

# first visit reads the monitors, after the page has had a chance to draw
function Open-GtMonitorPage {
    if ($script:MonitorsRead) { return }
    $script:MonitorsRead = $true
    $script:MW.Dispatcher.BeginInvoke([Action]{ try { Invoke-GtMonitorScan } catch { (MUI 'tbMonStatus').Text = $_.Exception.Message } }, [Windows.Threading.DispatcherPriority]::Background) | Out-Null
}
