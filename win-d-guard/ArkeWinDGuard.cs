using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

// Arke Win+D guard.
// Arke 0.12.3's taskbar module panics on the Show-Desktop path
// (crates/app/src/s2c_shell/taskbar.rs:1263 "RefCell already mutably borrowed"),
// which kills the whole shell process. This guard swallows Win+D at the
// low-level keyboard hook stage and performs a safe minimize/restore instead.
static class Guard
{
    const int WH_KEYBOARD_LL = 13;
    const int WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101, WM_SYSKEYDOWN = 0x0104, WM_SYSKEYUP = 0x0105;
    const int VK_LWIN = 0x5B, VK_RWIN = 0x5C, VK_D = 0x44, VK_CONTROL = 0x11;
    const uint LLKHF_INJECTED = 0x10;
    const int GWL_EXSTYLE = -20, WS_EX_TOOLWINDOW = 0x00000080;
    const int SW_MINIMIZE = 6, SW_RESTORE = 9, SW_SHOW = 5;
    const uint GW_OWNER = 4;
    const uint SWP_NOSIZE = 0x0001, SWP_NOMOVE = 0x0002, SWP_NOZORDER = 0x0004,
               SWP_NOACTIVATE = 0x0010, SWP_SHOWWINDOW = 0x0040, SWP_HIDEWINDOW = 0x0080;

    delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    struct KBDLLHOOKSTRUCT { public uint vkCode; public uint scanCode; public uint flags; public uint time; public IntPtr dwExtraInfo; }

    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Auto)] static extern IntPtr GetModuleHandle(string lpModuleName);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);
    [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG lpMsg);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG lpMsg);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentProcessId();
    [DllImport("user32.dll")] static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    static void TapCtrl()
    {
        keybd_event(VK_CONTROL, 0, 0, UIntPtr.Zero);
        keybd_event(VK_CONTROL, 0, 2, UIntPtr.Zero);
    }

    delegate bool EnumProc(IntPtr h, IntPtr l);
    struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

    sealed class Entry { public IntPtr Hwnd; public bool Hidden; }
    static readonly List<Entry> hidden = new List<Entry>();
    static bool winDown = false;
    static bool consumedCombo = false;
    static readonly object sync = new object();
    static string logPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "guard.log");

    static void Log(string msg)
    {
        try { File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + Environment.NewLine); } catch { }
    }

    static IntPtr Hook(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            int msg = wParam.ToInt32();
            KBDLLHOOKSTRUCT k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
            int vk = (int)k.vkCode;


            if (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN)
            {
                if (vk == VK_LWIN || vk == VK_RWIN) { winDown = true; }
                else if (vk == VK_D && winDown)
                {
                    consumedCombo = true;
                    Log("Win+D captured -> safe toggle");
                    ThreadPool.QueueUserWorkItem(delegate { ToggleDesktop(); });
                    return (IntPtr)1; // swallow D
                }
            }
            else if (msg == WM_KEYUP || msg == WM_SYSKEYUP)
            {
                if (vk == VK_LWIN || vk == VK_RWIN)
                {
                    winDown = false;
                    // Never swallow the Win release (v1 bug: the system then believed Win
                    // was still held and every later letter became a Win+<letter> shortcut).
                    // Instead tap Ctrl first, so the shell sees Win+Ctrl (a real combo) and
                    // does not pop the Start menu for a lone Win press.
                    if (consumedCombo)
                    {
                        consumedCombo = false;
                        TapCtrl();
                    }
                }
            }
        }
        return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
    }

    static bool IsShellWindow(string cls)
    {
        return cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" ||
               cls == "Shell_SecondaryTrayWnd" || cls == "TaskListThumbnailWnd" ||
               cls == "Windows.UI.Core.CoreWindow" || cls == "ForegroundStaging";
    }

    static void ToggleDesktop()
    {
        lock (sync)
        {
            try
            {
                if (hidden.Count > 0)
                {
                    foreach (Entry e in hidden)
                    {
                        if (e.Hwnd == IntPtr.Zero) continue;
                        if (e.Hidden) SetWindowPos(e.Hwnd, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
                        else ShowWindow(e.Hwnd, SW_RESTORE);
                    }
                    hidden.Clear();
                    Log("restored windows");
                    return;
                }

                uint self = GetCurrentProcessId();
                var list = new List<IntPtr>();
                EnumWindows(delegate(IntPtr h, IntPtr l)
                {
                    if (!IsWindowVisible(h) || IsIconic(h)) return true;
                    int ex = GetWindowLong(h, GWL_EXSTYLE);
                    if ((ex & WS_EX_TOOLWINDOW) != 0) return true;
                    if (GetWindow(h, GW_OWNER) != IntPtr.Zero) return true;
                    uint pid; GetWindowThreadProcessId(h, out pid);
                    if (pid == self) return true;
                    var sb = new System.Text.StringBuilder(256);
                    GetClassName(h, sb, 256);
                    if (IsShellWindow(sb.ToString())) return true;
                    list.Add(h);
                    return true;
                }, IntPtr.Zero);

                foreach (IntPtr h in list)
                {
                    bool ok = ShowWindow(h, SW_MINIMIZE) && IsIconic(h);
                    if (ok) { Entry e = new Entry(); e.Hwnd = h; e.Hidden = false; hidden.Add(e); }
                    else
                    {
                        // Some gpui/Zed windows refuse minimize: hide them instead.
                        if (SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_HIDEWINDOW))
                        {
                            Entry e = new Entry(); e.Hwnd = h; e.Hidden = true; hidden.Add(e);
                        }
                    }
                }
                Log("minimized " + hidden.Count + " windows");
            }
            catch (Exception e) { Log("toggle error: " + e.Message); }
        }
    }

    static void Main()
    {
        Log("guard start pid=" + GetCurrentProcessId());
        Thread t = new Thread(delegate()
        {
            HookProc proc = Hook; // keep delegate alive
            IntPtr hMod = GetModuleHandle(null);
            IntPtr hook = SetWindowsHookEx(WH_KEYBOARD_LL, proc, hMod, 0);
            if (hook == IntPtr.Zero) { Log("SetWindowsHookEx failed err=" + Marshal.GetLastWin32Error()); return; }
            Log("keyboard hook installed");
            MSG m;
            while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0)
            {
                TranslateMessage(ref m);
                DispatchMessage(ref m);
            }
            UnhookWindowsHookEx(hook);
            GC.KeepAlive(proc);
        });
        t.SetApartmentState(ApartmentState.STA);
        t.IsBackground = false;
        t.Start();
        t.Join();
    }
}
