# Monitor.ps1 - reads and writes monitor picture settings over DDC/CI and works out how to
# copy one monitor's colour onto the others.
# Nothing is written to a monitor unless the user asks, and the old values are saved first.

# settings the app handles, in the order they are written (the colour preset decides whether
# the red / green / blue numbers do anything, so it goes first)
$script:GtVcp = @(
    [pscustomobject]@{ Code = 0x14; Name = 'Color preset' }
    [pscustomobject]@{ Code = 0x10; Name = 'Brightness' }
    [pscustomobject]@{ Code = 0x12; Name = 'Contrast' }
    [pscustomobject]@{ Code = 0x16; Name = 'Red' }
    [pscustomobject]@{ Code = 0x18; Name = 'Green' }
    [pscustomobject]@{ Code = 0x1A; Name = 'Blue' }
    [pscustomobject]@{ Code = 0x6C; Name = 'Red black level' }
    [pscustomobject]@{ Code = 0x6E; Name = 'Green black level' }
    [pscustomobject]@{ Code = 0x70; Name = 'Blue black level' }
    [pscustomobject]@{ Code = 0x8A; Name = 'Saturation' }
    [pscustomobject]@{ Code = 0x90; Name = 'Hue' }
    [pscustomobject]@{ Code = 0x87; Name = 'Sharpness' }
)
$script:GtGainCodes = @(0x16, 0x18, 0x1A, 0x6C, 0x6E, 0x70)
$script:GtUserPresets = @(0x0B, 0x0C, 0x0D)
$script:GtPresetNames = @{
    1 = 'sRGB'; 2 = 'Native'; 3 = '4000K'; 4 = '5000K'; 5 = '6500K'; 6 = '7500K'; 7 = '8200K'
    8 = '9300K'; 9 = '10000K'; 10 = '11500K'; 11 = 'User 1'; 12 = 'User 2'; 13 = 'User 3'
}

function Initialize-GtDdc {
    if ('GtDdc' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public class GtScreen {
    public IntPtr Handle; public string Device; public string DevicePath;
    public bool Primary; public int X; public int Y; public int Width; public int Height;
}
public class GtDdc {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX {
        public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PHYSICAL_MONITOR {
        public IntPtr Handle;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
    }
    delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, ref RECT rect, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string device, uint index, ref DISPLAY_DEVICE dd, uint flags);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("dxva2.dll")] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, out uint count);
    [DllImport("dxva2.dll")] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, uint count, [Out] PHYSICAL_MONITOR[] monitors);
    [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitor(IntPtr handle);
    [DllImport("dxva2.dll")] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr handle, byte code, IntPtr type, out uint current, out uint max);
    [DllImport("dxva2.dll")] static extern bool SetVCPFeature(IntPtr handle, byte code, uint value);
    [DllImport("dxva2.dll")] static extern bool GetCapabilitiesStringLength(IntPtr handle, out uint length);
    [DllImport("dxva2.dll")] static extern bool CapabilitiesRequestAndCapabilitiesReply(IntPtr handle, [Out] byte[] text, uint length);

    public static GtScreen[] List() {
        List<GtScreen> list = new List<GtScreen>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data) {
            MONITORINFOEX mi = new MONITORINFOEX();
            mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
            if (!GetMonitorInfo(hMon, ref mi)) return true;
            DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
            dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            string path = "";
            if (EnumDisplayDevices(mi.szDevice, 0, ref dd, 1)) path = dd.DeviceID;
            uint n;
            if (!GetNumberOfPhysicalMonitorsFromHMONITOR(hMon, out n) || n == 0) return true;
            PHYSICAL_MONITOR[] pm = new PHYSICAL_MONITOR[n];
            if (!GetPhysicalMonitorsFromHMONITOR(hMon, n, pm)) return true;
            for (int i = 0; i < pm.Length; i++) {
                GtScreen s = new GtScreen();
                s.Handle = pm[i].Handle; s.Device = mi.szDevice; s.DevicePath = path;
                s.Primary = (mi.dwFlags & 1) != 0;
                s.X = mi.rcMonitor.Left; s.Y = mi.rcMonitor.Top;
                s.Width = mi.rcMonitor.Right - mi.rcMonitor.Left; s.Height = mi.rcMonitor.Bottom - mi.rcMonitor.Top;
                list.Add(s);
            }
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    public static void Close(IntPtr handle) { DestroyPhysicalMonitor(handle); }
    // DDC/CI is a slow serial link and a single request often fails, so try a few times
    public static int[] Read(IntPtr handle, byte code, int tries) {
        for (int i = 0; i < tries; i++) {
            uint cur, max;
            if (GetVCPFeatureAndVCPFeatureReply(handle, code, IntPtr.Zero, out cur, out max))
                return new int[] { (int)cur, (int)max };
            Thread.Sleep(60);
        }
        return null;
    }
    public static bool Write(IntPtr handle, byte code, int value) {
        for (int i = 0; i < 3; i++) {
            if (SetVCPFeature(handle, code, (uint)value)) { Thread.Sleep(50); return true; }
            Thread.Sleep(80);
        }
        return false;
    }
    public static string Capabilities(IntPtr handle) {
        uint len;
        if (!GetCapabilitiesStringLength(handle, out len) || len == 0) return "";
        byte[] b = new byte[len];
        if (!CapabilitiesRequestAndCapabilitiesReply(handle, b, len)) return "";
        return Encoding.ASCII.GetString(b).TrimEnd('\0');
    }
}
'@
}

# ---------------------------------------------------------------- pure logic (no hardware)

# the colour presets a monitor says it has: the list inside "14( ... )" of its capabilities text
function Get-GtCapPresets([string]$caps) {
    $m = [regex]::Match($caps, '(?i)vcp\s*\(.*?(?<![0-9a-f])14\s*\(([0-9a-f\s]*)\)')
    if (-not $m.Success) { return @() }
    return @($m.Groups[1].Value -split '\s+' | Where-Object { $_ } | ForEach-Object { [Convert]::ToInt32($_, 16) })
}

function Get-GtPresetName([int]$v) {
    if ($script:GtPresetNames.ContainsKey($v)) { return $script:GtPresetNames[$v] }
    return "preset $v"
}

# the preset is reported in the low byte; some monitors put other data in the high byte
function Get-GtPresetValue($m) {
    if (-not $m.Values.ContainsKey(0x14)) { return 0 }
    return ([int]$m.Values[0x14].Cur -band 0xFF)
}

function ConvertTo-GtScaled([int]$cur, [int]$fromMax, [int]$toMax) {
    return [int][math]::Round($cur * $toMax / $fromMax, [MidpointRounding]::AwayFromZero)
}

function Format-GtLevel($v) {
    if ($null -eq $v) { return '--' }
    if ($v.Max -eq 100 -or $v.Max -le 0) { return "$($v.Cur)" }
    return "$($v.Cur) of $($v.Max)"
}

# one row per setting: what the main monitor has and what to set the other monitor to
function Get-GtMonitorPlan($main, $target) {
    $rows = @()
    $mainPreset = Get-GtPresetValue $main
    $mainIsUser = ($mainPreset -eq 0) -or ($script:GtUserPresets -contains $mainPreset)
    foreach ($s in $script:GtVcp) {
        $code = [int]$s.Code
        if (-not $main.Values.ContainsKey($code)) { continue }
        $mv = $main.Values[$code]
        $tv = $null
        if ($target.Values.ContainsKey($code)) { $tv = $target.Values[$code] }
        $row = [pscustomobject]@{ Code = $code; Setting = $s.Name; Main = ''; Now = '--'; SetTo = ''; Value = $null; CanApply = $false; Tick = $true; Note = '' }

        if ($code -eq 0x14) {
            if ($mainPreset -eq 0) { continue }
            $row.Main = Get-GtPresetName $mainPreset
            $want = $mainPreset
            $have = @($target.Presets)
            if ($have.Count -gt 0 -and $have -notcontains $want) {
                $want = $null
                if ($mainIsUser) { $want = @($have | Where-Object { $script:GtUserPresets -contains $_ }) | Select-Object -First 1 }
            }
            if ($tv) { $row.Now = Get-GtPresetName (Get-GtPresetValue $target) }
            if ($null -eq $want) { $row.SetTo = 'no match'; $row.Note = 'This monitor has no such preset. Use Match by eye.' }
            else {
                $row.SetTo = Get-GtPresetName $want
                if ($tv) { $row.Value = [int]$want; $row.CanApply = ((Get-GtPresetValue $target) -ne $want) }
                else { $row.Note = 'Set this in the monitor menu.' }
            }
            $rows += $row
            continue
        }

        if ($mv.Max -le 0) { continue }
        # with a fixed preset (6500K and so on) some monitors use these numbers and some ignore
        # them, so they are listed but left unticked
        $optional = ($script:GtGainCodes -contains $code) -and -not $mainIsUser
        $row.Main = Format-GtLevel $mv
        $max = 100
        if ($tv -and $tv.Max -gt 0) { $max = $tv.Max }
        $new = ConvertTo-GtScaled $mv.Cur $mv.Max $max
        # factor in the two models: rated brightness, and the white each one reports
        if ($code -eq 0x10 -and $main.Spec -and $target.Spec) {
            $new = Get-GtMatchedBrightness $mv.Cur $mv.Max $main.Spec.nits $target.Spec.nits $max
            if ($new -eq $max -and $main.Spec.nits * $mv.Cur / $mv.Max -gt $target.Spec.nits) { $row.Note = 'This monitor cannot get as bright as the main one.' }
        }
        $channel = [array]::IndexOf(@(0x16, 0x18, 0x1A), $code)
        if ($channel -ge 0 -and -not $optional) {
            $factor = @(Get-GtWhiteCorrection $main.Edid $target.Edid)[$channel]
            $new = [int][math]::Round($new * $factor, [MidpointRounding]::AwayFromZero)
        }
        if ($tv -and $tv.Max -gt 0) {
            $row.Now = Format-GtLevel $tv
            $row.Value = $new
            $row.SetTo = Format-GtLevel ([pscustomobject]@{ Cur = $new; Max = $tv.Max })
            $row.CanApply = ($new -ne $tv.Cur)
            if ($optional -and $row.CanApply) { $row.Tick = $false; $row.Note = "Unticked to keep this monitor's own $(Get-GtPresetName $mainPreset) tuning." }
        } else {
            $row.SetTo = "$new%"
            $row.Note = 'The PC cannot set this one. Use the monitor buttons.'
        }
        $rows += $row
    }
    return $rows
}

# ---------------------------------------------------------------- hardware

function Get-GtMonitorIds {
    $map = @{}
    try {
        foreach ($w in (Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID -ErrorAction Stop)) {
            $dec = { param($a) if ($a) { (-join ($a | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ })).Trim() } else { '' } }
            $parts = $w.InstanceName -split '\\'
            if ($parts.Count -lt 3) { continue }
            $key = ($parts[1] + '#' + ($parts[2] -replace '_\d+$', '')).ToUpperInvariant()
            $map[$key] = [pscustomobject]@{ Maker = (& $dec $w.ManufacturerName); Model = (& $dec $w.UserFriendlyName) }
        }
    } catch { }
    return $map
}

# a readable name from the hardware identity, e.g. "AOC 27G2"
function Get-GtMonitorName($id, [string]$fallback) {
    if (-not $id) { return $fallback }
    $makers = @{ AOC = 'AOC'; SPT = 'Sceptre'; SAM = 'Samsung'; GSM = 'LG'; DEL = 'Dell'; ACR = 'Acer'; AUS = 'ASUS'; BNQ = 'BenQ'; MSI = 'MSI'; HPN = 'HP'; VSC = 'ViewSonic'; LEN = 'Lenovo' }
    $maker = $id.Maker
    if ($makers.ContainsKey($maker)) { $maker = $makers[$maker] }
    $model = $id.Model
    if (-not $model) { $model = $fallback }
    if ($model -like "$maker*") { return $model }
    return "$maker $model".Trim()
}

# finds the monitors and reads their settings. Call Close-GtMonitors when finished with them.
function Get-GtMonitors {
    Initialize-GtDdc
    $ids = Get-GtMonitorIds
    $out = @()
    $n = 0
    foreach ($s in ([GtDdc]::List() | Sort-Object X, Y)) {
        $n++
        $key = ''
        $p = $s.DevicePath -split '#'
        if ($p.Count -ge 3) { $key = ($p[1] + '#' + $p[2]).ToUpperInvariant() }
        $name = Get-GtMonitorName $ids[$key] 'monitor'
        $label = "$($n): $name"
        if ($s.Primary) { $label += ' (Windows main display)' }
        $m = [pscustomobject]@{
            Number = $n; Name = $name; Label = $label; Key = "$($s.DevicePath)"; Primary = $s.Primary; Handle = $s.Handle
            X = $s.X; Y = $s.Y; Width = $s.Width; Height = $s.Height; Values = @{}; Presets = @()
            Spec = $null; Edid = (Get-GtEdid $s.DevicePath)
        }
        if ($p.Count -ge 2) { $m.Spec = Get-GtModelSpec $p[1] }
        if (-not $m.Key) { $m.Key = $s.Device }
        Read-GtMonitorValues $m
        if ($m.Values.Count -gt 0) { $m.Presets = @(Get-GtCapPresets ([GtDdc]::Capabilities($s.Handle))) }
        $out += $m
    }
    return $out
}

function Read-GtMonitorValues($m) {
    $vals = @{}
    # if brightness, contrast and preset all fail, the monitor is not answering: stop asking
    $alive = $false
    foreach ($code in 0x10, 0x12, 0x14) {
        $r = [GtDdc]::Read($m.Handle, [byte]$code, 4)
        if ($r) { $vals[$code] = [pscustomobject]@{ Cur = $r[0]; Max = $r[1] }; $alive = $true }
    }
    if ($alive) {
        foreach ($s in $script:GtVcp) {
            $code = [int]$s.Code
            if ($code -in 0x10, 0x12, 0x14) { continue }
            $r = [GtDdc]::Read($m.Handle, [byte]$code, 2)
            if ($r -and $r[1] -gt 0) { $vals[$code] = [pscustomobject]@{ Cur = $r[0]; Max = $r[1] } }
        }
    }
    $m.Values = $vals
}

function Close-GtMonitors($monitors) {
    foreach ($m in @($monitors)) { if ($m -and $m.Handle) { [GtDdc]::Close($m.Handle) } }
}

# ---------------------------------------------------------------- backup, apply, undo

function Get-GtMonitorBackupDir {
    $d = Join-Path (Get-GtDataDir) 'monitor-backups'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

function ConvertTo-GtValueList($values) {
    return @($values.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Code = [int]$_; Value = [int]$values[$_].Cur } })
}

function Save-GtMonitorBackup($m) {
    $b = [pscustomobject]@{
        Key = $m.Key; Name = $m.Name; Created = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Values = @(ConvertTo-GtValueList $m.Values); SwitchedTo = 0; SwitchedValues = @()
    }
    $path = Join-Path (Get-GtMonitorBackupDir) ('{0}-{1}.json' -f (Get-Date).ToString('yyyyMMdd-HHmmss-fff'), $m.Number)
    $b | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $path -Encoding UTF8
    return [pscustomobject]@{ Path = $path; Data = $b }
}

# changes the colour preset. The red / green / blue numbers stored under the new preset are
# noted in the backup before anything writes over them, so undo can put those back too.
function Set-GtMonitorPreset($m, [int]$preset, $backup) {
    if (-not [GtDdc]::Write($m.Handle, [byte]0x14, $preset)) { return $false }
    Start-Sleep -Milliseconds 600
    Read-GtMonitorValues $m
    $gains = @{}
    foreach ($c in $script:GtGainCodes) { if ($m.Values.ContainsKey($c)) { $gains[$c] = $m.Values[$c] } }
    $backup.Data.SwitchedTo = $preset
    $backup.Data.SwitchedValues = @(ConvertTo-GtValueList $gains)
    $backup.Data | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $backup.Path -Encoding UTF8
    return $true
}

# writes the chosen plan rows to one monitor; returns the names of any that did not take
function Invoke-GtMonitorApply($m, $rows) {
    $backup = Save-GtMonitorBackup $m
    $failed = @()
    $preset = @($rows | Where-Object { $_.Code -eq 0x14 }) | Select-Object -First 1
    if ($preset) {
        if (-not (Set-GtMonitorPreset $m $preset.Value $backup)) { $failed += $preset.Setting }
    }
    foreach ($r in @($rows | Where-Object { $_.Code -ne 0x14 })) {
        if (-not [GtDdc]::Write($m.Handle, [byte]$r.Code, [int]$r.Value)) { $failed += $r.Setting }
    }
    Start-Sleep -Milliseconds 300
    Read-GtMonitorValues $m
    foreach ($r in @($rows)) {
        if ($failed -contains $r.Setting) { continue }
        if (-not $m.Values.ContainsKey([int]$r.Code)) { continue }
        $now = [int]$m.Values[[int]$r.Code].Cur
        if ($r.Code -eq 0x14) { $now = $now -band 0xFF }
        if ($now -ne [int]$r.Value) { $failed += $r.Setting }
    }
    return $failed
}

function Get-GtMonitorBackups($m) {
    return @(Get-ChildItem -LiteralPath (Get-GtMonitorBackupDir) -Filter '*.json' | Sort-Object Name -Descending | ForEach-Object {
        try {
            $j = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.Key -eq $m.Key) { [pscustomobject]@{ Path = $_.FullName; Data = $j } }
        } catch { }
    })
}

function Restore-GtMonitorBackup($m, $backup) {
    $b = $backup.Data
    if ($b.SwitchedTo -gt 0) {
        [void][GtDdc]::Write($m.Handle, [byte]0x14, [int]$b.SwitchedTo)
        Start-Sleep -Milliseconds 600
        foreach ($v in @($b.SwitchedValues)) { [void][GtDdc]::Write($m.Handle, [byte]$v.Code, [int]$v.Value) }
    }
    $old = @($b.Values)
    $p = $old | Where-Object { $_.Code -eq 0x14 } | Select-Object -First 1
    if ($p) { [void][GtDdc]::Write($m.Handle, [byte]0x14, ([int]$p.Value -band 0xFF)); Start-Sleep -Milliseconds 600 }
    # Numbers taken under a fixed preset go back only if the preset was never switched (the
    # switch leaves them untouched). Only values that differ are written.
    $userBefore = (-not $p) -or ($script:GtUserPresets -contains ([int]$p.Value -band 0xFF))
    Read-GtMonitorValues $m
    foreach ($v in $old) {
        $code = [int]$v.Code
        if ($code -eq 0x14) { continue }
        if (($script:GtGainCodes -contains $code) -and -not $userBefore -and $b.SwitchedTo -gt 0) { continue }
        if ($m.Values.ContainsKey($code) -and [int]$m.Values[$code].Cur -eq [int]$v.Value) { continue }
        [void][GtDdc]::Write($m.Handle, [byte]$code, [int]$v.Value)
    }
    Remove-Item -LiteralPath $backup.Path -Force
    Read-GtMonitorValues $m
}

function Get-GtMainMonitorKey {
    $p = Join-Path (Get-GtDataDir) 'monitor.json'
    if (Test-Path -LiteralPath $p) {
        try { return "$((Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).Main)" } catch { }
    }
    return ''
}

function Save-GtMainMonitorKey([string]$key) {
    [pscustomobject]@{ Main = $key } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path (Get-GtDataDir) 'monitor.json') -Encoding UTF8
}

# plain text of everything found, for the command line and the Copy button
function Format-GtMonitorReport($monitors, $main) {
    $lines = @("Main monitor to copy: $($main.Label)")
    if ($main.Values.Count -eq 0) {
        $lines += 'It does not answer the PC. Turn on DDC/CI in its on-screen menu and scan again.'
        return ($lines -join "`r`n")
    }
    foreach ($s in $script:GtVcp) {
        $c = [int]$s.Code
        if (-not $main.Values.ContainsKey($c)) { continue }
        $v = Format-GtLevel $main.Values[$c]
        if ($c -eq 0x14) { $v = Get-GtPresetName (Get-GtPresetValue $main) }
        $lines += "  $($s.Name): $v"
    }
    $factors = Get-GtMatchFactors $monitors $main
    if ($factors) { $lines += ''; $lines += $factors }
    foreach ($t in @($monitors | Where-Object { $_.Number -ne $main.Number })) {
        $lines += ''
        $lines += "Set $($t.Label) to:"
        if ($t.Values.Count -eq 0) { $lines += '  (does not answer the PC: enter these with the monitor buttons)' }
        foreach ($r in (Get-GtMonitorPlan $main $t)) { $lines += "  $($r.Setting): $($r.SetTo)  (now $($r.Now))" }
    }
    return ($lines -join "`r`n")
}
