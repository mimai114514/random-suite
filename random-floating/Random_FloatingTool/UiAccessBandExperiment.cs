using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Interop;

namespace Random_FloatingTool;

internal static class UiAccessBandExperiment
{
    private const uint ZbidUiAccess = 2;
    private const uint SwpNoSize = 0x0001;
    private const uint SwpNoMove = 0x0002;
    private const uint SwpNoActivate = 0x0010;
    private const uint TokenQuery = 0x0008;
    private const int TokenUiAccess = 26;
    private static readonly IntPtr HwndTopmost = new(-1);
    private static readonly object LogLock = new();

    internal static bool Enabled { get; } = Environment.GetCommandLineArgs()
        .Any(argument => string.Equals(argument, "--uiaccess-band", StringComparison.OrdinalIgnoreCase));

    internal static string InstanceSuffix => Enabled ? "_UiAccessBandExperiment" : string.Empty;

    internal static string LogPath { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "RandomSuite",
        "Diagnostics",
        $"uiaccess-band-{DateTime.Now:yyyyMMdd-HHmmss}.log");

    [UnmanagedFunctionPointer(CallingConvention.Winapi, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private delegate bool SetWindowBandDelegate(IntPtr window, IntPtr insertAfter, uint band);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowBand(IntPtr window, out uint band);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(
        IntPtr window,
        IntPtr insertAfter,
        int x,
        int y,
        int width,
        int height,
        uint flags);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr handle);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool OpenProcessToken(IntPtr process, uint desiredAccess, out IntPtr token);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetTokenInformation(
        IntPtr token,
        int informationClass,
        out int information,
        int informationLength,
        out int returnLength);

    internal static void Attach(Window window)
    {
        if (!Enabled)
        {
            return;
        }

        window.SourceInitialized += (_, _) => TryMoveToUiAccessBand(window);
    }

    internal static void LogStartup()
    {
        if (Enabled)
        {
            WriteLog(
                $"实验模式启动。PID={Environment.ProcessId}，" +
                $"TokenUIAccess={ReadTokenUiAccess()}，命令行={Environment.CommandLine}");
        }
    }

    private static void TryMoveToUiAccessBand(Window window)
    {
        IntPtr handle = new WindowInteropHelper(window).Handle;
        uint beforeBand = ReadBand(handle, out int beforeError);

        IntPtr user32 = NativeLibrary.Load("user32.dll");
        try
        {
            if (!NativeLibrary.TryGetExport(user32, "SetWindowBand", out IntPtr function))
            {
                WriteLog($"{window.GetType().Name}: user32.dll 未导出 SetWindowBand。HWND=0x{handle.ToInt64():X}，调用前 Band={FormatBand(beforeBand, beforeError)}");
                return;
            }

            var setWindowBand = Marshal.GetDelegateForFunctionPointer<SetWindowBandDelegate>(function);
            Marshal.SetLastPInvokeError(0);
            bool bandResult = setWindowBand(handle, IntPtr.Zero, ZbidUiAccess);
            int bandError = Marshal.GetLastPInvokeError();

            Marshal.SetLastPInvokeError(0);
            bool topmostResult = SetWindowPos(
                handle,
                HwndTopmost,
                0,
                0,
                0,
                0,
                SwpNoMove | SwpNoSize | SwpNoActivate);
            int topmostError = Marshal.GetLastPInvokeError();

            uint afterBand = ReadBand(handle, out int afterError);
            WriteLog(
                $"{window.GetType().Name}: HWND=0x{handle.ToInt64():X}，" +
                $"Band={FormatBand(beforeBand, beforeError)} -> {FormatBand(afterBand, afterError)}，" +
                $"SetWindowBand={bandResult} (Error={bandError})，" +
                $"SetWindowPos(HWND_TOPMOST)={topmostResult} (Error={topmostError})");
        }
        catch (Exception exception)
        {
            WriteLog($"{window.GetType().Name}: 设置 UIAccess band 时发生异常：{exception}");
        }
        finally
        {
            NativeLibrary.Free(user32);
        }
    }

    private static uint ReadBand(IntPtr handle, out int error)
    {
        Marshal.SetLastPInvokeError(0);
        bool result = GetWindowBand(handle, out uint band);
        error = result ? 0 : Marshal.GetLastPInvokeError();
        return result ? band : uint.MaxValue;
    }

    private static string FormatBand(uint band, int error)
    {
        return band == uint.MaxValue ? $"Unavailable(Error={error})" : band.ToString();
    }

    private static string ReadTokenUiAccess()
    {
        if (!OpenProcessToken(GetCurrentProcess(), TokenQuery, out IntPtr token))
        {
            return $"Unavailable(OpenProcessTokenError={Marshal.GetLastPInvokeError()})";
        }

        try
        {
            if (!GetTokenInformation(token, TokenUiAccess, out int value, sizeof(int), out _))
            {
                return $"Unavailable(GetTokenInformationError={Marshal.GetLastPInvokeError()})";
            }

            return value.ToString();
        }
        finally
        {
            CloseHandle(token);
        }
    }

    private static void WriteLog(string message)
    {
        try
        {
            lock (LogLock)
            {
                Directory.CreateDirectory(Path.GetDirectoryName(LogPath)!);
                File.AppendAllText(
                    LogPath,
                    $"{DateTime.Now:O}\t{message}{Environment.NewLine}",
                    Encoding.UTF8);
            }
        }
        catch
        {
            // 诊断日志失败不能影响悬浮窗启动。
        }
    }
}
