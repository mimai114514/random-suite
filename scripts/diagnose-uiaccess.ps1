param(
    [ValidateRange(1, 3600)]
    [int]$DurationSeconds = 60,

    [ValidateRange(100, 10000)]
    [int]$IntervalMilliseconds = 500,

    [ValidateRange(1, 500)]
    [int]$TopWindowCount = 50,

    [string]$CandidatePattern = 'Random_FloatingTool|Seewo|Easi|WhiteBoard|希沃',

    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

if (-not $OutputPath) {
    $diagnosticsDirectory = Join-Path $env:LOCALAPPDATA 'RandomSuite\Diagnostics'
    $OutputPath = Join-Path $diagnosticsDirectory ("uiaccess-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}

$outputDirectory = Split-Path -Parent $OutputPath
if ($outputDirectory) {
    New-Item -ItemType Directory -Path $outputDirectory -Force | Out-Null
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)

# 示例：.\scripts\diagnose-uiaccess.ps1 -DurationSeconds 120
# 使用 Win32 接口读取实际的窗口层级和进程令牌，避免只根据 manifest 推断 UIAccess 状态。
if (-not ('UiAccessNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public sealed class UiAccessWindowRecord
{
    public int ZIndex;
    public long Handle;
    public uint ProcessId;
    public string ProcessName;
    public string Title;
    public string ClassName;
    public uint Band;
    public bool BandAvailable;
    public long ExtendedStyle;
    public bool Topmost;
    public bool Layered;
    public bool Transparent;
    public bool Foreground;
    public bool Cloaked;
    public long OwnerHandle;
    public int Left;
    public int Top;
    public int Right;
    public int Bottom;
}

public static class UiAccessNative
{
    private const uint ProcessQueryLimitedInformation = 0x1000;
    private const uint TokenQuery = 0x0008;
    private const int TokenUiAccess = 26;
    private const int GwlExStyle = -20;
    private const long WsExTopmost = 0x00000008L;
    private const long WsExTransparent = 0x00000020L;
    private const long WsExLayered = 0x00080000L;
    private const uint GwOwner = 4;
    private const int DwmwaCloaked = 14;

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    private delegate bool EnumWindowsProc(IntPtr window, IntPtr parameter);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr parameter);

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr window);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern IntPtr GetWindow(IntPtr window, uint command);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr window, out Rect rectangle);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr window, StringBuilder text, int maxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr window, StringBuilder className, int maxCount);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern IntPtr GetWindowLongPtr64(IntPtr window, int index);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern IntPtr GetWindowLongPtr32(IntPtr window, int index);

    // GetWindowBand 未公开在 Windows SDK 中，但可用于只读诊断当前窗口所属 band。
    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool GetWindowBand(IntPtr window, out uint band);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr window, int attribute, out int value, int valueSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint desiredAccess, bool inheritHandle, uint processId);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint desiredAccess, out IntPtr token);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(
        IntPtr token,
        int informationClass,
        out int information,
        int informationLength,
        out int returnLength);

    private static IntPtr GetExtendedStyle(IntPtr window)
    {
        return IntPtr.Size == 8
            ? GetWindowLongPtr64(window, GwlExStyle)
            : GetWindowLongPtr32(window, GwlExStyle);
    }

    private static string ReadProcessName(uint processId)
    {
        try
        {
            return Process.GetProcessById((int)processId).ProcessName;
        }
        catch
        {
            return "<unavailable>";
        }
    }

    public static UiAccessWindowRecord[] CaptureWindows()
    {
        List<UiAccessWindowRecord> records = new List<UiAccessWindowRecord>();
        IntPtr foregroundWindow = GetForegroundWindow();
        int zIndex = 0;

        EnumWindows(delegate(IntPtr window, IntPtr parameter)
        {
            if (!IsWindowVisible(window))
            {
                return true;
            }

            uint processId;
            GetWindowThreadProcessId(window, out processId);

            StringBuilder title = new StringBuilder(1024);
            StringBuilder className = new StringBuilder(256);
            GetWindowText(window, title, title.Capacity);
            GetClassName(window, className, className.Capacity);

            uint band = UInt32.MaxValue;
            bool bandAvailable = false;
            try
            {
                bandAvailable = GetWindowBand(window, out band);
            }
            catch (EntryPointNotFoundException)
            {
                band = UInt32.MaxValue;
            }

            long extendedStyle = GetExtendedStyle(window).ToInt64();
            Rect rectangle;
            GetWindowRect(window, out rectangle);

            int cloaked = 0;
            bool isCloaked = DwmGetWindowAttribute(window, DwmwaCloaked, out cloaked, sizeof(int)) == 0 && cloaked != 0;

            records.Add(new UiAccessWindowRecord
            {
                ZIndex = zIndex++,
                Handle = window.ToInt64(),
                ProcessId = processId,
                ProcessName = ReadProcessName(processId),
                Title = title.ToString(),
                ClassName = className.ToString(),
                Band = band,
                BandAvailable = bandAvailable,
                ExtendedStyle = extendedStyle,
                Topmost = (extendedStyle & WsExTopmost) != 0,
                Layered = (extendedStyle & WsExLayered) != 0,
                Transparent = (extendedStyle & WsExTransparent) != 0,
                Foreground = window == foregroundWindow,
                Cloaked = isCloaked,
                OwnerHandle = GetWindow(window, GwOwner).ToInt64(),
                Left = rectangle.Left,
                Top = rectangle.Top,
                Right = rectangle.Right,
                Bottom = rectangle.Bottom
            });

            return true;
        }, IntPtr.Zero);

        return records.ToArray();
    }

    public static string ReadTokenUiAccess(uint processId)
    {
        IntPtr process = OpenProcess(ProcessQueryLimitedInformation, false, processId);
        if (process == IntPtr.Zero)
        {
            return "OpenProcessError:" + Marshal.GetLastWin32Error();
        }

        try
        {
            IntPtr token;
            if (!OpenProcessToken(process, TokenQuery, out token))
            {
                return "OpenProcessTokenError:" + Marshal.GetLastWin32Error();
            }

            try
            {
                int value;
                int returnLength;
                if (!GetTokenInformation(token, TokenUiAccess, out value, sizeof(int), out returnLength))
                {
                    return "GetTokenInformationError:" + Marshal.GetLastWin32Error();
                }

                return value.ToString();
            }
            finally
            {
                CloseHandle(token);
            }
        }
        finally
        {
            CloseHandle(process);
        }
    }
}
'@
}

function ConvertTo-SafeField {
    param([AllowNull()][object]$Value)

    if ($null -eq $Value) {
        return ''
    }

    return ([string]$Value).Replace("`t", ' ').Replace("`r", ' ').Replace("`n", ' ')
}

function Get-BandName {
    param([uint32]$Band, [bool]$Available)

    if (-not $Available) {
        return 'Unavailable'
    }

    $names = @{
        0 = 'Default'
        1 = 'Desktop'
        2 = 'UIAccess'
        3 = 'ImmersiveIhm'
        4 = 'ImmersiveNotification'
        5 = 'ImmersiveAppChrome'
        6 = 'ImmersiveMogo'
        7 = 'ImmersiveEdgy'
        12 = 'ImmersiveBackground'
        13 = 'ImmersiveSearch'
        14 = 'GenuineWindows'
        16 = 'SystemTools'
        17 = 'Lock'
        18 = 'AboveLockUx'
    }

    if ($names.ContainsKey([int]$Band)) {
        return $names[[int]$Band]
    }

    return "Unknown($Band)"
}

function Add-LogLine {
    param([string]$Line)
    [System.IO.File]::AppendAllText($OutputPath, $Line + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
}

function Write-Snapshot {
<#
.SYNOPSIS
持续记录 UIAccess 令牌、窗口 band 和桌面 Z-order。

.DESCRIPTION
在希沃白板进入书写状态前启动本脚本。脚本只在窗口顺序或关键属性发生变化时写入快照，
用于判断遮挡来自窗口 band、Topmost 状态还是应用反复抢占 Z-order。

.EXAMPLE
.\scripts\diagnose-uiaccess.ps1 -DurationSeconds 120

.EXAMPLE
.\scripts\diagnose-uiaccess.ps1 -DurationSeconds 30 -OutputPath .\uiaccess.log
#>
param(
        [object[]]$Records,
        [string]$Reason
    )

    Add-LogLine ("SNAPSHOT`t{0:O}`tReason={1}`tCapturedWindows={2}" -f (Get-Date), $Reason, $Records.Count)
    Add-LogLine "Z`tForeground`tHWND`tPID`tProcess`tTokenUIAccess`tBand`tTopmost`tLayered`tTransparent`tCloaked`tOwner`tRect`tEXSTYLE`tClass`tTitle"

    $tokenValues = @{}
    foreach ($record in $Records) {
        $pidKey = [uint32]$record.ProcessId
        if (-not $tokenValues.ContainsKey($pidKey)) {
            $tokenValues[$pidKey] = [UiAccessNative]::ReadTokenUiAccess($pidKey)
        }

        $fields = @(
            $record.ZIndex,
            $record.Foreground,
            ('0x{0:X}' -f $record.Handle),
            $record.ProcessId,
            $record.ProcessName,
            $tokenValues[$pidKey],
            (Get-BandName -Band $record.Band -Available $record.BandAvailable),
            $record.Topmost,
            $record.Layered,
            $record.Transparent,
            $record.Cloaked,
            ('0x{0:X}' -f $record.OwnerHandle),
            ("{0},{1},{2},{3}" -f $record.Left, $record.Top, $record.Right, $record.Bottom),
            ('0x{0:X}' -f $record.ExtendedStyle),
            $record.ClassName,
            $record.Title
        ) | ForEach-Object { ConvertTo-SafeField $_ }

        Add-LogLine ($fields -join "`t")
    }

    Add-LogLine ''
}

Add-LogLine ("UIAccess window diagnostics started at {0:O}" -f (Get-Date))
Add-LogLine ("Machine={0}`tUser={1}\{2}`tPowerShell={3}`tElevated={4}" -f `
        $env:COMPUTERNAME,
        $env:USERDOMAIN,
        $env:USERNAME,
        $PSVersionTable.PSVersion,
        ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
Add-LogLine ("DurationSeconds={0}`tIntervalMilliseconds={1}`tTopWindowCount={2}`tCandidatePattern={3}" -f `
        $DurationSeconds, $IntervalMilliseconds, $TopWindowCount, $CandidatePattern)
Add-LogLine ''

Write-Host "UIAccess 诊断已启动，日志路径：$OutputPath"
Write-Host "请在 $DurationSeconds 秒内进入希沃白板书写状态并复现遮挡。按 Ctrl+C 可提前结束。"

$deadline = [DateTime]::UtcNow.AddSeconds($DurationSeconds)
$lastSignature = $null
$lastSnapshotAt = [DateTime]::MinValue

try {
    while ([DateTime]::UtcNow -lt $deadline) {
        $allRecords = [UiAccessNative]::CaptureWindows()
        $records = @($allRecords | Where-Object {
                $_.ZIndex -lt $TopWindowCount -or
                $_.ProcessName -match $CandidatePattern -or
                $_.Title -match $CandidatePattern
            })

        $signature = ($records | ForEach-Object {
                '{0}:{1}:{2}:{3}:{4}:{5}' -f $_.ZIndex, $_.Handle, $_.Band, $_.ExtendedStyle, $_.Cloaked, $_.Foreground
            }) -join '|'

        $heartbeatDue = ([DateTime]::UtcNow - $lastSnapshotAt).TotalSeconds -ge 10
        if ($signature -ne $lastSignature -or $heartbeatDue) {
            $reason = if ($null -eq $lastSignature) { 'Initial' } elseif ($heartbeatDue) { 'Heartbeat' } else { 'ZOrderChanged' }
            Write-Snapshot -Records $records -Reason $reason
            $lastSignature = $signature
            $lastSnapshotAt = [DateTime]::UtcNow
        }

        Start-Sleep -Milliseconds $IntervalMilliseconds
    }
}
finally {
    Add-LogLine ("UIAccess window diagnostics finished at {0:O}" -f (Get-Date))
    Write-Host "诊断结束，日志路径：$OutputPath"
}
