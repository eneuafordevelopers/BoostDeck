// BoostDeck - native helpers (memory, recycle bin, window chrome, fast folder scans).
// Compiled into BoostDeck.exe and, when the scripts run in plain PowerShell, loaded with Add-Type.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32;

namespace BoostDeck
{
    public class FileHit
    {
        public string Path;
        public long Size;
        public DateTime Modified;
    }

    public static class Native
    {
        // ------------------------------------------------------------ memory
        [StructLayout(LayoutKind.Sequential)]
        class MEMORYSTATUSEX
        {
            public uint dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
            public uint dwMemoryLoad;
            public ulong ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile, ullTotalVirtual, ullAvailVirtual, ullAvailExtendedVirtual;
        }
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool GlobalMemoryStatusEx([In, Out] MEMORYSTATUSEX m);

        // returns total bytes, available bytes, load percent
        public static ulong[] Memory()
        {
            var m = new MEMORYSTATUSEX();
            GlobalMemoryStatusEx(m);
            return new ulong[] { m.ullTotalPhys, m.ullAvailPhys, m.dwMemoryLoad };
        }

        [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
        [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();

        // Trims the working set of every process we may open. Pages move to the standby list,
        // so nothing is lost: a process pulls them back the next time it needs them.
        public static int TrimAll(int skipPid)
        {
            int n = 0;
            foreach (var p in Process.GetProcesses())
            {
                try
                {
                    if (p.Id <= 4 || p.Id == skipPid) continue;   // never trim the app in front (a game would stutter)
                    IntPtr h = OpenProcess(0x0100 | 0x1000, false, p.Id); // SET_QUOTA | QUERY_LIMITED_INFORMATION
                    if (h != IntPtr.Zero) { if (EmptyWorkingSet(h)) n++; CloseHandle(h); }
                }
                catch { }
                finally { p.Dispose(); }
            }
            return n;
        }

        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        struct TOKEN_PRIVILEGES { public int Count; public long Luid; public int Attr; }
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr h, uint access, out IntPtr token);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string sys, string name, out long luid);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TOKEN_PRIVILEGES state, int len, IntPtr prev, IntPtr retLen);
        [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int infoClass, ref int info, int len);

        static bool EnablePrivilege(string name)
        {
            IntPtr token;
            if (!OpenProcessToken(GetCurrentProcess(), 0x0028, out token)) return false; // ADJUST_PRIVILEGES | QUERY
            try
            {
                long luid;
                if (!LookupPrivilegeValue(null, name, out luid)) return false;
                var tp = new TOKEN_PRIVILEGES { Count = 1, Luid = luid, Attr = 2 };
                return AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero) && Marshal.GetLastWin32Error() == 0;
            }
            finally { CloseHandle(token); }
        }

        // SystemMemoryListInformation (80): 2 = empty all working sets, 3 = flush modified list, 4 = purge standby list.
        // Needs administrator rights; returns false otherwise.
        static bool MemoryCommand(int cmd)
        {
            if (!EnablePrivilege("SeProfileSingleProcessPrivilege")) return false;
            EnablePrivilege("SeIncreaseQuotaPrivilege");
            int c = cmd;
            return NtSetSystemInformation(80, ref c, 4) == 0;
        }
        public static bool EmptyAllWorkingSets() { return MemoryCommand(2); }
        public static bool FlushModifiedList() { return MemoryCommand(3); }
        public static bool PurgeStandbyList() { return MemoryCommand(4); }

        // ------------------------------------------------------------ foreground window
        [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)] struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
        [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint flags);
        [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr mon, ref MONITORINFO mi);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder sb, int max);

        public static int ForegroundPid()
        {
            uint pid;
            GetWindowThreadProcessId(GetForegroundWindow(), out pid);
            return (int)pid;
        }

        // true while a game (or any app) covers the whole monitor
        public static bool IsForegroundFullscreen()
        {
            IntPtr h = GetForegroundWindow();
            if (h == IntPtr.Zero) return false;
            var cls = new System.Text.StringBuilder(64);
            GetClassName(h, cls, 64);
            string c = cls.ToString();
            if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd") return false;
            RECT r;
            if (!GetWindowRect(h, out r)) return false;
            var mi = new MONITORINFO { cbSize = Marshal.SizeOf(typeof(MONITORINFO)) };
            if (!GetMonitorInfo(MonitorFromWindow(h, 2), ref mi)) return false;
            return r.Left <= mi.rcMonitor.Left && r.Top <= mi.rcMonitor.Top && r.Right >= mi.rcMonitor.Right && r.Bottom >= mi.rcMonitor.Bottom;
        }

        // ------------------------------------------------------------ graphics driver
        [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

        // Win + Ctrl + Shift + B: Windows restarts the graphics driver. The screen goes black for a moment,
        // open apps keep running.
        public static void RestartGraphicsDriver()
        {
            const uint EXT = 1, UP = 2;
            keybd_event(0x5B, 0, EXT, UIntPtr.Zero);       // LWIN
            keybd_event(0x11, 0, 0, UIntPtr.Zero);         // CTRL
            keybd_event(0x10, 0, 0, UIntPtr.Zero);         // SHIFT
            keybd_event(0x42, 0, 0, UIntPtr.Zero);         // B
            Thread.Sleep(30);
            keybd_event(0x42, 0, UP, UIntPtr.Zero);
            keybd_event(0x10, 0, UP, UIntPtr.Zero);
            keybd_event(0x11, 0, UP, UIntPtr.Zero);
            keybd_event(0x5B, 0, EXT | UP, UIntPtr.Zero);
        }

        // ------------------------------------------------------------ mouse
        [DllImport("user32.dll")] static extern bool SystemParametersInfo(uint action, uint param, int[] value, uint winIni);

        // Applies "Enhance pointer precision" immediately (the registry value only applies at sign-in).
        public static void SetMouseAcceleration(bool on)
        {
            var v = on ? new int[] { 6, 10, 1 } : new int[] { 0, 0, 0 };
            SystemParametersInfo(0x0004, 0, v, 0x01 | 0x02); // SPI_SETMOUSE, update ini + broadcast
        }

        // ------------------------------------------------------------ recycle bin
        [StructLayout(LayoutKind.Sequential)]
        struct SHQUERYRBINFO { public int cbSize; public long i64Size; public long i64NumItems; }
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHQueryRecycleBin(string root, ref SHQUERYRBINFO info);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHEmptyRecycleBin(IntPtr hwnd, string root, uint flags);

        public static long[] RecycleBin()
        {
            var i = new SHQUERYRBINFO();
            i.cbSize = Marshal.SizeOf(typeof(SHQUERYRBINFO));
            SHQueryRecycleBin(null, ref i);
            return new long[] { i.i64Size, i.i64NumItems };
        }
        public static bool EmptyRecycleBin() { return SHEmptyRecycleBin(IntPtr.Zero, null, 0x1 | 0x2 | 0x4) == 0; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetVolumePathNameW(string file, StringBuilder mount, int len);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool GetVolumeNameForVolumeMountPointW(string mount, StringBuilder name, int len);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern int QueryDosDeviceW(string device, StringBuilder target, int len);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern uint GetDriveTypeW(string root);

        // Room for `size` more bytes. Windows makes room by deleting the oldest recycled files for good, so the bin
        // must take the new file without exceeding its limit.
        public static bool FitsRecycleBin(long size, long used, long capacity) { return size >= 0 && capacity > 0 && size <= capacity - used; }

        // True only when Windows would really put this file or folder in the Recycle Bin. Everything it would delete
        // for good instead is refused: network, removable and SUBST drives, a bin that is turned off, a file that
        // does not fit. When anything cannot be read the answer is no.
        public static bool CanRecycle(string path)
        {
            try
            {
                string full = Path.GetFullPath(path);
                if (full.StartsWith(@"\\")) return false;
                bool isDir = Directory.Exists(full);
                if (!isDir && !File.Exists(full)) return false;

                var target = new StringBuilder(1024);
                if (QueryDosDeviceW(full.Substring(0, 2), target, target.Capacity) == 0 || target.ToString().StartsWith(@"\??\")) return false;   // SUBST
                var mount = new StringBuilder(1024);
                if (!GetVolumePathNameW(full, mount, mount.Capacity) || GetDriveTypeW(mount.ToString()) != 3) return false;                       // 3: fixed disk
                var volume = new StringBuilder(128);
                if (!GetVolumeNameForVolumeMountPointW(mount.ToString(), volume, volume.Capacity)) return false;
                string name = volume.ToString();
                int a = name.IndexOf('{'), b = name.IndexOf('}');
                if (a < 0 || b < a) return false;

                const string explorer = @"Software\Microsoft\Windows\CurrentVersion\";
                foreach (var hive in new[] { Registry.CurrentUser, Registry.LocalMachine })
                    using (var k = hive.OpenSubKey(explorer + @"Policies\Explorer"))
                        if (k != null && Convert.ToInt32(k.GetValue("NoRecycleFiles", 0)) != 0) return false;

                long capacity = (long)(new DriveInfo(mount.ToString()).TotalSize * 0.05);     // below Windows' default when no limit is stored
                using (var k = Registry.CurrentUser.OpenSubKey(explorer + @"Explorer\BitBucket\Volume\" + name.Substring(a, b - a + 1)))
                {
                    if (k != null)
                    {
                        if (Convert.ToInt32(k.GetValue("NukeOnDelete", 0)) != 0) return false;
                        object max = k.GetValue("MaxCapacity");
                        if (max != null) capacity = (long)unchecked((uint)Convert.ToInt32(max)) * 1024 * 1024;
                    }
                }
                var bin = new SHQUERYRBINFO();
                bin.cbSize = Marshal.SizeOf(typeof(SHQUERYRBINFO));
                if (SHQueryRecycleBin(mount.ToString(), ref bin) != 0) return false;
                return FitsRecycleBin(isDir ? FolderSize(full)[0] : new FileInfo(full).Length, bin.i64Size, capacity);
            }
            catch { return false; }
        }

        // ------------------------------------------------------------ window chrome
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        // Dark or light title bar, and (Windows 11) a caption colour that matches the app background.
        public static void SetTitleBar(IntPtr hwnd, bool dark, int rgb)
        {
            int v = dark ? 1 : 0;
            if (DwmSetWindowAttribute(hwnd, 20, ref v, 4) != 0) DwmSetWindowAttribute(hwnd, 19, ref v, 4);
            int colorref = ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF);
            DwmSetWindowAttribute(hwnd, 35, ref colorref, 4);
        }

        // ------------------------------------------------------------ files
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetCompressedFileSizeW(string path, out uint high);

        static IEnumerable<FileInfo> Walk(string root)
        {
            var stack = new Stack<DirectoryInfo>();
            DirectoryInfo start;
            try { start = new DirectoryInfo(root); if (!start.Exists) yield break; } catch { yield break; }
            stack.Push(start);
            while (stack.Count > 0)
            {
                var d = stack.Pop();
                FileSystemInfo[] items;
                try { items = d.GetFileSystemInfos(); } catch { continue; }
                foreach (var it in items)
                {
                    if ((it.Attributes & FileAttributes.ReparsePoint) != 0) continue; // never follow junctions
                    var di = it as DirectoryInfo;
                    if (di != null) stack.Push(di);
                    else yield return (FileInfo)it;
                }
            }
        }

        // returns logical size and size on disk (differs when the folder is compressed)
        public static long[] FolderSize(string root)
        {
            long logical = 0, onDisk = 0;
            foreach (var f in Walk(root))
            {
                try
                {
                    logical += f.Length;
                    uint high;
                    uint low = GetCompressedFileSizeW(f.FullName, out high);
                    if (low == 0xFFFFFFFF && Marshal.GetLastWin32Error() != 0) onDisk += f.Length;
                    else onDisk += ((long)high << 32) + low;
                }
                catch { }
            }
            return new long[] { logical, onDisk };
        }

        public static List<FileHit> LargeFiles(string[] roots, long minSize, int max)
        {
            var all = new List<FileHit>();
            foreach (var r in roots)
                foreach (var f in Walk(r))
                {
                    try { if (f.Length >= minSize) all.Add(new FileHit { Path = f.FullName, Size = f.Length, Modified = f.LastWriteTime }); }
                    catch { }
                }
            all.Sort((a, b) => b.Size.CompareTo(a.Size));
            if (all.Count > max) all.RemoveRange(max, all.Count - max);
            return all;
        }

        // Likely duplicates: same size, then same fingerprint of the first, middle and last 1 MB.
        public static List<FileHit[]> Duplicates(string[] roots, long minSize, int maxGroups)
        {
            var bySize = new Dictionary<long, List<FileHit>>();
            foreach (var r in roots)
                foreach (var f in Walk(r))
                {
                    try
                    {
                        if (f.Length < minSize) continue;
                        List<FileHit> l;
                        if (!bySize.TryGetValue(f.Length, out l)) { l = new List<FileHit>(); bySize[f.Length] = l; }
                        l.Add(new FileHit { Path = f.FullName, Size = f.Length, Modified = f.LastWriteTime });
                    }
                    catch { }
                }
            var groups = new List<FileHit[]>();
            foreach (var kv in bySize)
            {
                if (kv.Value.Count < 2) continue;
                var byHash = new Dictionary<string, List<FileHit>>();
                foreach (var h in kv.Value)
                {
                    string fp = Fingerprint(h.Path, h.Size);
                    if (fp == null) continue;
                    List<FileHit> l;
                    if (!byHash.TryGetValue(fp, out l)) { l = new List<FileHit>(); byHash[fp] = l; }
                    l.Add(h);
                }
                foreach (var g in byHash.Values)
                    if (g.Count > 1) { g.Sort((a, b) => a.Modified.CompareTo(b.Modified)); groups.Add(g.ToArray()); }
            }
            groups.Sort((a, b) => ((b.Length - 1) * b[0].Size).CompareTo((a.Length - 1) * a[0].Size));
            if (groups.Count > maxGroups) groups.RemoveRange(maxGroups, groups.Count - maxGroups);
            return groups;
        }

        // true only when both files exist, are different files and have the same bytes (read in full)
        public static bool SameContent(string a, string b)
        {
            try
            {
                var fa = new FileInfo(a); var fb = new FileInfo(b);
                if (!fa.Exists || !fb.Exists || fa.Length != fb.Length) return false;
                if (string.Equals(fa.FullName, fb.FullName, StringComparison.OrdinalIgnoreCase)) return false;
                using (var sa = new FileStream(a, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                using (var sb = new FileStream(b, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                {
                    var ba = new byte[1 << 20]; var bb = new byte[1 << 20];
                    while (true)
                    {
                        int na = ReadFull(sa, ba), nb = ReadFull(sb, bb);
                        if (na != nb) return false;
                        if (na == 0) return true;
                        for (int i = 0; i < na; i++) if (ba[i] != bb[i]) return false;
                    }
                }
            }
            catch { return false; }
        }

        static int ReadFull(Stream s, byte[] buf)
        {
            int read = 0, n;
            while (read < buf.Length && (n = s.Read(buf, read, buf.Length - read)) > 0) read += n;
            return read;
        }

        static string Fingerprint(string path, long size)
        {
            try
            {
                using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                using (var sha = SHA1.Create())
                {
                    const int chunk = 1 << 20;
                    var buf = new byte[chunk];
                    long[] offsets = size <= 3L * chunk ? new long[] { 0 } : new long[] { 0, size / 2, size - chunk };
                    foreach (var off in offsets)
                    {
                        fs.Seek(off, SeekOrigin.Begin);
                        int want = size <= 3L * chunk ? (int)Math.Min(size, 3L * chunk) : chunk;
                        var data = new byte[want];
                        int read = 0, n;
                        while (read < want && (n = fs.Read(data, read, want - read)) > 0) read += n;
                        sha.TransformBlock(data, 0, read, null, 0);
                    }
                    sha.TransformFinalBlock(new byte[0], 0, 0);
                    return BitConverter.ToString(sha.Hash);
                }
            }
            catch { return null; }
        }
    }
}
