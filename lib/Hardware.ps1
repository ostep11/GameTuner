# Hardware.ps1 - detects this PC and rates it (GPU / CPU score, VRAM, display)
# Scores are relative: 100 = GeForce RTX 3060 Ti (GPU) / Ryzen 5 5600 (CPU).

function Initialize-GtNative {
    if ('GtDisplay' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class GtDisplay {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput;
        public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency;
        public int dmICMMethod; public int dmICMIntent; public int dmMediaType; public int dmDitherType;
        public int dmReserved1; public int dmReserved2; public int dmPanningWidth; public int dmPanningHeight;
    }
    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
    static DEVMODE NewMode() { DEVMODE dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); return dm; }
    public static int[] Current() {
        DEVMODE dm = NewMode();
        if (!EnumDisplaySettings(null, -1, ref dm)) return new int[] { 0, 0, 0 };
        return new int[] { dm.dmPelsWidth, dm.dmPelsHeight, dm.dmDisplayFrequency };
    }
    public static int MaxRefresh(int w, int h) {
        DEVMODE dm = NewMode(); int max = 0; int i = 0;
        while (EnumDisplaySettings(null, i, ref dm)) {
            if (dm.dmPelsWidth == w && dm.dmPelsHeight == h && dm.dmDisplayFrequency > max) max = dm.dmDisplayFrequency;
            i++;
        }
        return max;
    }
}
'@
}

function Get-GtGpuTable {
    # pattern | relative score | VRAM GB   (first match wins - keep specific names above general ones)
    $raw = @'
RTX\s*5090|380|32
RTX\s*5080|250|16
RTX\s*5070\s*Ti|215|16
RTX\s*5070|165|12
RTX\s*5060\s*Ti|135|8
RTX\s*5060|115|8
RTX\s*4090|290|24
RTX\s*4080\s*SUPER|235|16
RTX\s*4080|230|16
RTX\s*4070\s*Ti\s*SUPER|200|16
RTX\s*4070\s*Ti|185|12
RTX\s*4070\s*SUPER|170|12
RTX\s*4070|150|12
RTX\s*4060\s*Ti|125|8
RTX\s*4060|105|8
RTX\s*3090\s*Ti|200|24
RTX\s*3090|175|24
RTX\s*3080\s*Ti|165|12
RTX\s*3080|150|10
RTX\s*3070\s*Ti|112|8
RTX\s*3070|105|8
RTX\s*3060\s*Ti|100|8
RTX\s*3060|75|12
RTX\s*3050|52|8
RTX\s*2080\s*Ti|108|11
RTX\s*2080\s*SUPER|96|8
RTX\s*2080|92|8
RTX\s*2070\s*SUPER|86|8
RTX\s*2070|76|8
RTX\s*2060\s*SUPER|72|8
RTX\s*2060|64|6
GTX\s*1660\s*Ti|56|6
GTX\s*1660\s*SUPER|56|6
GTX\s*1660|50|6
GTX\s*1650\s*SUPER|42|4
GTX\s*1650|35|4
GTX\s*1080\s*Ti|88|11
GTX\s*1080|72|8
GTX\s*1070\s*Ti|66|8
GTX\s*1070|58|8
GTX\s*1060|42|6
GTX\s*1050|28|4
RX\s*9070\s*XT|220|16
RX\s*9070|195|16
RX\s*7900\s*XTX|235|24
RX\s*7900\s*XT|205|20
RX\s*7900\s*GRE|175|16
RX\s*7800\s*XT|160|16
RX\s*7700\s*XT|135|12
RX\s*7600\s*XT|105|16
RX\s*7600|92|8
RX\s*6950\s*XT|172|16
RX\s*6900\s*XT|162|16
RX\s*6800\s*XT|152|16
RX\s*6800|137|16
RX\s*6750\s*XT|118|12
RX\s*6700\s*XT|112|12
RX\s*6700|95|10
RX\s*6650\s*XT|88|8
RX\s*6600\s*XT|82|8
RX\s*6600|72|8
RX\s*5700\s*XT|80|8
RX\s*5700|72|8
RX\s*5600\s*XT|65|6
RX\s*580|36|8
Arc.*B580|100|12
Arc.*A770|96|16
Arc.*A750|86|8
Arc.*A580|75|8
'@
    foreach ($line in ($raw -split "`r?`n")) {
        if ($line.Trim()) {
            $p = $line.Split('|')
            [pscustomobject]@{ Rx = $p[0]; Score = [double]$p[1]; Vram = [double]$p[2] }
        }
    }
}

function Get-GtGpuRating([string]$name) {
    $res = [pscustomobject]@{ Score = 0; Vram = 0; Matched = $false; Integrated = $false }
    foreach ($row in @(Get-GtGpuTable)) {
        if ($name -match $row.Rx) {
            $res.Score = $row.Score; $res.Vram = $row.Vram; $res.Matched = $true
            if ($name -match 'Laptop|Mobile|Max-Q') { $res.Score = [math]::Round($row.Score * 0.75) }
            return $res
        }
    }
    if ($name -match 'Radeon\(TM\)\s*Graphics|Radeon\s+Graphics|Vega|UHD|Iris|Intel\(R\)\s*Graphics') {
        $res.Score = 8; $res.Integrated = $true; $res.Matched = $true
    } else { $res.Score = 60 }   # unknown card: assume mid-range, user can edit
    return $res
}

function Get-GtCpuScore([string]$name) {
    if ($name -match 'Ryzen') {
        if ($name -match '(7|9)\d{3}X3D') { return 200 }
        if ($name -match '\b9\d{3}')      { return 170 }
        if ($name -match '\b7\d{3}')      { return 160 }
        if ($name -match '\b8\d{3}')      { return 140 }
        if ($name -match '5800X3D')       { return 150 }
        if ($name -match '\b5\d{3}')      { return 115 }
        if ($name -match '\b3\d{3}')      { return 85 }
        if ($name -match '\b2\d{3}')      { return 68 }
        return 55
    }
    if ($name -match 'Core\(TM\)\s*Ultra') { return 155 }
    if ($name -match 'i([3579])-(\d{4,5})') {
        $tier = [int]$matches[1]; $num = $matches[2]
        if ($num.Length -eq 5) { $gen = [int]$num.Substring(0, 2) } else { $gen = [int]$num.Substring(0, 1) }
        $hi = ($tier -ge 7)
        if ($gen -ge 14) { if ($hi) { return 170 } else { return 150 } }
        if ($gen -eq 13) { if ($hi) { return 165 } else { return 142 } }
        if ($gen -eq 12) { if ($hi) { return 150 } else { return 130 } }
        if ($gen -eq 11) { return 112 }
        if ($gen -eq 10) { return 100 }
        if ($gen -eq 9)  { return 88 }
        if ($gen -eq 8)  { return 80 }
        return 60
    }
    return 100
}

function Get-GtNvidiaVram([string]$gpuName) {
    $cmd = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    $path = $null
    if ($cmd) { $path = $cmd.Source }
    elseif (Test-Path "$env:SystemRoot\System32\nvidia-smi.exe") { $path = "$env:SystemRoot\System32\nvidia-smi.exe" }
    elseif (Test-Path "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe") { $path = "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe" }
    if (-not $path) { return 0 }
    try {
        $out = & $path --query-gpu=name,memory.total --format=csv,noheader,nounits 2>$null
        foreach ($l in @($out)) {
            $p = "$l".Split(',')
            if ($p.Count -ge 2) { return [math]::Round(([double]$p[1].Trim()) / 1024, 1) }
        }
    } catch { }
    return 0
}

function Get-GtHardware {
    Initialize-GtNative
    $vc = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -and $_.Name -notmatch 'Basic|Virtual|Remote|Parsec|Meta|Mirage' })
    $rated = @()
    foreach ($g in $vc) {
        $r = Get-GtGpuRating $g.Name
        $rated += [pscustomobject]@{ Name = $g.Name; Score = $r.Score; Vram = $r.Vram; Matched = $r.Matched; Integrated = $r.Integrated }
    }
    $best = $rated | Sort-Object Score -Descending | Select-Object -First 1
    $hasIgpu = (@($rated | Where-Object { $_.Integrated }).Count -gt 0) -and ($best -and -not $best.Integrated)

    $vram = 0
    if ($best) {
        if ($best.Name -match 'NVIDIA') { $vram = Get-GtNvidiaVram $best.Name }
        if ($vram -le 0) { $vram = $best.Vram }
    }

    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $cpuName = ($cpu.Name -replace '\s+', ' ').Trim()
    $ramGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)

    $cur = [GtDisplay]::Current()
    $maxHz = 0
    if ($cur[0] -gt 0) { $maxHz = [GtDisplay]::MaxRefresh($cur[0], $cur[1]) }

    [pscustomobject]@{
        GpuName = $(if ($best) { $best.Name } else { 'Unknown GPU' })
        GpuScore = $(if ($best) { $best.Score } else { 60 })
        GpuMatched = $(if ($best) { $best.Matched } else { $false })
        VramGB = $vram
        HasIntegratedGpu = $hasIgpu
        CpuName = $cpuName
        CpuScore = (Get-GtCpuScore $cpuName)
        Cores = $cpu.NumberOfCores
        Threads = $cpu.NumberOfLogicalProcessors
        RamGB = $ramGb
        ResX = $cur[0]
        ResY = $cur[1]
        RefreshHz = $cur[2]
        MaxRefreshHz = $maxHz
        TargetFps = 144
        Mode = 'Balanced'
        DetectedOn = (Get-Date).ToString('s')
    }
}
