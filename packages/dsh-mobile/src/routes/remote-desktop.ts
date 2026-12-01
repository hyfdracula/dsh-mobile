/**
 * 远程桌面控制路由（Stage 1 零依赖 E2EE 增强版）：
 * - 默认严格关闭（`allowRemoteDesktop() === true` 时才放行），不暴露重启电脑或强杀进程等高危系统命令；
 * - 首次启动按源码哈希将轻量化 C# .NET 4.x 助手编译缓存至 `~/.dsh/cache/rd-helper-<hash>.exe`（<1s，一次编译永久秒启），
 *   彻底规避 PowerShell `-EncodedCommand` 现场编译冷启慢与杀软误报问题；
 * - 助手内部采用双线程解耦（独立抓帧线程 + 独立 STA 键鼠/剪贴板/窗口控制线程）配合请求 `id` 并发复用，
 *   鼠标点击、滚轮与快捷键零阻塞插队，不再被截屏编码卡住；
 * - 支持 Per-Monitor DPI v2 多显示器枚举切换、64 位像素采样哈希静帧跳过（`unchanged: true` 零编解码零流量）、
 *   锁屏/UAC 安全桌面精准检测、双向剪贴板同步与顶层可见窗口快速切换前台。
 *
 * 路由清单（全部原生兼容 LAN 直连与 Noise_IK 端到端加密 RPC）：
 * - GET  /api/rd/info            屏幕与多显示器信息
 * - GET  /api/rd/frame           自适应 JPEG 帧（支持 display/scale/q/hash）
 * - POST /api/rd/input           鼠标 / 组合键 / 文本输入注入
 * - GET  /api/rd/clipboard       读取电脑剪贴板文本
 * - POST /api/rd/clipboard       写入电脑剪贴板文本（可选立即 Ctrl+V 粘贴）
 * - GET  /api/rd/windows         枚举顶层可见应用窗口
 * - POST /api/rd/windows/focus   将目标窗口恢复并置顶到前台
 * - POST /api/rd/stop            主动回收远控采集助手进程
 */
import { createHash } from 'node:crypto'
import { execFile, spawn, type ChildProcessWithoutNullStreams } from 'node:child_process'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import { readJson, send } from '../http-util.ts'
import { allowRemoteDesktop, dshHome, record } from '../state.ts'

const IDLE_TTL_MS = 2 * 60 * 1000
const STARTUP_TIMEOUT_MS = 18_000
const OP_TIMEOUT_MS = 10_000
const COMPILE_TIMEOUT_MS = 20_000

interface RdResp {
  id?: number
  ok?: boolean
  code?: string
  err?: string
  [key: string]: unknown
}

/**
 * 原生 Windows .NET 4.x 远控助手源码（零第三方依赖，Apache-2.0 原创）：
 * - Per-Monitor DPI v2；
 * - 双工作队列：抓帧队列（GDI BitBlt + 采样哈希 + 双线性缩放 + JPEG 编码）与
 *   控制队列（STA 线程处理 SendInput / 剪贴板 / 窗口切换 / 显示器枚举），互不阻塞；
 * - stdin/stdout UTF-8 行协议，响应行统一以 `#RD#` 开头并携带请求 `id`。
 */
const HELPER_CS_SOURCE = String.raw`
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;

namespace AgentMobileRd {
  internal static class Native {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll", SetLastError = true)] public static extern uint SendInput(uint n, INPUT[] inputs, int cbSize);
    [DllImport("user32.dll")] public static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr hDesktop);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int DWMWA_CLOAKED = 14;
    public const int SW_RESTORE = 9;
    public const int SW_SHOW = 5;
    public const uint DESKTOP_READOBJECTS = 0x0001;

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT {
      public int dx;
      public int dy;
      public uint mouseData;
      public uint dwFlags;
      public uint time;
      public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT {
      public ushort wVk;
      public ushort wScan;
      public uint dwFlags;
      public uint time;
      public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION {
      [FieldOffset(0)] public MOUSEINPUT mi;
      [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT {
      public uint type;
      public INPUTUNION u;
    }

    public static void EnableDpiAwareness() {
      try {
        // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (HANDLE)-4
        if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return;
      } catch {}
      try { SetProcessDPIAware(); } catch {}
    }

    public static bool IsSecureDesktop() {
      IntPtr desk = IntPtr.Zero;
      try {
        desk = OpenInputDesktop(0, false, DESKTOP_READOBJECTS);
        if (desk == IntPtr.Zero) return true;
        return false;
      } catch {
        return false;
      } finally {
        if (desk != IntPtr.Zero) CloseDesktop(desk);
      }
    }

    public static void SendMouse(uint flags, int dx, int dy, uint data) {
      INPUT[] arr = new INPUT[1];
      arr[0].type = 0;
      arr[0].u.mi.dwFlags = flags;
      arr[0].u.mi.dx = dx;
      arr[0].u.mi.dy = dy;
      arr[0].u.mi.mouseData = data;
      SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
    }

    public static void SendKey(ushort vk, bool up) {
      INPUT[] arr = new INPUT[1];
      arr[0].type = 1;
      arr[0].u.ki.wVk = vk;
      arr[0].u.ki.dwFlags = up ? 2u : 0u;
      SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
    }

    public static void SendUnicodeChar(char ch, bool up) {
      INPUT[] arr = new INPUT[1];
      arr[0].type = 1;
      arr[0].u.ki.wVk = 0;
      arr[0].u.ki.wScan = ch;
      arr[0].u.ki.dwFlags = 4u | (up ? 2u : 0u);
      SendInput(1, arr, Marshal.SizeOf(typeof(INPUT)));
    }

    public static void SendCombo(ushort[] vks) {
      int n = vks.Length;
      if (n == 0) return;
      INPUT[] arr = new INPUT[n * 2];
      int k = 0;
      for (int i = 0; i < n; i++) {
        arr[k].type = 1;
        arr[k].u.ki.wVk = vks[i];
        arr[k].u.ki.dwFlags = 0;
        k++;
      }
      for (int i = n - 1; i >= 0; i--) {
        arr[k].type = 1;
        arr[k].u.ki.wVk = vks[i];
        arr[k].u.ki.dwFlags = 2;
        k++;
      }
      SendInput((uint)k, arr, Marshal.SizeOf(typeof(INPUT)));
    }
  }

  internal sealed class MonitorInfo {
    public int index;
    public string label;
    public bool primary;
    public int x;
    public int y;
    public int w;
    public int h;
  }

  internal sealed class TaskItem {
    public int Id;
    public string Op;
    public Dictionary<string, object> Req;
  }

  public static class Program {
    private static readonly object OutLock = new object();
    private static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 32 * 1024 * 1024 };
    private static readonly BlockingCollection<TaskItem> FrameQueue = new BlockingCollection<TaskItem>(8);
    private static readonly BlockingCollection<TaskItem> CtrlQueue = new BlockingCollection<TaskItem>(64);
    private static readonly Dictionary<string, ushort> VkMap = BuildVkMap();
    private static readonly ImageCodecInfo JpegCodec = FindJpegCodec();
    private static volatile bool Quitting = false;

    private static ImageCodecInfo FindJpegCodec() {
      foreach (ImageCodecInfo c in ImageCodecInfo.GetImageEncoders()) {
        if (string.Equals(c.MimeType, "image/jpeg", StringComparison.OrdinalIgnoreCase)) return c;
      }
      return null;
    }

    private static Dictionary<string, ushort> BuildVkMap() {
      var m = new Dictionary<string, ushort>(StringComparer.OrdinalIgnoreCase);
      m["lwin"] = 91; m["win"] = 91; m["rwin"] = 92;
      m["ctrl"] = 17; m["alt"] = 18; m["shift"] = 16;
      m["enter"] = 13; m["esc"] = 27; m["tab"] = 9;
      m["back"] = 8; m["backspace"] = 8; m["del"] = 46; m["ins"] = 45;
      m["space"] = 32;
      m["up"] = 38; m["down"] = 40; m["left"] = 37; m["right"] = 39;
      m["home"] = 36; m["end"] = 35; m["pgup"] = 33; m["pgdn"] = 34;
      m["caps"] = 20; m["num"] = 144; m["scroll"] = 145; m["prtsc"] = 44; m["apps"] = 93;
      m["-"] = 189; m["="] = 187; m["["] = 219; m["]"] = 221; m["\\"] = 220;
      m[";"] = 186; m["'"] = 222; m[","] = 188; m["."] = 190; m["/"] = 191; m["grave"] = 192; m[((char)96).ToString()] = 192;
      for (int i = 1; i <= 12; i++) m["f" + i] = (ushort)(111 + i);
      return m;
    }

    private static void Emit(Dictionary<string, object> obj) {
      string line = "#RD#" + Json.Serialize(obj);
      lock (OutLock) {
        Console.Out.WriteLine(line);
        Console.Out.Flush();
      }
    }

    private static int GetInt(Dictionary<string, object> d, string key, int defVal) {
      object v;
      if (d == null || !d.TryGetValue(key, out v) || v == null) return defVal;
      try { return Convert.ToInt32(v); } catch { return defVal; }
    }

    private static double GetDouble(Dictionary<string, object> d, string key, double defVal) {
      object v;
      if (d == null || !d.TryGetValue(key, out v) || v == null) return defVal;
      try { return Convert.ToDouble(v); } catch { return defVal; }
    }

    private static string GetString(Dictionary<string, object> d, string key, string defVal) {
      object v;
      if (d == null || !d.TryGetValue(key, out v) || v == null) return defVal;
      return Convert.ToString(v) ?? defVal;
    }

    private static bool GetBool(Dictionary<string, object> d, string key, bool defVal) {
      object v;
      if (d == null || !d.TryGetValue(key, out v) || v == null) return defVal;
      try { return Convert.ToBoolean(v); } catch { return defVal; }
    }

    private static List<MonitorInfo> GetMonitors() {
      Screen[] all = Screen.AllScreens;
      var list = new List<MonitorInfo>(all.Length);
      int idx = 0;
      foreach (Screen sc in all) {
        Rectangle b = sc.Bounds;
        list.Add(new MonitorInfo {
          index = idx,
          label = sc.Primary ? ("主屏 " + (idx + 1)) : ("屏幕 " + (idx + 1)),
          primary = sc.Primary,
          x = b.X,
          y = b.Y,
          w = b.Width,
          h = b.Height
        });
        idx++;
      }
      return list;
    }

    private static Rectangle ResolveCaptureRect(int displayIdx, out int resolvedIdx) {
      List<MonitorInfo> mons = GetMonitors();
      if (mons.Count == 0) {
        resolvedIdx = 0;
        return Rectangle.Empty;
      }
      if (displayIdx == -1 && mons.Count > 1) {
        resolvedIdx = -1;
        Rectangle r = new Rectangle(mons[0].x, mons[0].y, mons[0].w, mons[0].h);
        for (int i = 1; i < mons.Count; i++) {
          r = Rectangle.Union(r, new Rectangle(mons[i].x, mons[i].y, mons[i].w, mons[i].h));
        }
        return r;
      }
      if (displayIdx >= 0 && displayIdx < mons.Count) {
        resolvedIdx = displayIdx;
        MonitorInfo m = mons[displayIdx];
        return new Rectangle(m.x, m.y, m.w, m.h);
      }
      for (int i = 0; i < mons.Count; i++) {
        if (mons[i].primary) {
          resolvedIdx = i;
          return new Rectangle(mons[i].x, mons[i].y, mons[i].w, mons[i].h);
        }
      }
      resolvedIdx = 0;
      return new Rectangle(mons[0].x, mons[0].y, mons[0].w, mons[0].h);
    }

    private static string ComputeSampleHash(Bitmap bmp, int displayIdx, int scalePct, int q) {
      BitmapData data = bmp.LockBits(
        new Rectangle(0, 0, bmp.Width, bmp.Height),
        ImageLockMode.ReadOnly,
        PixelFormat.Format32bppArgb
      );
      try {
        int w = bmp.Width;
        int h = bmp.Height;
        int stride = Math.Abs(data.Stride);
        int rows = Math.Min(40, h);
        int cols = Math.Min(64, w);
        byte[] rowBuf = new byte[stride];
        ulong hash = 14695981039346656037UL;
        hash ^= (ulong)(displayIdx + 10); hash *= 1099511628211UL;
        hash ^= (ulong)scalePct; hash *= 1099511628211UL;
        hash ^= (ulong)q; hash *= 1099511628211UL;
        hash ^= (ulong)w; hash *= 1099511628211UL;
        hash ^= (ulong)h; hash *= 1099511628211UL;
        for (int ry = 0; ry < rows; ry++) {
          int y = rows <= 1 ? 0 : (int)((long)ry * (h - 1) / (rows - 1));
          IntPtr ptr = new IntPtr(data.Scan0.ToInt64() + (long)y * data.Stride);
          Marshal.Copy(ptr, rowBuf, 0, stride);
          for (int cx = 0; cx < cols; cx++) {
            int x = cols <= 1 ? 0 : (int)((long)cx * (w - 1) / (cols - 1));
            int off = x * 4;
            if (off + 2 < stride) {
              hash ^= rowBuf[off]; hash *= 1099511628211UL;
              hash ^= rowBuf[off + 1]; hash *= 1099511628211UL;
              hash ^= rowBuf[off + 2]; hash *= 1099511628211UL;
            }
          }
        }
        return hash.ToString("x16");
      } finally {
        bmp.UnlockBits(data);
      }
    }

    private static void HandleFrame(TaskItem item) {
      var resp = new Dictionary<string, object>();
      resp["id"] = item.Id;
      try {
        if (Native.IsSecureDesktop()) {
          resp["ok"] = false;
          resp["code"] = "SECURE_DESKTOP";
          resp["err"] = "当前处于锁屏或 UAC 安全桌面，Windows 限制应用截屏与操控";
          Emit(resp);
          return;
        }
        int displayReq = GetInt(item.Req, "display", 0);
        double scale = GetDouble(item.Req, "scale", 0.5);
        if (scale < 0.2) scale = 0.2;
        if (scale > 1.0) scale = 1.0;
        int q = GetInt(item.Req, "q", 55);
        if (q < 25) q = 25;
        if (q > 95) q = 95;
        string sinceHash = GetString(item.Req, "hash", "");

        int resolvedIdx;
        Rectangle rect = ResolveCaptureRect(displayReq, out resolvedIdx);
        if (rect.Width < 1 || rect.Height < 1) {
          resp["ok"] = false;
          resp["code"] = "NO_SCREEN";
          resp["err"] = "未检测到可用显示器";
          Emit(resp);
          return;
        }

        Native.POINT cp;
        int relCx = -1;
        int relCy = -1;
        if (Native.GetCursorPos(out cp)) {
          if (cp.X >= rect.X && cp.X < rect.X + rect.Width && cp.Y >= rect.Y && cp.Y < rect.Y + rect.Height) {
            relCx = cp.X - rect.X;
            relCy = cp.Y - rect.Y;
          }
        }

        int scalePct = (int)Math.Round(scale * 100.0);
        using (Bitmap full = new Bitmap(rect.Width, rect.Height, PixelFormat.Format32bppArgb)) {
          using (Graphics g = Graphics.FromImage(full)) {
            g.CopyFromScreen(rect.X, rect.Y, 0, 0, rect.Size, CopyPixelOperation.SourceCopy);
          }

          string frameHash = ComputeSampleHash(full, resolvedIdx, scalePct, q);
          if (!string.IsNullOrEmpty(sinceHash) && string.Equals(sinceHash, frameHash, StringComparison.Ordinal)) {
            resp["ok"] = true;
            resp["unchanged"] = true;
            resp["hash"] = frameHash;
            resp["display"] = resolvedIdx;
            resp["w"] = rect.Width;
            resp["h"] = rect.Height;
            resp["cx"] = relCx;
            resp["cy"] = relCy;
            Emit(resp);
            return;
          }

          int fw = Math.Max(1, (int)Math.Round(rect.Width * scale));
          int fh = Math.Max(1, (int)Math.Round(rect.Height * scale));
          Bitmap outBmp = full;
          Bitmap scaledBmp = null;
          try {
            if (fw != rect.Width || fh != rect.Height) {
              scaledBmp = new Bitmap(fw, fh, PixelFormat.Format24bppRgb);
              using (Graphics g2 = Graphics.FromImage(scaledBmp)) {
                g2.InterpolationMode = InterpolationMode.Bilinear;
                g2.CompositingQuality = CompositingQuality.HighSpeed;
                g2.PixelOffsetMode = PixelOffsetMode.Half;
                g2.DrawImage(full, new Rectangle(0, 0, fw, fh), new Rectangle(0, 0, rect.Width, rect.Height), GraphicsUnit.Pixel);
              }
              outBmp = scaledBmp;
            }

            byte[] bytes;
            using (MemoryStream ms = new MemoryStream()) {
              if (JpegCodec != null) {
                using (EncoderParameters ep = new EncoderParameters(1)) {
                  ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, (long)q);
                  outBmp.Save(ms, JpegCodec, ep);
                }
              } else {
                outBmp.Save(ms, ImageFormat.Jpeg);
              }
              bytes = ms.ToArray();
            }

            resp["ok"] = true;
            resp["unchanged"] = false;
            resp["hash"] = frameHash;
            resp["display"] = resolvedIdx;
            resp["w"] = rect.Width;
            resp["h"] = rect.Height;
            resp["fw"] = fw;
            resp["fh"] = fh;
            resp["cx"] = relCx;
            resp["cy"] = relCy;
            resp["b64"] = Convert.ToBase64String(bytes);
            Emit(resp);
          } finally {
            if (scaledBmp != null) scaledBmp.Dispose();
          }
        }
      } catch (Exception ex) {
        resp["ok"] = false;
        if (Native.IsSecureDesktop()) {
          resp["code"] = "SECURE_DESKTOP";
          resp["err"] = "当前处于锁屏或 UAC 安全桌面，Windows 限制应用截屏与操控";
        } else {
          resp["code"] = "CAPTURE_FAILED";
          resp["err"] = ex.Message;
        }
        Emit(resp);
      }
    }

    private static List<Dictionary<string, object>> EnumTopWindows() {
      var list = new List<Dictionary<string, object>>();
      IntPtr fg = Native.GetForegroundWindow();
      uint selfPid = (uint)Process.GetCurrentProcess().Id;
      Native.EnumWindows((hWnd, lParam) => {
        if (!Native.IsWindowVisible(hWnd)) return true;
        int len = Native.GetWindowTextLength(hWnd);
        if (len <= 0) return true;
        int exStyle = Native.GetWindowLong(hWnd, Native.GWL_EXSTYLE);
        if ((exStyle & Native.WS_EX_TOOLWINDOW) != 0) return true;
        int cloaked = 0;
        try {
          if (Native.DwmGetWindowAttribute(hWnd, Native.DWMWA_CLOAKED, out cloaked, Marshal.SizeOf(typeof(int))) == 0 && cloaked != 0) {
            return true;
          }
        } catch {}
        var sb = new StringBuilder(len + 1);
        Native.GetWindowText(hWnd, sb, sb.Capacity);
        string title = sb.ToString().Trim();
        if (title.Length == 0) return true;
        if (title == "Program Manager" || title == "Windows Input Experience") return true;
        uint pid = 0;
        Native.GetWindowThreadProcessId(hWnd, out pid);
        if (pid == selfPid) return true;
        string procName = "";
        try {
          using (Process p = Process.GetProcessById((int)pid)) {
            procName = p.ProcessName;
          }
        } catch {}
        list.Add(new Dictionary<string, object> {
          { "hwnd", hWnd.ToInt64().ToString() },
          { "title", title.Length > 120 ? title.Substring(0, 120) : title },
          { "process", procName },
          { "active", hWnd == fg },
          { "minimized", Native.IsIconic(hWnd) }
        });
        return list.Count < 32;
      }, IntPtr.Zero);
      return list;
    }

    private static bool FocusWindow(long hwndVal) {
      IntPtr hWnd = new IntPtr(hwndVal);
      if (hWnd == IntPtr.Zero) return false;
      if (Native.IsIconic(hWnd)) {
        Native.ShowWindow(hWnd, Native.SW_RESTORE);
      } else {
        Native.ShowWindow(hWnd, Native.SW_SHOW);
      }
      IntPtr fg = Native.GetForegroundWindow();
      uint fgPid;
      uint targetPid;
      uint fgTid = fg != IntPtr.Zero ? Native.GetWindowThreadProcessId(fg, out fgPid) : 0;
      uint targetTid = Native.GetWindowThreadProcessId(hWnd, out targetPid);
      uint curTid = Native.GetCurrentThreadId();
      bool attachedFg = false;
      bool attachedTarget = false;
      try {
        if (fgTid != 0 && fgTid != curTid) attachedFg = Native.AttachThreadInput(curTid, fgTid, true);
        if (targetTid != 0 && targetTid != curTid) attachedTarget = Native.AttachThreadInput(curTid, targetTid, true);
        Native.BringWindowToTop(hWnd);
        Native.SetForegroundWindow(hWnd);
      } finally {
        if (attachedTarget) Native.AttachThreadInput(curTid, targetTid, false);
        if (attachedFg) Native.AttachThreadInput(curTid, fgTid, false);
      }
      return true;
    }

    private static void HandleCtrl(TaskItem item) {
      var resp = new Dictionary<string, object>();
      resp["id"] = item.Id;
      try {
        switch (item.Op) {
          case "info": {
            List<MonitorInfo> mons = GetMonitors();
            int primaryIdx = 0;
            for (int i = 0; i < mons.Count; i++) {
              if (mons[i].primary) { primaryIdx = i; break; }
            }
            var monList = new List<Dictionary<string, object>>(mons.Count);
            foreach (MonitorInfo m in mons) {
              monList.Add(new Dictionary<string, object> {
                { "index", m.index },
                { "label", m.label },
                { "primary", m.primary },
                { "x", m.x },
                { "y", m.y },
                { "w", m.w },
                { "h", m.h }
              });
            }
            resp["ok"] = true;
            resp["monitors"] = monList;
            resp["primary"] = primaryIdx;
            resp["w"] = mons.Count > 0 ? mons[primaryIdx].w : 0;
            resp["h"] = mons.Count > 0 ? mons[primaryIdx].h : 0;
            resp["secureDesktop"] = Native.IsSecureDesktop();
            break;
          }
          case "mouse": {
            string mop = GetString(item.Req, "mop", "");
            int displayReq = GetInt(item.Req, "display", 0);
            int resolvedIdx;
            Rectangle rect = ResolveCaptureRect(displayReq, out resolvedIdx);
            int relX = GetInt(item.Req, "x", 0);
            int relY = GetInt(item.Req, "y", 0);
            int absX = rect.X + Math.Max(0, Math.Min(Math.Max(0, rect.Width - 1), relX));
            int absY = rect.Y + Math.Max(0, Math.Min(Math.Max(0, rect.Height - 1), relY));
            int delta = GetInt(item.Req, "delta", 0);
            switch (mop) {
              case "move":
                Native.SetCursorPos(absX, absY);
                break;
              case "click":
                Native.SetCursorPos(absX, absY);
                Native.SendMouse(2, 0, 0, 0);
                Native.SendMouse(4, 0, 0, 0);
                break;
              case "dclick":
                Native.SetCursorPos(absX, absY);
                Native.SendMouse(2, 0, 0, 0); Native.SendMouse(4, 0, 0, 0);
                Native.SendMouse(2, 0, 0, 0); Native.SendMouse(4, 0, 0, 0);
                break;
              case "right":
                Native.SetCursorPos(absX, absY);
                Native.SendMouse(8, 0, 0, 0);
                Native.SendMouse(16, 0, 0, 0);
                break;
              case "middle":
                Native.SetCursorPos(absX, absY);
                Native.SendMouse(32, 0, 0, 0);
                Native.SendMouse(64, 0, 0, 0);
                break;
              case "mdown":
                Native.SetCursorPos(absX, absY);
                Native.SendMouse(2, 0, 0, 0);
                break;
              case "mup":
                Native.SendMouse(4, 0, 0, 0);
                break;
              case "wheel": {
                uint ud = unchecked((uint)delta);
                Native.SendMouse(0x0800, 0, 0, ud);
                break;
              }
              case "hwheel": {
                uint ud = unchecked((uint)delta);
                Native.SendMouse(0x1000, 0, 0, ud);
                break;
              }
              default:
                throw new Exception("bad mop " + mop);
            }
            resp["ok"] = true;
            break;
          }
          case "key": {
            object rawKeys;
            if (!item.Req.TryGetValue("keys", out rawKeys) || rawKeys == null) throw new Exception("keys required");
            var arr = rawKeys as object[];
            if (arr == null) {
              var listObj = rawKeys as System.Collections.ArrayList;
              if (listObj != null) arr = listObj.ToArray();
            }
            if (arr == null || arr.Length == 0) throw new Exception("keys required");
            if (arr.Length > 6) throw new Exception("too many keys");
            var vks = new List<ushort>(arr.Length);
            foreach (object kObj in arr) {
              string nm = (Convert.ToString(kObj) ?? "").Trim().ToLowerInvariant();
              ushort vk;
              if (nm.Length == 1 && ((nm[0] >= '0' && nm[0] <= '9') || (nm[0] >= 'a' && nm[0] <= 'z'))) {
                vks.Add((ushort)char.ToUpperInvariant(nm[0]));
              } else if (VkMap.TryGetValue(nm, out vk)) {
                vks.Add(vk);
              } else {
                throw new Exception("bad key " + nm);
              }
            }
            Native.SendCombo(vks.ToArray());
            resp["ok"] = true;
            break;
          }
          case "text": {
            string t = GetString(item.Req, "text", "");
            bool paste = GetBool(item.Req, "paste", false);
            if (paste && t.Length > 0) {
              Clipboard.SetText(t);
              Thread.Sleep(25);
              Native.SendCombo(new ushort[] { 17, (ushort)'V' });
            } else {
              foreach (char ch in t) {
                if (ch == '\r') continue;
                if (ch == '\n') {
                  Native.SendKey(13, false);
                  Native.SendKey(13, true);
                } else {
                  Native.SendUnicodeChar(ch, false);
                  Native.SendUnicodeChar(ch, true);
                }
              }
            }
            resp["ok"] = true;
            resp["typed"] = t.Length;
            break;
          }
          case "clip_get": {
            string txt = "";
            if (Clipboard.ContainsText()) {
              txt = Clipboard.GetText() ?? "";
              if (txt.Length > 32768) txt = txt.Substring(0, 32768);
            }
            resp["ok"] = true;
            resp["text"] = txt;
            break;
          }
          case "clip_set": {
            string txt = GetString(item.Req, "text", "");
            bool paste = GetBool(item.Req, "paste", false);
            if (txt.Length == 0) {
              Clipboard.Clear();
            } else {
              Clipboard.SetText(txt);
              if (paste) {
                Thread.Sleep(25);
                Native.SendCombo(new ushort[] { 17, (ushort)'V' });
              }
            }
            resp["ok"] = true;
            resp["length"] = txt.Length;
            break;
          }
          case "windows": {
            resp["ok"] = true;
            resp["windows"] = EnumTopWindows();
            break;
          }
          case "focus_window": {
            string rawHwnd = GetString(item.Req, "hwnd", "");
            long hwndVal;
            if (!long.TryParse(rawHwnd, out hwndVal) || hwndVal == 0) throw new Exception("bad hwnd");
            resp["ok"] = FocusWindow(hwndVal);
            break;
          }
          case "stop": {
            Quitting = true;
            resp["ok"] = true;
            break;
          }
          default:
            throw new Exception("bad op " + item.Op);
        }
      } catch (Exception ex) {
        resp["ok"] = false;
        resp["err"] = ex.Message;
      }
      Emit(resp);
    }

    [STAThread]
    public static void Main(string[] args) {
      Native.EnableDpiAwareness();
      try { Console.InputEncoding = Encoding.UTF8; } catch {}
      try { Console.OutputEncoding = Encoding.UTF8; } catch {}

      Thread frameThread = new Thread(() => {
        foreach (TaskItem item in FrameQueue.GetConsumingEnumerable()) {
          if (Quitting) break;
          HandleFrame(item);
        }
      }) { IsBackground = true, Name = "RdFrame" };
      frameThread.Start();

      Thread ctrlThread = new Thread(() => {
        foreach (TaskItem item in CtrlQueue.GetConsumingEnumerable()) {
          HandleCtrl(item);
          if (Quitting) break;
        }
      }) { IsBackground = true, Name = "RdCtrl" };
      ctrlThread.SetApartmentState(ApartmentState.STA);
      ctrlThread.Start();

      List<MonitorInfo> mons = GetMonitors();
      var ready = new Dictionary<string, object> {
        { "id", 0 },
        { "ok", true },
        { "op", "ready" },
        { "monitors", mons.Count }
      };
      Emit(ready);

      string line;
      while (!Quitting && (line = Console.In.ReadLine()) != null) {
        line = line.Trim();
        if (line.Length == 0) continue;
        try {
          var req = Json.Deserialize<Dictionary<string, object>>(line);
          if (req == null) continue;
          int id = GetInt(req, "id", 0);
          string op = GetString(req, "op", "");
          var item = new TaskItem { Id = id, Op = op, Req = req };
          if (op == "frame") {
            if (!FrameQueue.TryAdd(item)) {
              Emit(new Dictionary<string, object> { { "id", id }, { "ok", false }, { "err", "抓帧队列繁忙" } });
            }
          } else {
            CtrlQueue.Add(item);
          }
          if (op == "stop") break;
        } catch (Exception ex) {
          Emit(new Dictionary<string, object> { { "id", 0 }, { "ok", false }, { "err", ex.Message } });
        }
      }

      Quitting = true;
      FrameQueue.CompleteAdding();
      CtrlQueue.CompleteAdding();
      ctrlThread.Join(1000);
      frameThread.Join(1000);
    }
  }
}
`

const HELPER_HASH = createHash('sha256').update(HELPER_CS_SOURCE).digest('hex').slice(0, 10)

const findCscExe = (): string | null => {
  const winDir = process.env.WINDIR ?? 'C:\\Windows'
  const candidates = [
    join(winDir, 'Microsoft.NET', 'Framework64', 'v4.0.30319', 'csc.exe'),
    join(winDir, 'Microsoft.NET', 'Framework', 'v4.0.30319', 'csc.exe'),
  ]
  for (const c of candidates) {
    if (existsSync(c)) return c
  }
  return null
}

const ensureHelperExe = async (logFile: string): Promise<string> => {
  const cacheDir = join(dshHome(), 'cache')
  mkdirSync(cacheDir, { recursive: true })
  const exePath = join(cacheDir, `rd-helper-${HELPER_HASH}.exe`)
  if (existsSync(exePath)) return exePath

  const csc = findCscExe()
  if (csc === null) {
    throw new Error('未找到 Windows .NET 4.x 编译环境 (csc.exe)')
  }
  const srcPath = join(cacheDir, `rd-helper-${HELPER_HASH}.cs`)
  const tmpExe = join(cacheDir, `rd-helper-${HELPER_HASH}.${String(process.pid)}.tmp.exe`)
  writeFileSync(srcPath, HELPER_CS_SOURCE, 'utf8')

  await new Promise<void>((resolve, reject) => {
    execFile(
      csc,
      [
        '/nologo',
        '/optimize+',
        '/target:exe',
        `/out:${tmpExe}`,
        '/reference:System.Drawing.dll',
        '/reference:System.Windows.Forms.dll',
        '/reference:System.Web.Extensions.dll',
        srcPath,
      ],
      { timeout: COMPILE_TIMEOUT_MS, windowsHide: true },
      (err, stdout, stderr) => {
        if (err) {
          const detail = (stdout || stderr || err.message).trim().slice(0, 320)
          reject(new Error(`远程桌面助手编译失败: ${detail}`))
          return
        }
        resolve()
      },
    )
  })

  if (!existsSync(exePath)) {
    try {
      const { renameSync } = await import('node:fs')
      renameSync(tmpExe, exePath)
    } catch {
      if (!existsSync(exePath)) throw new Error('远程桌面助手落盘失败')
    }
  }
  void record(logFile, `rd helper compiled hash=${HELPER_HASH}`)
  return exePath
}

interface PendingReq {
  resolve: (v: RdResp) => void
  reject: (e: Error) => void
  timer: ReturnType<typeof setTimeout>
}

interface RdWorkerHandle {
  proc: ChildProcessWithoutNullStreams
  lastActiveAt: number
}

const parseRdLine = (raw: string): RdResp | null => {
  try {
    const parsed: unknown = JSON.parse(raw)
    if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as RdResp
    }
  } catch {
    // 忽略非协议输出行
  }
  return null
}

const clampInt = (v: unknown, lo: number, hi: number): number => {
  const n = Number(v)
  if (!Number.isFinite(n)) return lo
  return Math.min(Math.max(Math.trunc(n), lo), hi)
}

export interface RemoteDesktopRoutesBundle {
  tryHandle: (req: IncomingMessage, res: ServerResponse, url: URL, path: string, method: string) => Promise<boolean>
  stopWorker: () => void
  dispose: () => void
}

export function createRemoteDesktopRoutes(logFile: string): RemoteDesktopRoutesBundle {
  let worker: RdWorkerHandle | null = null
  let starting: Promise<RdWorkerHandle> | null = null
  let stdoutBuf = ''
  let nextReqId = 1
  const pending = new Map<number, PendingReq>()
  let readyResolve: ((v: RdResp) => void) | null = null
  let compilePromise: Promise<string> | null = null
  let frameInflight: Promise<RdResp> | null = null

  const rejectAllPending = (reason: string): void => {
    for (const [id, entry] of pending) {
      clearTimeout(entry.timer)
      pending.delete(id)
      entry.reject(new Error(reason))
    }
  }

  const killWorker = (): void => {
    const w = worker
    worker = null
    starting = null
    frameInflight = null
    if (w === null) return
    const pid = w.proc.pid
    if (typeof pid === 'number' && pid > 0) {
      execFile('taskkill', ['/PID', String(pid), '/T', '/F'], { windowsHide: true }, () => {})
    }
    try {
      w.proc.kill()
    } catch {
      // ignore
    }
    rejectAllPending('远程桌面工作进程已停止')
  }

  const handleLine = (lineRaw: string): void => {
    const line = lineRaw.trim()
    if (!line.startsWith('#RD#')) return
    const parsed = parseRdLine(line.slice(4))
    if (parsed === null) return
    const id = typeof parsed.id === 'number' ? parsed.id : 0
    if (id === 0 && readyResolve !== null) {
      const r = readyResolve
      readyResolve = null
      r(parsed)
      return
    }
    const entry = pending.get(id)
    if (entry !== undefined) {
      clearTimeout(entry.timer)
      pending.delete(id)
      if (worker !== null && parsed.ok === true) {
        worker.lastActiveAt = Date.now()
      }
      entry.resolve(parsed)
    }
  }

  const ensureWorker = async (): Promise<RdWorkerHandle> => {
    if (worker !== null) return worker
    if (starting !== null) return await starting

    starting = (async (): Promise<RdWorkerHandle> => {
      if (compilePromise === null) {
        compilePromise = ensureHelperExe(logFile).catch((err) => {
          compilePromise = null
          throw err
        })
      }
      const exePath = await compilePromise
      return await new Promise<RdWorkerHandle>((resolve, reject) => {
        let proc: ChildProcessWithoutNullStreams
        try {
          proc = spawn(exePath, [], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true })
        } catch (error) {
          reject(error instanceof Error ? error : new Error(String(error)))
          return
        }
        const handle: RdWorkerHandle = { proc, lastActiveAt: Date.now() }
        worker = handle
        stdoutBuf = ''
        let settled = false
        const failStart = (msg: string): void => {
          if (settled) return
          settled = true
          clearTimeout(timer)
          readyResolve = null
          killWorker()
          reject(new Error(msg))
        }
        const timer = setTimeout(() => {
          failStart('远程桌面助手启动超时')
        }, STARTUP_TIMEOUT_MS)

        readyResolve = (ready) => {
          if (settled) return
          settled = true
          clearTimeout(timer)
          if (ready.ok === true) {
            resolve(handle)
          } else {
            killWorker()
            reject(new Error(typeof ready.err === 'string' && ready.err !== '' ? ready.err : '远程桌面助手启动失败'))
          }
        }

        proc.stdout.on('data', (buf: Buffer) => {
          stdoutBuf += buf.toString('utf8')
          let idx = stdoutBuf.indexOf('\n')
          while (idx >= 0) {
            const line = stdoutBuf.slice(0, idx)
            stdoutBuf = stdoutBuf.slice(idx + 1)
            handleLine(line)
            idx = stdoutBuf.indexOf('\n')
          }
        })
        proc.stderr.on('data', (buf: Buffer) => {
          const tail = buf.toString('utf8').trim()
          if (tail !== '') void record(logFile, `rd helper stderr: ${tail.slice(0, 300)}`)
        })
        proc.on('error', (err) => {
          failStart(`远程桌面助手无法启动: ${err.message}`)
        })
        proc.on('exit', () => {
          if (!settled) failStart('远程桌面助手启动过程中意外退出')
          if (worker === handle) {
            worker = null
            rejectAllPending('远程桌面助手已退出')
          }
        })
      })
    })()

    try {
      return await starting
    } finally {
      starting = null
    }
  }

  /** 发送并发协议指令：控制与抓帧按独立线程并行处理，不互相堵塞。 */
  const sendCmd = async (cmd: Record<string, unknown>, timeoutMs = OP_TIMEOUT_MS): Promise<RdResp> => {
    const w = await ensureWorker()
    w.lastActiveAt = Date.now()
    const id = nextReqId++
    if (nextReqId > 1_000_000_000) nextReqId = 1
    return await new Promise<RdResp>((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id)
        reject(new Error('远控指令超时'))
      }, timeoutMs)
      pending.set(id, { resolve, reject, timer })
      try {
        w.proc.stdin.write(`${JSON.stringify({ ...cmd, id })}\n`, 'utf8')
      } catch (error) {
        clearTimeout(timer)
        pending.delete(id)
        killWorker()
        reject(error instanceof Error ? error : new Error(String(error)))
      }
    })
  }

  const sweepTimer = setInterval(() => {
    const w = worker
    if (w !== null && Date.now() - w.lastActiveAt > IDLE_TTL_MS) {
      killWorker()
      void record(logFile, 'rd helper idle-reclaimed')
    }
  }, 60_000)
  sweepTimer.unref?.()

  const tryHandle = async (
    req: IncomingMessage,
    res: ServerResponse,
    url: URL,
    path: string,
    method: string,
  ): Promise<boolean> => {
    if (!path.startsWith('/api/rd/')) return false
    const sub = path.slice('/api/rd/'.length).replace(/\/+$/, '')

    if (sub === 'stop' && method === 'POST') {
      killWorker()
      send(res, 200, { ok: true })
      return true
    }

    if (!allowRemoteDesktop()) {
      send(res, 403, {
        ok: false,
        code: 'RD_DISABLED',
        error: '电脑端尚未开启远程桌面权限，请在电脑端 DSH 设置 -> Agent Mobile 中开启「允许远程桌面」',
      })
      return true
    }
    if (process.platform !== 'win32') {
      send(res, 501, { ok: false, code: 'UNSUPPORTED_OS', error: '远程桌面目前仅支持 Windows 电脑端' })
      return true
    }

    if (sub === 'info' && method === 'GET') {
      const r = await sendCmd({ op: 'info' })
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '读取屏幕信息失败' })
        return true
      }
      send(res, 200, {
        ok: true,
        enabled: true,
        platform: process.platform,
        monitors: Array.isArray(r.monitors) ? r.monitors : [],
        primary: typeof r.primary === 'number' ? r.primary : 0,
        w: typeof r.w === 'number' ? r.w : 0,
        h: typeof r.h === 'number' ? r.h : 0,
        secureDesktop: r.secureDesktop === true,
      })
      return true
    }

    if (sub === 'frame' && method === 'GET') {
      const displayRaw = Number(url.searchParams.get('display') ?? '0')
      const display = Number.isFinite(displayRaw) ? clampInt(displayRaw, -1, 16) : 0
      const scaleRaw = Number(url.searchParams.get('scale') ?? '0.5')
      const scale = Number.isFinite(scaleRaw) ? Math.min(Math.max(scaleRaw, 0.2), 1) : 0.5
      const qRaw = Number(url.searchParams.get('q') ?? '55')
      const q = Number.isFinite(qRaw) ? clampInt(qRaw, 25, 95) : 55
      const hash = (url.searchParams.get('hash') ?? '').trim().slice(0, 32)
      const t0 = Date.now()
      // 抓帧通道自身做单飞排队，绝不阻塞控制通道的鼠标与按键注入
      const prevFrame = frameInflight
      const runFrame = (async (): Promise<RdResp> => {
        if (prevFrame !== null) {
          await prevFrame.catch(() => undefined)
        }
        return await sendCmd({ op: 'frame', display, scale, q, hash }, 12_000)
      })()
      frameInflight = runFrame
      let r: RdResp
      try {
        r = await runFrame
      } finally {
        if (frameInflight === runFrame) frameInflight = null
      }
      if (r.ok !== true) {
        const code = typeof r.code === 'string' ? r.code : 'CAPTURE_FAILED'
        const status = code === 'SECURE_DESKTOP' ? 423 : 500
        send(res, status, {
          ok: false,
          code,
          error: typeof r.err === 'string' && r.err !== '' ? r.err : '截屏失败（可能处于锁屏或 UAC 安全桌面）',
        })
        return true
      }
      send(res, 200, {
        ok: true,
        unchanged: r.unchanged === true,
        hash: typeof r.hash === 'string' ? r.hash : '',
        display: typeof r.display === 'number' ? r.display : display,
        w: typeof r.w === 'number' ? r.w : 0,
        h: typeof r.h === 'number' ? r.h : 0,
        fw: typeof r.fw === 'number' ? r.fw : 0,
        fh: typeof r.fh === 'number' ? r.fh : 0,
        scale,
        cx: typeof r.cx === 'number' ? r.cx : -1,
        cy: typeof r.cy === 'number' ? r.cy : -1,
        b64: typeof r.b64 === 'string' ? r.b64 : '',
        ms: Date.now() - t0,
      })
      return true
    }

    if (sub === 'input' && method === 'POST') {
      const body = await readJson(req, 64 * 1024)
      let cmd: Record<string, unknown> | null = null
      if (typeof body.text === 'string') {
        const text = body.text.slice(0, 8192)
        if (text !== '') {
          cmd = { op: 'text', text, paste: body.paste === true }
        }
      }
      if (cmd === null && Array.isArray(body.keys)) {
        const names = body.keys
          .filter((k): k is string => typeof k === 'string' && k.length > 0 && k.length <= 12)
          .slice(0, 6)
        if (names.length > 0) cmd = { op: 'key', keys: names }
      }
      if (cmd === null && typeof body.mop === 'string') {
        const mop = body.mop
        const mopsOk = ['move', 'click', 'dclick', 'right', 'middle', 'mdown', 'mup', 'wheel', 'hwheel']
        if (!mopsOk.includes(mop)) {
          send(res, 400, { ok: false, error: '不支持的鼠标动作' })
          return true
        }
        const display = clampInt(body.display ?? 0, -1, 16)
        const x = clampInt(body.x, 0, 32768)
        const y = clampInt(body.y, 0, 32768)
        const delta = clampInt(body.delta, -1200, 1200)
        cmd = { op: 'mouse', mop, display, x, y, delta }
      }
      if (cmd === null) {
        send(res, 400, { ok: false, error: '缺少 text / keys / mop 参数' })
        return true
      }
      const r = await sendCmd(cmd)
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '输入注入失败' })
        return true
      }
      send(res, 200, { ok: true })
      return true
    }

    if (sub === 'clipboard' && method === 'GET') {
      const r = await sendCmd({ op: 'clip_get' })
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '读取剪贴板失败' })
        return true
      }
      send(res, 200, { ok: true, text: typeof r.text === 'string' ? r.text : '' })
      return true
    }

    if (sub === 'clipboard' && method === 'POST') {
      const body = await readJson(req, 128 * 1024)
      const text = typeof body.text === 'string' ? body.text.slice(0, 32768) : ''
      const paste = body.paste === true
      const r = await sendCmd({ op: 'clip_set', text, paste })
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '写入剪贴板失败' })
        return true
      }
      send(res, 200, { ok: true, length: text.length })
      return true
    }

    if (sub === 'windows' && method === 'GET') {
      const r = await sendCmd({ op: 'windows' })
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '枚举窗口失败' })
        return true
      }
      send(res, 200, { ok: true, windows: Array.isArray(r.windows) ? r.windows : [] })
      return true
    }

    if (sub === 'windows/focus' && method === 'POST') {
      const body = await readJson(req, 8 * 1024)
      const hwnd = typeof body.hwnd === 'string' ? body.hwnd.trim() : ''
      if (!/^-?\d{1,20}$/.test(hwnd)) {
        send(res, 400, { ok: false, error: '无效的窗口句柄' })
        return true
      }
      const r = await sendCmd({ op: 'focus_window', hwnd })
      if (r.ok !== true) {
        send(res, 500, { ok: false, error: typeof r.err === 'string' ? r.err : '切换窗口失败' })
        return true
      }
      send(res, 200, { ok: true })
      return true
    }

    send(res, 404, { ok: false, error: 'not found', path })
    return true
  }

  const dispose = (): void => {
    clearInterval(sweepTimer)
    killWorker()
  }

  return { tryHandle, stopWorker: killWorker, dispose }
}
