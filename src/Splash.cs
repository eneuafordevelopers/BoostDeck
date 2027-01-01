// BoostDeck - loading window. BoostDeck.exe shows it at once, while PowerShell and the app start
// (a few seconds on a cold start); BoostDeck.ps1 closes it when the main window has been drawn:
//   [BoostDeck.Splash]::Close()
// It is drawn as an outline of the main window (same size, place, colours, sidebar and logo), with a bar that fills
// where the app later shows its scan progress, so the real window replaces it without a jump. No text.
// The bar follows the steps the app has really finished: [BoostDeck.Splash]::Progress(0.6). Between two steps it glides
// (with Windows' animation effects off it jumps). It closes itself after 90 seconds in any case.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace BoostDeck
{
    public static class Splash
    {
        static SplashForm form;
        static volatile bool closed;
        static volatile float progress = 0.04f;
        public static void Progress(double done) { progress = (float)Math.Max(progress, Math.Min(1.0, done)); }
        internal static float Done { get { return progress; } }

        public static void Show(string root)
        {
            var t = new Thread(() =>
            {
                try { var f = new SplashForm(root); form = f; if (!closed) Application.Run(f); }
                catch { /* a missing splash never stops the app */ }
            });
            t.SetApartmentState(ApartmentState.STA);
            t.IsBackground = true;
            t.Start();
        }

        public static void Close()
        {
            closed = true;
            var f = form;
            if (f == null) return;
            try { if (f.IsHandleCreated && !f.IsDisposed) f.BeginInvoke(new Action(f.Close)); } catch { }
        }

        internal static bool IsClosed { get { return closed; } }
    }

    class SplashForm : Form
    {
        // the main window (src\MainWindow.xaml): 1120 x 800, sidebar 228 wide, content from x 264
        const int WinW = 1120, WinH = 800, Caption = 32, SideW = 228, ContentX = 264;

        readonly Image icon;
        readonly Color bg, side, card, cardBorder, fg, track, accent, shape;
        readonly System.Windows.Forms.Timer timer;
        readonly DateTime start = DateTime.Now;
        readonly float k;           // DIP -> pixels (screen DPI x Windows text size)
        readonly bool animate;
        Rectangle bar;
        float shown;                // how full the bar is drawn, 0 - 1

        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
        [DllImport("user32.dll")] static extern bool SystemParametersInfo(int action, int param, ref bool value, int ini);

        public SplashForm(string root)
        {
            var settings = Json(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "BoostDeck", "settings.json"));
            bool dark = IsDark(settings);
            // the app's palette (BoostDeck.ps1)
            bg = dark ? Rgb(0x141518) : Rgb(0xF3F4F6);
            side = dark ? Rgb(0x1A1B1F) : Rgb(0xEAEBEE);
            card = dark ? Rgb(0x202126) : Color.White;
            cardBorder = dark ? Rgb(0x2C2D33) : Rgb(0xE2E3E8);
            fg = dark ? Rgb(0xF2F2F5) : Rgb(0x1B1C1F);
            track = dark ? Rgb(0x2E3036) : Rgb(0xE6E7EB);
            shape = dark ? Rgb(0x25262B) : Rgb(0xE1E2E6);
            accent = dark ? Rgb(0x4DA3FF) : Rgb(0x0A66D0);
            try { icon = new Bitmap(new MemoryStream(File.ReadAllBytes(Path.Combine(root, "src", "app.png")))); } catch { icon = null; }
            bool on = true;
            try { SystemParametersInfo(0x1042, 0, ref on, 0); } catch { }   // SPI_GETCLIENTAREAANIMATION
            animate = on;

            Text = "BoostDeck";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.CenterScreen;
            ShowInTaskbar = true;
            DoubleBuffered = true;
            BackColor = bg;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            float dpi;
            using (var g = CreateGraphics()) dpi = g.DpiX / 96f;
            float text = TextScale();
            var wa = Screen.PrimaryScreen.WorkingArea;
            // same size as the main window, which is scaled by Windows' text size and kept within the screen
            int w = (int)Math.Min(WinW * dpi * text, wa.Width), h = (int)Math.Min(WinH * dpi * text, wa.Height);
            k = Math.Min(w / (float)WinW, h / (float)WinH);
            ClientSize = new Size(w, h);

            timer = new System.Windows.Forms.Timer { Interval = 16 };
            timer.Tick += (s, e) => { if ((DateTime.Now - start).TotalSeconds > 90) Close(); else { Advance(); Invalidate(Rectangle.Inflate(bar, 2, 2)); } };
        }

        void Advance()
        {
            float to = Splash.Done;
            if (!animate) { shown = to; return; }
            shown = shown < to ? shown + Math.Max(0.002f, (to - shown) * 0.14f) : Math.Min(Math.Min(0.98f, to + 0.08f), shown + 0.0006f);
        }

        int S(float v) { return (int)Math.Round(v * k); }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            int round = 2;   // Windows 11: rounded corners like the main window (ignored on Windows 10)
            try { DwmSetWindowAttribute(Handle, 33, ref round, 4); } catch { }
        }

        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            if (Splash.IsClosed) { Close(); return; }
            timer.Start();
        }

        protected override void OnFormClosed(FormClosedEventArgs e) { timer.Stop(); base.OnFormClosed(e); }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            int W = ClientSize.Width, H = ClientSize.Height;
            int top = S(Caption);

            // title bar, as the app draws it (coloured like the window background)
            if (icon != null) g.DrawImage(icon, S(12), S(8), S(16), S(16));
            using (var f = new Font("Segoe UI", 9f * k / Dpi(g)))
                TextRenderer.DrawText(g, "BoostDeck", f, new Point(S(36), S(7)), fg);

            // sidebar: logo and name, then the outline of the navigation
            using (var b = new SolidBrush(side)) g.FillRectangle(b, 0, top, S(SideW), H - top);
            if (icon != null) g.DrawImage(icon, S(20), top + S(18), S(30), S(30));
            using (var f = new Font("Segoe UI Semibold", 12.5f * k / Dpi(g)))
                TextRenderer.DrawText(g, "BoostDeck", f, new Point(S(60), top + S(22)), fg);
            using (var b = new SolidBrush(shape))
                for (int i = 0; i < 8; i++)
                {
                    int y = top + S(74 + 48 * i);
                    Round(g, b, new Rectangle(S(22), y, S(28), S(28)), S(8));
                    Round(g, b, new Rectangle(S(62), y + S(9), S(70 + (i * 37) % 50), S(10)), S(5));
                }

            // content: page title outline, the status card with the bar, then card outlines
            using (var b = new SolidBrush(shape))
            {
                Round(g, b, new Rectangle(S(ContentX), top + S(30), S(170), S(26)), S(8));
                Round(g, b, new Rectangle(S(ContentX), top + S(68), S(300), S(10)), S(5));
            }
            int cw = W - S(ContentX) - S(36);
            var status = new Rectangle(S(ContentX), top + S(100), cw, S(40));
            Card(g, status);
            bar = new Rectangle(status.X + S(16), status.Y + S(18), status.Width - S(32), Math.Max(2, S(3)));
            using (var b = new SolidBrush(track)) Round(g, b, bar, bar.Height);
            var r = new Rectangle(bar.X, bar.Y, (int)(bar.Width * Math.Min(1f, shown)), bar.Height);
            if (r.Width > 0) using (var b = new SolidBrush(accent)) Round(g, b, r, bar.Height);
            Card(g, new Rectangle(S(ContentX), top + S(156), cw, S(318)));
            Card(g, new Rectangle(S(ContentX), top + S(490), cw, Math.Max(S(40), H - top - S(490) - S(24))));
        }

        static float Dpi(Graphics g) { return g.DpiX / 96f; }   // fonts are in points: undo the DPI that k already holds

        void Card(Graphics g, Rectangle r)
        {
            using (var b = new SolidBrush(card)) Round(g, b, r, S(16));
            using (var p = new Pen(cardBorder)) using (var path = RoundPath(r, S(16))) g.DrawPath(p, path);
        }

        static void Round(Graphics g, Brush b, Rectangle r, int radius)
        {
            using (var p = RoundPath(r, radius)) g.FillPath(b, p);
        }

        static GraphicsPath RoundPath(Rectangle r, int radius)
        {
            int d = Math.Max(1, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            var p = new GraphicsPath();
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        static Color Rgb(int v) { return Color.FromArgb((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF); }

        // Windows Settings > Accessibility > Text size, as the app applies it
        static float TextScale()
        {
            try
            {
                object v = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Accessibility", "TextScaleFactor", 100);
                int pct = v is int ? (int)v : 100;
                return pct > 100 ? Math.Min(2.25f, pct / 100f) : 1f;
            }
            catch { return 1f; }
        }

        static bool IsDark(Dictionary<string, object> settings)
        {
            object mode;
            if (settings != null && settings.TryGetValue("themeMode", out mode))
            {
                if ("dark".Equals(mode)) return true;
                if ("light".Equals(mode)) return false;
            }
            try { return Equals(Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1), 0); }
            catch { return false; }
        }

        static Dictionary<string, object> Json(string file)
        {
            try { return new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(File.ReadAllText(file)); }
            catch { return null; }
        }
    }
}
