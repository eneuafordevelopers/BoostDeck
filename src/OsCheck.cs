// BoostDeck - supported Windows check, compiled into BoostDeck.exe and the setup exe.
// Same rule as Test-PBOsValues in BoostDeck.Core.psm1: Windows 10 or 11 (reports 10.0, build 10240 or later),
// a desktop edition (not Windows Server) and not Wine (Linux / macOS).
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace BoostDeck
{
    static class OsCheck
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] static extern IntPtr GetModuleHandleA(string name);
        [DllImport("kernel32.dll", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr module, string name);

        // null when supported, otherwise "version", "server" or "wine"
        public static string Problem()
        {
            try
            {
                IntPtr ntdll = GetModuleHandleA("ntdll.dll");
                bool wine = (ntdll != IntPtr.Zero && GetProcAddress(ntdll, "wine_get_version") != IntPtr.Zero)
                    || Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Wine") != null || Registry.CurrentUser.OpenSubKey(@"Software\Wine") != null;
                if (wine) return "wine";
                using (var cv = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion"))
                {
                    object major = cv == null ? null : cv.GetValue("CurrentMajorVersionNumber");
                    int build;
                    if (!(major is int) || (int)major != 10) return "version";
                    if (!int.TryParse(Convert.ToString(cv.GetValue("CurrentBuildNumber")), out build) || build < 10240) return "version";
                }
                using (var po = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\ProductOptions"))
                {
                    if (po == null || !"WinNT".Equals(po.GetValue("ProductType") as string, StringComparison.OrdinalIgnoreCase)) return "server";
                }
                return null;
            }
            catch { return "version"; }
        }

        // English and Turkish, for the few places that cannot read the language files
        public const string Message =
            "BoostDeck runs only on Windows 10 and Windows 11.\n\n" +
            "BoostDeck yaln\u0131zca Windows 10 ve Windows 11'de \u00e7al\u0131\u015f\u0131r.";
    }
}
