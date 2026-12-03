#requires -Version 5.1
<#
.SYNOPSIS
    VER-IT Tray-Tool - Helfer im Infobereich der Taskleiste für den IT-Support.

.DESCRIPTION
    Sitzt im Infobereich (Tray) und arbeitet mit globalen Hotkeys:
      - IP-Info:        Rechner, IPv4, Gateway, DNS, MAC, öffentliche IP (Klick = kopieren)
      - Passwörter:     kryptografisch sicher, tastatur-sicher (QWERTZ/QWERTY), mit Buchstabiertafel
      - Ping:           Dauerping mit Verlaufsgrafik, Statistik und Meldung bei Statuswechsel
      - Portcheck:      parallele TCP-Prüfung mit Vorlagen (DC, Mail, 3CX, SonicWall, Veeam ...)
      - Textbausteine:  mit Platzhaltern und Rückfragen, optional direkt ins Ticket eingefügt
      - Kunden:         RDP, Web-Oberflächen, Ablagen, Ping/Portcheck, Notizen, Programme
    Alles zusätzlich über die Schnellstart-Suche (Standard: Strg+Alt+Leertaste).

.PARAMETER ConfigPath
    Konfigurationsdatei. Standard: %APPDATA%\VER-IT\TrayTool\config.json

.PARAMETER Vordergrund
    In der aktuellen Konsole laufen lassen (Fehlersuche, Protokoll wird mit ausgegeben).

.NOTES
    VER-IT Tray-Tool 1.0.0  -  Created by Maximilian Verbaast
    Windows 10/11, Windows PowerShell 5.1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $env:APPDATA 'VER-IT\TrayTool\config.json'),
    [switch]$Vordergrund
)

$ErrorActionPreference = 'Continue'
$script:AppName    = 'VER-IT Tray-Tool'
$script:AppVersion = '1.0.0'
$script:ScriptPath = $PSCommandPath
$script:ScriptDir  = Split-Path -Parent $PSCommandPath

#region Neustart als unsichtbarer STA-Prozess in Windows PowerShell 5.1
$cmdLine        = [Environment]::GetCommandLineArgs() -join ' '
$startedForThis = $cmdLine.IndexOf([IO.Path]::GetFileName($PSCommandPath), [StringComparison]::OrdinalIgnoreCase) -ge 0
$isCore         = $PSVersionTable.PSEdition -eq 'Core'
$isSta          = [Threading.Thread]::CurrentThread.GetApartmentState() -eq [Threading.ApartmentState]::STA
if ($isCore -or -not $isSta -or (-not $startedForThis -and -not $Vordergrund)) {
    $psExe   = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argLine = '-NoProfile -NoLogo -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -ConfigPath "{1}"' -f $PSCommandPath, $ConfigPath
    Start-Process -FilePath $psExe -ArgumentList $argLine -WindowStyle Hidden
    return
}
#endregion

#region C#-Helfer (Hotkeys, Dark-Theme, Schnellstart-Liste, Ping-Grafik, Port-Prüfung)
$script:CSharpSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace VerIt
{
    public static class Native
    {
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
        [DllImport("user32.dll", SetLastError = true)]
        public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")]
        public static extern bool IsWindow(IntPtr hWnd);
        [DllImport("user32.dll")]
        public static extern bool AllowSetForegroundWindow(int processId);
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();
        [DllImport("kernel32.dll")]
        public static extern IntPtr GetConsoleWindow();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
        private static extern int SetWindowTheme(IntPtr hwnd, string appName, string idList);

        public static void ApplyDarkFrame(IntPtr hwnd)
        {
            try
            {
                int on = 1;
                if (DwmSetWindowAttribute(hwnd, 20, ref on, 4) != 0) { DwmSetWindowAttribute(hwnd, 19, ref on, 4); }
            }
            catch { }
        }

        public static void RoundCorners(IntPtr hwnd)
        {
            try { int pref = 2; DwmSetWindowAttribute(hwnd, 33, ref pref, 4); } catch { }
        }

        public static void DarkScrollbars(IntPtr hwnd)
        {
            try { SetWindowTheme(hwnd, "DarkMode_Explorer", null); } catch { }
        }

        public static void SetCueBanner(IntPtr hwnd, string text)
        {
            try { SendMessage(hwnd, 0x1501, (IntPtr)1, text); } catch { }
        }

        public static void SetComboCue(IntPtr hwnd, string text)
        {
            try { SendMessage(hwnd, 0x1703, IntPtr.Zero, text); } catch { }
        }
    }

    public static class Gfx
    {
        public static GraphicsPath Rounded(RectangleF r, float radius)
        {
            GraphicsPath p = new GraphicsPath();
            float d = Math.Max(1f, Math.Min(radius * 2f, Math.Min(r.Width, r.Height)));
            p.AddArc(r.X, r.Y, d, d, 180f, 90f);
            p.AddArc(r.Right - d, r.Y, d, d, 270f, 90f);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0f, 90f);
            p.AddArc(r.X, r.Bottom - d, d, d, 90f, 90f);
            p.CloseFigure();
            return p;
        }
    }

    public sealed class HotkeyEventArgs : EventArgs
    {
        private readonly int id;
        public HotkeyEventArgs(int id) { this.id = id; }
        public int Id { get { return id; } }
    }

    public sealed class HotkeyWindow : NativeWindow, IDisposable
    {
        private readonly List<int> ids = new List<int>();
        public event EventHandler<HotkeyEventArgs> HotkeyPressed;

        public HotkeyWindow() { CreateHandle(new CreateParams()); }

        public int Register(int id, uint modifiers, uint vk)
        {
            if (Native.RegisterHotKey(Handle, id, modifiers | 0x4000u, vk)) { ids.Add(id); return 0; }
            return Marshal.GetLastWin32Error();
        }

        public void UnregisterAll()
        {
            foreach (int id in ids) { Native.UnregisterHotKey(Handle, id); }
            ids.Clear();
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x0312)
            {
                EventHandler<HotkeyEventArgs> handler = HotkeyPressed;
                if (handler != null) { handler(this, new HotkeyEventArgs(m.WParam.ToInt32())); }
                return;
            }
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            UnregisterAll();
            if (Handle != IntPtr.Zero) { DestroyHandle(); }
        }
    }

    public class ToastForm : Form
    {
        public ToastForm()
        {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams cp = base.CreateParams;
                cp.ExStyle |= 0x08000000 | 0x00000080 | 0x00000008;
                return cp;
            }
        }
    }

    public sealed class DarkColors : ProfessionalColorTable
    {
        public static Color Back = Color.FromArgb(23, 24, 29);
        public static Color Hover = Color.FromArgb(40, 42, 50);
        public static Color Line = Color.FromArgb(48, 51, 60);
        public static Color Accent = Color.FromArgb(255, 46, 76);

        public override Color ToolStripDropDownBackground { get { return Back; } }
        public override Color ImageMarginGradientBegin { get { return Back; } }
        public override Color ImageMarginGradientMiddle { get { return Back; } }
        public override Color ImageMarginGradientEnd { get { return Back; } }
        public override Color MenuBorder { get { return Line; } }
        public override Color MenuItemBorder { get { return Hover; } }
        public override Color MenuItemSelected { get { return Hover; } }
        public override Color MenuItemSelectedGradientBegin { get { return Hover; } }
        public override Color MenuItemSelectedGradientEnd { get { return Hover; } }
        public override Color MenuItemPressedGradientBegin { get { return Hover; } }
        public override Color MenuItemPressedGradientMiddle { get { return Hover; } }
        public override Color MenuItemPressedGradientEnd { get { return Hover; } }
        public override Color SeparatorDark { get { return Line; } }
        public override Color SeparatorLight { get { return Back; } }
        public override Color CheckBackground { get { return Accent; } }
        public override Color CheckSelectedBackground { get { return Accent; } }
        public override Color CheckPressedBackground { get { return Accent; } }
    }

    public sealed class DarkRenderer : ToolStripProfessionalRenderer
    {
        public Color TextColor = Color.FromArgb(234, 235, 239);
        public Color MutedColor = Color.FromArgb(140, 145, 156);

        public DarkRenderer() : base(new DarkColors()) { RoundedEdges = false; }

        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
        {
            string tag = e.Item.Tag as string;
            ToolStripMenuItem mi = e.Item as ToolStripMenuItem;
            if (tag == "header") { e.TextColor = DarkColors.Accent; }
            else if (!e.Item.Enabled) { e.TextColor = MutedColor; }
            else if (mi != null && !string.IsNullOrEmpty(mi.ShortcutKeyDisplayString) && e.Text == mi.ShortcutKeyDisplayString) { e.TextColor = MutedColor; }
            else { e.TextColor = TextColor; }
            base.OnRenderItemText(e);
        }

        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e)
        {
            e.ArrowColor = MutedColor;
            base.OnRenderArrow(e);
        }

        protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
        {
            Rectangle r = e.ImageRectangle;
            if (r.Width <= 0 || r.Height <= 0) { return; }
            Graphics g = e.Graphics;
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (GraphicsPath p = Gfx.Rounded(r, r.Width / 5f))
            using (SolidBrush b = new SolidBrush(DarkColors.Accent)) { g.FillPath(b, p); }
            using (Pen pen = new Pen(Color.White, Math.Max(1.6f, r.Width / 9f)))
            {
                pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round; pen.LineJoin = LineJoin.Round;
                g.DrawLines(pen, new PointF[] {
                    new PointF(r.Left + r.Width * 0.25f, r.Top + r.Height * 0.52f),
                    new PointF(r.Left + r.Width * 0.43f, r.Top + r.Height * 0.70f),
                    new PointF(r.Left + r.Width * 0.76f, r.Top + r.Height * 0.32f) });
            }
            g.SmoothingMode = old;
        }
    }

    public sealed class PaletteItem
    {
        public string Title;
        public string Subtitle;
        public string Badge;
        public string Glyph;
        public object Payload;

        public PaletteItem(string title, string subtitle, string badge, string glyph, object payload)
        {
            Title = title; Subtitle = subtitle; Badge = badge; Glyph = glyph; Payload = payload;
        }

        public override string ToString() { return Title; }
    }

    public sealed class PaletteList : ListBox
    {
        public Color RowBack = Color.FromArgb(23, 24, 29);
        public Color RowSelected = Color.FromArgb(40, 42, 50);
        public Color Accent = Color.FromArgb(255, 46, 76);
        public Color TitleColor = Color.FromArgb(234, 235, 239);
        public Color SubColor = Color.FromArgb(140, 145, 156);
        public Color BadgeBack = Color.FromArgb(32, 34, 41);
        public Font TitleFont;
        public Font SubFont;
        public Font BadgeFont;
        public Font GlyphFont;
        public float UiScale = 1f;

        public PaletteList()
        {
            DrawMode = DrawMode.OwnerDrawFixed;
            BorderStyle = BorderStyle.None;
            IntegralHeight = false;
        }

        private int S(float v) { return (int)Math.Round(v * UiScale); }

        protected override void OnDrawItem(DrawItemEventArgs e)
        {
            if (e.Index < 0 || e.Index >= Items.Count) { return; }
            PaletteItem it = Items[e.Index] as PaletteItem;
            Graphics g = e.Graphics;
            Rectangle b = e.Bounds;
            bool sel = (e.State & DrawItemState.Selected) == DrawItemState.Selected;
            using (SolidBrush bg = new SolidBrush(sel ? RowSelected : RowBack)) { g.FillRectangle(bg, b); }
            if (it == null) { return; }
            if (sel) { using (SolidBrush ab = new SolidBrush(Accent)) { g.FillRectangle(ab, b.Left, b.Top + S(7), S(3), b.Height - S(14)); } }

            int x = b.Left + S(16);
            TextFormatFlags center = TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding;
            if (GlyphFont != null && !string.IsNullOrEmpty(it.Glyph))
            {
                Rectangle gr = new Rectangle(x, b.Top, S(24), b.Height);
                TextRenderer.DrawText(g, it.Glyph, GlyphFont, gr, sel ? Accent : SubColor, center);
                x += S(36);
            }

            int right = b.Right - S(14);
            if (!string.IsNullOrEmpty(it.Badge) && BadgeFont != null)
            {
                Size ts = TextRenderer.MeasureText(g, it.Badge, BadgeFont, Size.Empty, TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix);
                int bw = ts.Width + S(16);
                int bh = ts.Height + S(6);
                Rectangle br = new Rectangle(right - bw, b.Top + (b.Height - bh) / 2, bw, bh);
                SmoothingMode old = g.SmoothingMode;
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using (GraphicsPath p = Gfx.Rounded(br, bh / 2f))
                using (SolidBrush bb = new SolidBrush(sel ? Color.FromArgb(56, 59, 70) : BadgeBack)) { g.FillPath(bb, p); }
                g.SmoothingMode = old;
                TextRenderer.DrawText(g, it.Badge, BadgeFont, br, SubColor, center);
                right = br.Left - S(10);
            }

            Font tf = TitleFont ?? Font;
            TextFormatFlags left = TextFormatFlags.Left | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding;
            if (!string.IsNullOrEmpty(it.Subtitle) && SubFont != null)
            {
                int half = b.Height / 2;
                Rectangle tr = new Rectangle(x, b.Top, Math.Max(1, right - x), half + S(1));
                Rectangle sr = new Rectangle(x, b.Top + half + S(2), Math.Max(1, right - x), half - S(2));
                TextRenderer.DrawText(g, it.Title, tf, tr, TitleColor, left | TextFormatFlags.Bottom);
                TextRenderer.DrawText(g, it.Subtitle, SubFont, sr, SubColor, left | TextFormatFlags.Top);
            }
            else
            {
                Rectangle tr = new Rectangle(x, b.Top, Math.Max(1, right - x), b.Height);
                TextRenderer.DrawText(g, it.Title, tf, tr, TitleColor, left | TextFormatFlags.VerticalCenter);
            }
        }
    }

    public sealed class PingGraph : Control
    {
        private readonly List<int> values = new List<int>();
        public int Capacity = 600;
        public float UiScale = 1f;
        public Color Back = Color.FromArgb(23, 24, 29);
        public Color Grid = Color.FromArgb(48, 51, 60);
        public Color Good = Color.FromArgb(46, 212, 122);
        public Color Mid = Color.FromArgb(255, 176, 32);
        public Color Slow = Color.FromArgb(255, 128, 64);
        public Color Lost = Color.FromArgb(255, 46, 76);
        public Color Label = Color.FromArgb(140, 145, 156);
        public string EmptyText = "Noch keine Daten";

        public PingGraph()
        {
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        }

        public void Add(int ms)
        {
            values.Add(ms);
            if (values.Count > Capacity) { values.RemoveAt(0); }
            Invalidate();
        }

        public void ClearValues() { values.Clear(); Invalidate(); }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(Back);
            int pad = (int)(8 * UiScale);
            Rectangle area = new Rectangle(pad, pad, Width - 2 * pad, Height - 2 * pad);
            if (area.Width <= 4 || area.Height <= 4) { return; }

            using (Pen gp = new Pen(Grid))
            {
                gp.DashStyle = DashStyle.Dot;
                for (int k = 1; k <= 3; k++)
                {
                    int y = area.Bottom - (int)(area.Height * k / 4f);
                    g.DrawLine(gp, area.Left, y, area.Right, y);
                }
            }

            if (values.Count == 0)
            {
                TextRenderer.DrawText(g, EmptyText, Font, area, Label, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
                return;
            }

            int barW = Math.Max(2, (int)(5 * UiScale));
            int gap = Math.Max(1, (int)(2 * UiScale));
            int maxBars = Math.Max(1, (area.Width + gap) / (barW + gap));
            int start = Math.Max(0, values.Count - maxBars);
            int maxMs = 20;
            for (int i = start; i < values.Count; i++) { if (values[i] > maxMs) { maxMs = values[i]; } }
            float top = maxMs * 1.15f;

            int x = area.Right - (values.Count - start) * (barW + gap) + gap;
            for (int i = start; i < values.Count; i++)
            {
                int v = values[i];
                Color c;
                int h;
                if (v < 0) { c = Color.FromArgb(150, Lost); h = area.Height; }
                else
                {
                    h = Math.Max((int)(2 * UiScale), (int)(area.Height * (v / top)));
                    c = v < 50 ? Good : (v < 150 ? Mid : Slow);
                }
                using (SolidBrush b = new SolidBrush(c)) { g.FillRectangle(b, x, area.Bottom - h, barW, h); }
                x += barW + gap;
            }
            TextRenderer.DrawText(g, ((int)top).ToString() + " ms", Font, new Point(area.Left, area.Top), Label);
        }
    }

    public sealed class PortProbe
    {
        private readonly object sync = new object();
        private readonly int port;
        private TcpClient client;
        private Stopwatch watch;
        private volatile bool done;
        private string state = "pending";
        private string detail = "";
        private long elapsed = -1;
        public object Tag;

        public PortProbe(int port) { this.port = port; }
        public int Port { get { return port; } }
        public bool IsDone { get { return done; } }
        public string State { get { return state; } }
        public string Detail { get { return detail; } }
        public long ElapsedMs { get { return elapsed; } }

        public void Start(IPAddress address, int timeoutMs)
        {
            watch = Stopwatch.StartNew();
            Task connect;
            try
            {
                client = new TcpClient(address.AddressFamily);
                connect = client.ConnectAsync(address, port);
            }
            catch (Exception ex) { Finish("error", ex.Message); return; }

            connect.ContinueWith(t => { AggregateException ignored = t.Exception; }, TaskContinuationOptions.OnlyOnFaulted);
            Task.WhenAny(connect, Task.Delay(timeoutMs)).ContinueWith(w =>
            {
                long ms = watch.ElapsedMilliseconds;
                if (w.Result != connect) { Finish("filtered", ""); }
                else if (connect.Status == TaskStatus.RanToCompletion) { elapsed = ms; Finish("open", ""); }
                else
                {
                    SocketException se = FindSocketError(connect.Exception);
                    if (se == null) { Finish("error", Innermost(connect.Exception)); }
                    else if (se.SocketErrorCode == SocketError.ConnectionRefused) { Finish("closed", ""); }
                    else if (se.SocketErrorCode == SocketError.TimedOut) { Finish("filtered", ""); }
                    else if (se.SocketErrorCode == SocketError.HostUnreachable || se.SocketErrorCode == SocketError.NetworkUnreachable) { Finish("unreachable", se.Message); }
                    else { Finish("error", se.Message); }
                }
                CloseClient();
            });
        }

        public void Cancel()
        {
            Finish("cancelled", "");
            CloseClient();
        }

        private void CloseClient()
        {
            try { if (client != null) { client.Close(); } } catch { }
        }

        private void Finish(string newState, string newDetail)
        {
            lock (sync)
            {
                if (done) { return; }
                state = newState;
                detail = newDetail ?? "";
                done = true;
            }
        }

        private static SocketException FindSocketError(Exception ex)
        {
            while (ex != null)
            {
                SocketException se = ex as SocketException;
                if (se != null) { return se; }
                ex = ex.InnerException;
            }
            return null;
        }

        private static string Innermost(Exception ex)
        {
            if (ex == null) { return "abgebrochen"; }
            while (ex.InnerException != null) { ex = ex.InnerException; }
            return ex.Message;
        }
    }
}
'@
#endregion

#region Grundinitialisierung
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
if (-not ('VerIt.Native' -as [type])) {
    # Einmal kompilieren und zwischenspeichern: spart bei jedem weiteren Start 1-2 Sekunden.
    $refs = @('System.Windows.Forms', 'System.Drawing')
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        $hash = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:CSharpSource))) -replace '-', '').Substring(0, 12)
        $sha.Dispose()
        $binDir = Join-Path $env:LOCALAPPDATA 'VER-IT\TrayTool\bin'
        $dll = Join-Path $binDir ('VerIt.TrayTool.{0}.dll' -f $hash)
        if (-not (Test-Path -LiteralPath $dll)) {
            if (-not (Test-Path -LiteralPath $binDir)) { [void](New-Item -ItemType Directory -Path $binDir -Force) }
            Get-ChildItem -LiteralPath $binDir -Filter 'VerIt.TrayTool.*.dll' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            Add-Type -TypeDefinition $script:CSharpSource -ReferencedAssemblies $refs -Language CSharp -OutputAssembly $dll -OutputType Library -IgnoreWarnings
        }
        if (-not ('VerIt.Native' -as [type])) { Add-Type -Path $dll }
    } catch {
        # Fallback, z. B. wenn AppLocker das Laden aus %LOCALAPPDATA% verbietet
        if (-not ('VerIt.Native' -as [type])) { Add-Type -TypeDefinition $script:CSharpSource -ReferencedAssemblies $refs -Language CSharp -IgnoreWarnings }
    }
}

try { [void][VerIt.Native]::SetProcessDPIAware() } catch { }
[Windows.Forms.Application]::EnableVisualStyles()
try { [Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }
try { [Windows.Forms.Application]::SetUnhandledExceptionMode([Windows.Forms.UnhandledExceptionMode]::CatchException) } catch { }

# Nur eine Instanz pro Benutzer. Eine zweite Instanz öffnet stattdessen den Schnellstart der laufenden.
$script:Mutex      = [Threading.Mutex]::new($false, 'Local\VER-IT.TrayTool')
$script:ShowSignal = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, 'Local\VER-IT.TrayTool.Show')
$script:ExitSignal = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, 'Local\VER-IT.TrayTool.Exit')
$ownsMutex = $false
try { $ownsMutex = $script:Mutex.WaitOne(0) } catch { $ownsMutex = $true }  # Ausnahme = verwaister Mutex nach Absturz
if (-not $ownsMutex) {
    try { [void][VerIt.Native]::AllowSetForegroundWindow(-1) } catch { }
    [void]$script:ShowSignal.Set()
    return
}

if (-not $Vordergrund) {
    $consoleWindow = [VerIt.Native]::GetConsoleWindow()
    if ($consoleWindow -ne [IntPtr]::Zero) { [void][VerIt.Native]::ShowWindow($consoleWindow, 0) }
}

$dpiProbe = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$script:Scale = [double]$dpiProbe.DpiX / 96.0
$dpiProbe.Dispose()

function Px([double]$Value) { [int][Math]::Round($Value * $script:Scale) }

$script:Theme = @{
    Bg       = [Drawing.Color]::FromArgb(14, 15, 18)
    Surface  = [Drawing.Color]::FromArgb(23, 24, 29)
    Surface2 = [Drawing.Color]::FromArgb(32, 34, 41)
    Hover    = [Drawing.Color]::FromArgb(40, 42, 50)
    Border   = [Drawing.Color]::FromArgb(48, 51, 60)
    Text     = [Drawing.Color]::FromArgb(234, 235, 239)
    Muted    = [Drawing.Color]::FromArgb(140, 145, 156)
    Accent   = [Drawing.Color]::FromArgb(255, 46, 76)
    AccentHi = [Drawing.Color]::FromArgb(255, 86, 110)
    AccentLo = [Drawing.Color]::FromArgb(214, 30, 58)
    Ok       = [Drawing.Color]::FromArgb(46, 212, 122)
    Warn     = [Drawing.Color]::FromArgb(255, 176, 32)
    Bad      = [Drawing.Color]::FromArgb(255, 99, 99)
}

$script:FontFamilies = @([Drawing.Text.InstalledFontCollection]::new().Families | ForEach-Object { $_.Name })
function Select-Font {
    param([string[]]$Candidates, [string]$Fallback = 'Microsoft Sans Serif')
    foreach ($c in $Candidates) { if ($script:FontFamilies -contains $c) { return $c } }
    return $Fallback
}
$uiFamily    = Select-Font @('Segoe UI')
$semiFamily  = Select-Font @('Segoe UI Semibold', 'Segoe UI')
$monoFamily  = Select-Font @('Cascadia Mono', 'Consolas', 'Lucida Console') 'Courier New'
$script:GlyphFamily = Select-Font @('Segoe Fluent Icons', 'Segoe MDL2 Assets') ''

$script:Fonts = @{
    Base       = [Drawing.Font]::new($uiFamily, [single]9.5)
    Small      = [Drawing.Font]::new($uiFamily, [single]8.5)
    Bold       = [Drawing.Font]::new($semiFamily, [single]9.5)
    Title      = [Drawing.Font]::new($semiFamily, [single]13)
    Item       = [Drawing.Font]::new($uiFamily, [single]10.5)
    Big        = [Drawing.Font]::new($uiFamily, [single]14)
    Mono       = [Drawing.Font]::new($monoFamily, [single]9.5)
    MonoBig    = [Drawing.Font]::new($monoFamily, [single]17)
    GlyphUi    = $null
    GlyphToast = $null
}
if ($script:GlyphFamily) {
    $script:Fonts.GlyphUi    = [Drawing.Font]::new($script:GlyphFamily, [single]12)
    $script:Fonts.GlyphToast = [Drawing.Font]::new($script:GlyphFamily, [single]15)
}

$script:App = @{
    LastForeground = [IntPtr]::Zero
    HotkeyById     = @{}
    HotkeyText     = @{}
    HotkeyStatus   = @{}
    HotkeyFehler   = @()
    GlyphCache     = @{}
    Pending        = [Collections.Generic.List[object]]::new()
    PubIp          = ''
    PubIpAt        = [DateTime]::MinValue
    ConfigStamp    = [DateTime]::MinValue
    ConfigError    = ''
    FirstRun       = $false
    ClipSecret     = $null
    IpWin          = $null
    IpRows         = $null
    IpPubLabel     = $null
    PwWin          = $null
    InfoWin        = $null
    WatchTicks     = 0
    Stopping       = $false
}

$script:ConfigPath = $ConfigPath
$script:DataDir    = Split-Path -Parent $ConfigPath
$script:StatePath  = Join-Path $script:DataDir 'state.json'
$script:LogDir     = Join-Path $env:LOCALAPPDATA 'VER-IT\TrayTool'
$script:LogPath    = Join-Path $script:LogDir 'traytool.log'
$script:RunKey     = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$script:RunName    = 'VER-IT Tray-Tool'
#endregion

#region Standardkonfiguration
$script:DefaultConfigJson = @'
{
  "Techniker": "Maximilian Verbaast",
  "Firma": "VER-IT",
  "AutoEinfuegen": true,
  "Editor": "notepad.exe",
  "OeffentlicheIpUrl": "https://api.ipify.org",

  "Hotkeys": {
    "Schnellstart":  "Strg+Alt+Leertaste",
    "IpInfo":        "Strg+Alt+I",
    "Passwort":      "Strg+Alt+P",
    "Ping":          "Strg+Alt+N",
    "Portcheck":     "Strg+Alt+O",
    "Textbausteine": "Strg+Alt+T",
    "Kunden":        "Strg+Alt+K"
  },

  "Passwort": {
    "Standardprofil": "Stark",
    "TastaturSicher": true,
    "MerkbarWoerter": 3,
    "ZwischenablageLeerenNachSekunden": 60,
    "NichtImZwischenablageVerlauf": true,
    "ImHinweisAnzeigen": false
  },

  "Ping":      { "TimeoutMs": 2000, "IntervallMs": 1000, "Dauerping": true, "Anzahl": 4 },
  "Portcheck": { "TimeoutMs": 1500, "Parallel": 64 },

  "PortVorlagen": [
    { "Name": "Standard (Web, SMB, RDP)", "Ports": "80,443,445,3389" },
    { "Name": "Web",                      "Ports": "80,443,8080,8443" },
    { "Name": "Fernwartung",              "Ports": "22,3389,5985,5986" },
    { "Name": "Mail / Exchange",          "Ports": "25,110,143,443,465,587,993,995" },
    { "Name": "Domaenencontroller",       "Ports": "53,88,135,389,445,464,636,3268,3269" },
    { "Name": "3CX",                      "Ports": "443,5001,5060,5061,5090" },
    { "Name": "SonicWall",                "Ports": "443,4433,8443" },
    { "Name": "Veeam",                    "Ports": "6160,6162,9392,9419" },
    { "Name": "Datenbanken",              "Ports": "1433,3306,5432" }
  ],

  "Textbausteine": [
    { "Kategorie": "Ticket", "Name": "Eingangsbestätigung",
      "Text": "Hallo {?Name},\n\nvielen Dank für Ihre Meldung. Ich habe Ihr Anliegen unter Ticket {?Ticketnummer} übernommen und melde mich zeitnah bei Ihnen.\n\nViele Grüße\n{TECHNIKER}\n{FIRMA}" },
    { "Kategorie": "Ticket", "Name": "Rückruf - nicht erreicht",
      "Text": "{DATUM} {ZEIT}: Rückrufversuch bei {?Ansprechpartner}, nicht erreicht. Erneuter Versuch folgt. ({TECHNIKER})" },
    { "Kategorie": "Ticket", "Name": "Warte auf Rückmeldung",
      "Text": "Hallo {?Name},\n\num Ihr Anliegen weiter bearbeiten zu können, benötige ich noch folgende Information:\n\n- \n\nSobald ich Ihre Rückmeldung habe, geht es direkt weiter.\n\nViele Grüße\n{TECHNIKER}" },
    { "Kategorie": "Ticket", "Name": "Lösung / Abschluss",
      "Text": "Hallo {?Name},\n\ndas gemeldete Problem ist behoben. Sollte es erneut auftreten, antworten Sie einfach auf diese Nachricht, dann wird das Ticket wieder geöffnet.\n\nViele Grüße\n{TECHNIKER}" },
    { "Kategorie": "Doku", "Name": "Lösungsdoku",
      "Text": "Ursache: \nLösung: \nMit Anwender geprüft: ja / nein\nZeitaufwand: \n({DATUM}, {TECHNIKER})" },
    { "Kategorie": "Doku", "Name": "Remote-Sitzung",
      "Text": "{DATUM} {ZEIT}: Remote-Sitzung mit {?Ansprechpartner} durchgeführt. Techniker: {TECHNIKER}" },
    { "Kategorie": "Doku", "Name": "Weitergabe an Hersteller",
      "Text": "{DATUM}: Fall an {?Hersteller} übergeben, Hersteller-Ticket {?Hersteller-Ticketnummer}. Warte auf Rückmeldung." },
    { "Kategorie": "Konto", "Name": "Kennwort zurückgesetzt",
      "Text": "Hallo {?Name},\n\nIhr Kennwort wurde zurückgesetzt. Das neue Kennwort erhalten Sie separat. Bitte ändern Sie es bei der nächsten Anmeldung.\n\nViele Grüße\n{TECHNIKER}" },
    { "Kategorie": "Konto", "Name": "MFA einrichten (M365)",
      "Text": "Hallo {?Name},\n\nbitte richten Sie die Mehrstufige Authentifizierung ein: https://aka.ms/mfasetup aufrufen, mit Ihrem Firmenkonto anmelden und den Schritten für die Microsoft Authenticator App folgen.\n\nBei Fragen melden Sie sich gern.\n\nViele Grüße\n{TECHNIKER}" },
    { "Kategorie": "Intern", "Name": "Meine Systemdaten",
      "Text": "Rechner: {RECHNER}  Benutzer: {DOMAENE}\\{BENUTZER}  IP: {IP}" }
  ],

  "Kunden": [
    {
      "Name": "Musterfirma GmbH",
      "Kuerzel": "MUS",
      "Aktionen": [
        { "Name": "RDP Terminalserver",  "Typ": "rdp",       "Ziel": "ts01.musterfirma.local" },
        { "Name": "RDP DC (Admin)",      "Typ": "rdp",       "Ziel": "dc01.musterfirma.local", "Admin": true },
        { "Name": "SonicWall",           "Typ": "url",       "Ziel": "https://203.0.113.10:4433" },
        { "Name": "3CX Verwaltung",      "Typ": "url",       "Ziel": "https://pbx.musterfirma.example:5001" },
        { "Name": "Kundenablage",        "Typ": "pfad",      "Ziel": "\\\\nas01\\Kunden\\Musterfirma" },
        { "Name": "Ping Firewall",       "Typ": "ping",      "Ziel": "203.0.113.10" },
        { "Name": "Ports Firewall",      "Typ": "portcheck", "Ziel": "203.0.113.10", "Ports": "443,4433" },
        { "Name": "Ansprechpartner",     "Typ": "text",      "Ziel": "Frau Beispiel, Tel. 0800 1234567, it@musterfirma.example" }
      ]
    },
    {
      "Name": "Beispiel Steuerberatung",
      "Kuerzel": "BSP",
      "Aktionen": [
        { "Name": "RDP Server",          "Typ": "rdp",       "Ziel": "198.51.100.20:3390" },
        { "Name": "Backup-Server",       "Typ": "rdp",       "Ziel": "backup01.bsp.local" },
        { "Name": "Ports Veeam",         "Typ": "portcheck", "Ziel": "backup01.bsp.local", "Ports": "6160,6162,9392" },
        { "Name": "Ping Gateway",        "Typ": "ping",      "Ziel": "198.51.100.1" },
        { "Name": "M365 Admin Center",   "Typ": "url",       "Ziel": "https://admin.microsoft.com" },
        { "Name": "Fernwartung",         "Typ": "programm",  "Ziel": "C:\\Program Files\\TeamViewer\\TeamViewer.exe", "Argumente": "" }
      ]
    }
  ]
}
'@
#endregion

#region Stammdaten (Passwortprofile, Wörter, Buchstabiertafel, Ports, Hotkeys)
$script:PwProfile = [ordered]@{
    Stark     = @{ Name = 'Stark';          Modus = 'Zeichen'; Laenge = 16; Gross = $true; Klein = $true; Ziffern = $true; Sonder = $true }
    SehrStark = @{ Name = 'Sehr stark';     Modus = 'Zeichen'; Laenge = 24; Gross = $true; Klein = $true; Ziffern = $true; Sonder = $true }
    Merkbar   = @{ Name = 'Merkbar';        Modus = 'Woerter'; Laenge = 0 }
    WLAN      = @{ Name = 'WLAN-Schlüssel'; Modus = 'Zeichen'; Laenge = 20; Gross = $true; Klein = $true; Ziffern = $true; Sonder = $false }
    PIN       = @{ Name = 'PIN';            Modus = 'PIN';     Laenge = 6 }
}

# Deutsche Wörter ohne Umlaute, ß, y und z: lassen sich auf QWERTZ und QWERTY gleich tippen.
$script:WordList = @(
    'Adler', 'Ahorn', 'Algen', 'Amsel', 'Anker', 'Apfel', 'Arche', 'Atlas', 'Bach', 'Bambus',
    'Banane', 'Berg', 'Biber', 'Biene', 'Birke', 'Birne', 'Blatt', 'Blume', 'Boden', 'Boot',
    'Brief', 'Brunnen', 'Buch', 'Burg', 'Butter', 'Dach', 'Dachs', 'Dampf', 'Decke', 'Delfin',
    'Donner', 'Dorf', 'Drache', 'Echo', 'Eiche', 'Eimer', 'Eisen', 'Engel', 'Ente', 'Erde',
    'Eule', 'Fackel', 'Falke', 'Farbe', 'Fass', 'Feder', 'Feld', 'Fels', 'Fenster', 'Feuer',
    'Fisch', 'Flagge', 'Flamme', 'Fluss', 'Fohlen', 'Forelle', 'Frosch', 'Fuchs', 'Gabel', 'Gans',
    'Garten', 'Gipfel', 'Glocke', 'Gold', 'Granit', 'Gras', 'Habicht', 'Hafen', 'Hagel', 'Hammer',
    'Hand', 'Hase', 'Haus', 'Hecht', 'Hering', 'Himmel', 'Hirsch', 'Honig', 'Hummel', 'Hund',
    'Igel', 'Insel', 'Jacke', 'Jade', 'Kaffee', 'Kakao', 'Kamel', 'Kamin', 'Kanal', 'Kante',
    'Karte', 'Kater', 'Keks', 'Kiefer', 'Kirsche', 'Kiste', 'Kiwi', 'Klee', 'Knopf', 'Koala',
    'Koffer', 'Komet', 'Koralle', 'Korb', 'Krabbe', 'Kran', 'Kranich', 'Krebs', 'Kristall', 'Krone',
    'Kuchen', 'Kugel', 'Kupfer', 'Lachs', 'Lampe', 'Land', 'Laterne', 'Leiter', 'Lerche', 'Libelle',
    'Licht', 'Lilie', 'Luchs', 'Magnet', 'Mango', 'Mantel', 'Marmor', 'Meer', 'Meise', 'Melone',
    'Mond', 'Morgen', 'Motte', 'Muschel', 'Nadel', 'Nebel', 'Nest', 'Nudel', 'Ofen', 'Olive',
    'Opal', 'Orange', 'Otter', 'Palme', 'Panther', 'Papier', 'Perle', 'Pfeffer', 'Pferd', 'Pinguin',
    'Pinsel', 'Planet', 'Quelle', 'Rabe', 'Radio', 'Rakete', 'Raupe', 'Regen', 'Ring', 'Ritter',
    'Robbe', 'Rose', 'Rubin', 'Sand', 'Saphir', 'Sattel', 'Schaf', 'Schal', 'Schiff', 'Schild',
    'Schnee', 'Segel', 'Silber', 'Socke', 'Sonne', 'Specht', 'Spiegel', 'Spinne', 'Stein', 'Stern',
    'Storch', 'Strand', 'Sturm', 'Tafel', 'Tanne', 'Taube', 'Teller', 'Tiger', 'Tinte', 'Tisch',
    'Tomate', 'Tulpe', 'Turm', 'Ufer', 'Uhr', 'Vanille', 'Vogel', 'Vulkan', 'Wagen', 'Wal',
    'Wald', 'Wasser', 'Welle', 'Wiese', 'Wind', 'Winter', 'Wolf', 'Wolke', 'Wurm', 'Anemone',
    'Ameise', 'Bohne', 'Dattel', 'Erbse', 'Feige', 'Hafer', 'Hopfen', 'Ingwer', 'Kerbel', 'Linse',
    'Mohn', 'Nelke', 'Pilger', 'Rettich', 'Salbei', 'Senf', 'Teich', 'Ulme', 'Weide', 'Wachs'
)

$script:SpellLetters = @{
    a = 'Anton'; b = 'Berta'; c = 'Cäsar'; d = 'Dora'; e = 'Emil'; f = 'Friedrich'; g = 'Gustav'
    h = 'Heinrich'; i = 'Ida'; j = 'Julius'; k = 'Kaufmann'; l = 'Ludwig'; m = 'Martha'; n = 'Nordpol'
    o = 'Otto'; p = 'Paula'; q = 'Quelle'; r = 'Richard'; s = 'Samuel'; t = 'Theodor'; u = 'Ulrich'
    v = 'Viktor'; w = 'Wilhelm'; x = 'Xanthippe'; y = 'Ypsilon'; z = 'Zacharias'
}
$script:SpellSymbols = @{
    '!' = 'Ausrufezeichen'; '$' = 'Dollar'; '%' = 'Prozent'; '&' = 'Und-Zeichen'; '*' = 'Stern'
    '+' = 'Plus'; '-' = 'Bindestrich'; '=' = 'Gleichheitszeichen'; '?' = 'Fragezeichen'; '@' = 'At-Zeichen'
    '#' = 'Raute'; '_' = 'Unterstrich'; '.' = 'Punkt'; ',' = 'Komma'
}

$script:PortNames = @{
    20 = 'FTP-Daten'; 21 = 'FTP'; 22 = 'SSH'; 23 = 'Telnet'; 25 = 'SMTP'; 53 = 'DNS'; 80 = 'HTTP'
    88 = 'Kerberos'; 110 = 'POP3'; 135 = 'RPC'; 139 = 'NetBIOS'; 143 = 'IMAP'; 389 = 'LDAP'
    443 = 'HTTPS'; 445 = 'SMB'; 464 = 'Kerberos-Kennwort'; 465 = 'SMTPS'; 587 = 'SMTP-Submission'
    636 = 'LDAPS'; 993 = 'IMAPS'; 995 = 'POP3S'; 1433 = 'MS SQL'; 1723 = 'PPTP'
    3268 = 'Globaler Katalog'; 3269 = 'Globaler Katalog SSL'; 3306 = 'MySQL'; 3389 = 'RDP'
    4433 = 'SonicWall SSL-VPN'; 5001 = '3CX Web'; 5060 = 'SIP'; 5061 = 'SIP-TLS'; 5090 = '3CX-Tunnel'
    5432 = 'PostgreSQL'; 5985 = 'WinRM'; 5986 = 'WinRM HTTPS'; 6160 = 'Veeam Installer'
    6162 = 'Veeam Data Mover'; 8080 = 'HTTP-Alt'; 8443 = 'HTTPS-Alt'; 9392 = 'Veeam B&R'; 9419 = 'Veeam REST-API'
}
$script:PortAliases = @{
    ftp = 21; ssh = 22; telnet = 23; smtp = 25; dns = 53; http = 80; kerberos = 88; pop3 = 110; rpc = 135
    imap = 143; ldap = 389; https = 443; smb = 445; smtps = 465; submission = 587; ldaps = 636; imaps = 993
    pop3s = 995; sql = 1433; mssql = 1433; mysql = 3306; rdp = 3389; sslvpn = 4433; sip = 5060
    winrm = 5985; postgres = 5432; veeam = 9392
}
$script:PortStateText = @{
    open = 'offen'; closed = 'geschlossen'; filtered = 'gefiltert'; unreachable = 'nicht erreichbar'
    error = 'Fehler'; cancelled = 'abgebrochen'; pending = 'wartet'
}

$script:PaletteModes = @('Alle', 'Kunden', 'Text', 'Tools')

$script:HotkeyActions = [ordered]@{
    Schnellstart  = @{ Default = 'Strg+Alt+Leertaste'; Label = 'Schnellstart';      Run = { Show-Palette -Mode 'Alle' -FromHotkey } }
    IpInfo        = @{ Default = 'Strg+Alt+I';         Label = 'IP-Info';           Run = { Show-IpInfo -Toggle } }
    Passwort      = @{ Default = 'Strg+Alt+P';         Label = 'Passwort kopieren'; Run = { Copy-NewPassword } }
    Ping          = @{ Default = 'Strg+Alt+N';         Label = 'Ping';              Run = { Show-PingWindow -FromClipboard } }
    Portcheck     = @{ Default = 'Strg+Alt+O';         Label = 'Portcheck';         Run = { Show-PortWindow -FromClipboard } }
    Textbausteine = @{ Default = 'Strg+Alt+T';         Label = 'Textbausteine';     Run = { Show-Palette -Mode 'Text' -FromHotkey } }
    Kunden        = @{ Default = 'Strg+Alt+K';         Label = 'Kunden';            Run = { Show-Palette -Mode 'Kunden' -FromHotkey } }
}
#endregion

#region Protokoll, Fehlerbehandlung, Konfiguration, Zustand
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) { [void](New-Item -ItemType Directory -Path $script:LogDir -Force) }
        $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Message
        [IO.File]::AppendAllText($script:LogPath, $line + [Environment]::NewLine, [Text.Encoding]::UTF8)
        if ($Vordergrund) { Write-Host $line }
    } catch { }
}

function Invoke-Guarded {
    param([scriptblock]$Body, [string]$What = 'Aktion')
    try {
        $ErrorActionPreference = 'Stop'
        & $Body
    } catch {
        $msg = $_.Exception.Message
        Write-Log ('{0}: {1} | {2}' -f $What, $msg, $_.ScriptStackTrace) 'ERROR'
        Show-Toast -Title ('{0} fehlgeschlagen' -f $What) -Message $msg -Kind Error -Ms 5000
    }
}

function Get-Cfg {
    param([string]$Path, $Default = $null)
    $node = $script:Cfg
    foreach ($part in $Path.Split('.')) {
        if ($null -eq $node) { return $Default }
        $prop = $node.PSObject.Properties[$part]
        if ($null -eq $prop) { return $Default }
        $node = $prop.Value
    }
    if ($null -eq $node) { return $Default }
    return $node
}

function Import-Config {
    param([switch]$Initial)
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { [void](New-Item -ItemType Directory -Path $script:DataDir -Force) }
        if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
            [IO.File]::WriteAllText($script:ConfigPath, $script:DefaultConfigJson, [Text.UTF8Encoding]::new($true))
            $script:App.FirstRun = $true
            Write-Log ('Standardkonfiguration angelegt: {0}' -f $script:ConfigPath)
        }
        $raw = [IO.File]::ReadAllText($script:ConfigPath)
        $script:Cfg = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        $script:App.ConfigStamp = [IO.File]::GetLastWriteTimeUtc($script:ConfigPath)
        $script:App.ConfigError = ''
        return $true
    } catch {
        $msg = $_.Exception.Message
        Write-Log ('Konfiguration fehlerhaft: {0}' -f $msg) 'ERROR'
        try { $script:App.ConfigStamp = [IO.File]::GetLastWriteTimeUtc($script:ConfigPath) } catch { }
        if ($Initial -or $null -eq $script:Cfg) { $script:Cfg = ConvertFrom-Json -InputObject $script:DefaultConfigJson }
        $script:App.ConfigError = $msg
        return $false
    }
}

function Import-State {
    $script:State = @{ PingVerlauf = @(); PortVerlauf = @(); Nutzung = @{} }
    if (-not (Test-Path -LiteralPath $script:StatePath)) { return }
    try {
        $o = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($script:StatePath))
        if ($o.PingVerlauf) { $script:State.PingVerlauf = @($o.PingVerlauf) }
        if ($o.PortVerlauf) { $script:State.PortVerlauf = @($o.PortVerlauf) }
        if ($o.Nutzung) { foreach ($p in $o.Nutzung.PSObject.Properties) { $script:State.Nutzung[$p.Name] = [int]$p.Value } }
    } catch {
        Write-Log ('Zustandsdatei nicht lesbar: {0}' -f $_.Exception.Message) 'WARN'
    }
}

function Save-State {
    try {
        if (-not (Test-Path -LiteralPath $script:DataDir)) { [void](New-Item -ItemType Directory -Path $script:DataDir -Force) }
        $obj = [pscustomobject]@{
            PingVerlauf = @($script:State.PingVerlauf)
            PortVerlauf = @($script:State.PortVerlauf)
            Nutzung     = $script:State.Nutzung
        }
        [IO.File]::WriteAllText($script:StatePath, (ConvertTo-Json -InputObject $obj -Depth 4), [Text.UTF8Encoding]::new($false))
    } catch { }
}

function Add-History {
    param([string]$Key, [string]$Value)
    if (-not $Value) { return }
    $rest = @($script:State[$Key] | Where-Object { $_ -and $_ -ne $Value })
    $script:State[$Key] = @(@($Value) + $rest | Select-Object -First 15)
    Save-State
}
#endregion

#region Zwischenablage und Hinweise (Toast)
function Set-ClipboardText {
    param([string]$Text, [switch]$Secret)
    if ($null -eq $Text) { $Text = '' }
    $data = [Windows.Forms.DataObject]::new()
    $data.SetData([Windows.Forms.DataFormats]::UnicodeText, $true, $Text)
    if ($Secret -and [bool](Get-Cfg 'Passwort.NichtImZwischenablageVerlauf' $true)) {
        # Passwörter nicht im Windows-Zwischenablageverlauf (Win+V) und nicht in der Cloud-Synchronisierung ablegen
        foreach ($fmt in @('ExcludeClipboardContentFromMonitorProcessing', 'CanIncludeInClipboardHistory', 'CanUploadToCloudClipboard')) {
            $data.SetData($fmt, [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
        }
    }
    [Windows.Forms.Clipboard]::SetDataObject($data, $true, 10, 60)
}

function Get-ClipboardText {
    try { if ([Windows.Forms.Clipboard]::ContainsText()) { return [Windows.Forms.Clipboard]::GetText() } } catch { }
    return ''
}

function Start-ClipboardClear {
    param([string]$Secret)
    $secs = [int](Get-Cfg 'Passwort.ZwischenablageLeerenNachSekunden' 60)
    if ($secs -le 0) { return }
    $script:App.ClipSecret = $Secret
    $script:App.ClipTimer.Stop()
    $script:App.ClipTimer.Interval = $secs * 1000
    $script:App.ClipTimer.Start()
}

function Clear-SecretClipboard {
    param([switch]$Quiet)
    $script:App.ClipTimer.Stop()
    $secret = $script:App.ClipSecret
    $script:App.ClipSecret = $null
    if (-not $secret) { return }
    if ((Get-ClipboardText) -ceq $secret) {
        try { [Windows.Forms.Clipboard]::Clear() } catch { }
        if (-not $Quiet) { Show-Toast -Title 'Zwischenablage geleert' -Message 'Das kopierte Passwort wurde entfernt.' -Kind Info -Ms 2000 }
    }
}

function Get-Preview {
    param([string]$Text, [int]$Max = 90)
    $t = ($Text -replace '\s+', ' ').Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max - 1) + '…' }
    return $t
}

function Initialize-Toast {
    $theme = $script:Theme
    $form = [VerIt.ToastForm]::new()
    $form.BackColor = $theme.Border
    $form.Padding = [Windows.Forms.Padding]::new(1)
    $form.Size = [Drawing.Size]::new((Px 360), (Px 64))
    $form.Font = $script:Fonts.Base
    $form.add_HandleCreated({ param($s, $e) [VerIt.Native]::RoundCorners($s.Handle) })

    $inner = [Windows.Forms.Panel]::new()
    $inner.Dock = 'Fill'
    $inner.BackColor = $theme.Surface

    $stripe = [Windows.Forms.Panel]::new()
    $stripe.Dock = 'Left'
    $stripe.Width = Px 4
    $stripe.BackColor = $theme.Accent

    $glyph = [Windows.Forms.Label]::new()
    $glyph.Dock = 'Left'
    $glyph.Width = Px 44
    $glyph.TextAlign = 'MiddleCenter'
    $glyph.ForeColor = $theme.Accent
    if ($script:Fonts.GlyphToast) { $glyph.Font = $script:Fonts.GlyphToast } else { $glyph.Font = $script:Fonts.Title }

    $textPanel = [Windows.Forms.Panel]::new()
    $textPanel.Dock = 'Fill'
    $textPanel.Padding = [Windows.Forms.Padding]::new(0, (Px 10), (Px 14), (Px 10))

    $title = [Windows.Forms.Label]::new()
    $title.Dock = 'Top'
    $title.AutoEllipsis = $true
    $title.Font = $script:Fonts.Bold
    $title.ForeColor = $theme.Text

    $msg = [Windows.Forms.Label]::new()
    $msg.Dock = 'Fill'
    $msg.AutoEllipsis = $true
    $msg.Font = $script:Fonts.Small
    $msg.ForeColor = $theme.Muted

    $textPanel.Controls.Add($msg)
    $textPanel.Controls.Add($title)
    $inner.Controls.Add($textPanel)
    $inner.Controls.Add($glyph)
    $inner.Controls.Add($stripe)
    $form.Controls.Add($inner)

    $timer = [Windows.Forms.Timer]::new()
    $timer.add_Tick({ param($s, $e) $s.Stop(); $script:Toast.Form.Hide() })
    $hide = { param($s, $e) $script:Toast.Timer.Stop(); $script:Toast.Form.Hide() }
    foreach ($c in @($form, $inner, $glyph, $textPanel, $title, $msg)) { $c.add_Click($hide) }

    $script:Toast = @{ Form = $form; Glyph = $glyph; Title = $title; Msg = $msg; Stripe = $stripe; Timer = $timer }
}

function Show-Toast {
    param([string]$Title, [string]$Message = '', [string]$Kind = 'Info', [int]$Ms = 2600)
    if (-not $script:Toast) { return }
    try {
        $theme = $script:Theme
        $t = $script:Toast
        switch ($Kind) {
            'Ok'    { $color = $theme.Ok;     $code = 0xE73E; $fallback = '✓' }
            'Warn'  { $color = $theme.Warn;   $code = 0xE7BA; $fallback = '!' }
            'Error' { $color = $theme.Bad;    $code = 0xE783; $fallback = '×' }
            default { $color = $theme.Accent; $code = 0xE946; $fallback = 'i' }
        }
        $t.Stripe.BackColor = $color
        $t.Glyph.ForeColor = $color
        if ($script:Fonts.GlyphToast) { $t.Glyph.Text = [string][char]$code } else { $t.Glyph.Text = $fallback }
        $t.Title.Text = $Title
        $t.Msg.Text = $Message

        $width = Px 360
        $textWidth = $width - (Px 4) - (Px 44) - (Px 16)
        $titleH = [Windows.Forms.TextRenderer]::MeasureText('Ag', $script:Fonts.Bold).Height
        $msgH = 0
        if ($Message) {
            $measured = [Windows.Forms.TextRenderer]::MeasureText($Message, $script:Fonts.Small, [Drawing.Size]::new($textWidth, 0), [Windows.Forms.TextFormatFlags]::WordBreak)
            $msgH = [Math]::Min($measured.Height, (Px 96))
        }
        $t.Title.Height = $titleH + (Px 2)
        $height = (Px 22) + $titleH + (Px 2) + $msgH
        if ($height -lt (Px 50)) { $height = Px 50 }
        $t.Form.Size = [Drawing.Size]::new($width, $height)

        $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $t.Form.Location = [Drawing.Point]::new($wa.Right - $width - (Px 16), $wa.Bottom - $height - (Px 16))
        $t.Timer.Stop()
        $t.Timer.Interval = [Math]::Max(800, $Ms)
        if (-not $t.Form.Visible) { $t.Form.Show() } else { $t.Form.Refresh() }
        $t.Timer.Start()
    } catch {
        Write-Log ('Hinweis konnte nicht angezeigt werden: {0}' -f $_.Exception.Message) 'WARN'
    }
}
#endregion

#region Grafik: Markensymbol und Menü-Icons
function New-BrandBitmap {
    param([int]$Size)
    $bmp = [Drawing.Bitmap]::new($Size, $Size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.Clear([Drawing.Color]::Transparent)
        $s = [single]$Size
        $rect = [Drawing.RectangleF]::new([single]0.5, [single]0.5, $s - 1, $s - 1)
        $path = [VerIt.Gfx]::Rounded($rect, [single]($s * 0.24))
        $bg = [Drawing.Drawing2D.LinearGradientBrush]::new($rect, [Drawing.Color]::FromArgb(36, 38, 46), [Drawing.Color]::FromArgb(10, 11, 14), [single]90)
        $g.FillPath($bg, $path)
        $bg.Dispose()
        if ($Size -ge 24) {
            $edge = [Drawing.Pen]::new([Drawing.Color]::FromArgb(90, 255, 46, 76), [single]1)
            $g.DrawPath($edge, $path)
            $edge.Dispose()
        }
        $pen = [Drawing.Pen]::new([Drawing.Color]::FromArgb(255, 46, 76), [single]([Math]::Max(1.7, $s * 0.15)))
        $pen.StartCap = [Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [Drawing.Drawing2D.LineCap]::Round
        $pen.LineJoin = [Drawing.Drawing2D.LineJoin]::Round
        $points = [Drawing.PointF[]]@(
            [Drawing.PointF]::new([single]($s * 0.27), [single]($s * 0.29)),
            [Drawing.PointF]::new([single]($s * 0.50), [single]($s * 0.73)),
            [Drawing.PointF]::new([single]($s * 0.73), [single]($s * 0.29))
        )
        $g.DrawLines($pen, $points)
        $pen.Dispose()
        $path.Dispose()
    } finally {
        $g.Dispose()
    }
    return $bmp
}

function Get-GlyphImage {
    param([int]$Code)
    if (-not $script:GlyphFamily -or $Code -le 0) { return $null }
    $key = [string]$Code
    if ($script:App.GlyphCache.ContainsKey($key)) { return $script:App.GlyphCache[$key] }
    $size = Px 16
    $bmp = [Drawing.Bitmap]::new($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    try {
        $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear([Drawing.Color]::Transparent)
        $font = [Drawing.Font]::new($script:GlyphFamily, [single](Px 13), [Drawing.GraphicsUnit]::Pixel)
        $format = [Drawing.StringFormat]::new()
        $format.Alignment = [Drawing.StringAlignment]::Center
        $format.LineAlignment = [Drawing.StringAlignment]::Center
        $brush = [Drawing.SolidBrush]::new($script:Theme.Accent)
        $g.DrawString([string][char]$Code, $font, $brush, [Drawing.RectangleF]::new(0, 0, $size, $size), $format)
        $brush.Dispose(); $format.Dispose(); $font.Dispose()
    } finally {
        $g.Dispose()
    }
    $script:App.GlyphCache[$key] = $bmp
    return $bmp
}

function Initialize-Icons {
    $small = [Math]::Max(16, [Windows.Forms.SystemInformation]::SmallIconSize.Width)
    $icoPath = Join-Path $script:ScriptDir 'VER-IT-TrayTool.ico'
    $script:TrayIconObj = $null
    $script:FormIcon = $null
    if (Test-Path -LiteralPath $icoPath) {
        try {
            $script:TrayIconObj = [Drawing.Icon]::new($icoPath, $small, $small)
            $script:FormIcon = [Drawing.Icon]::new($icoPath)
        } catch { $script:TrayIconObj = $null }
    }
    if (-not $script:TrayIconObj) {
        $script:TrayIconObj = [Drawing.Icon]::FromHandle((New-BrandBitmap $small).GetHicon())
        $script:FormIcon = [Drawing.Icon]::FromHandle((New-BrandBitmap 48).GetHicon())
    }
}
#endregion

#region Netzwerk
function Get-NetSnapshot {
    $result = [Collections.Generic.List[object]]::new()
    $inet = [Net.Sockets.AddressFamily]::InterNetwork
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        try {
            if ($nic.OperationalStatus -ne [Net.NetworkInformation.OperationalStatus]::Up) { continue }
            $type = $nic.NetworkInterfaceType
            if ($type -eq [Net.NetworkInformation.NetworkInterfaceType]::Loopback -or $type -eq [Net.NetworkInformation.NetworkInterfaceType]::Tunnel) { continue }
            $props = $nic.GetIPProperties()
            $v4 = @($props.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq $inet })
            if ($v4.Count -eq 0) { continue }
            $addresses = @(foreach ($u in $v4) {
                $prefix = 0
                try { $prefix = [int]$u.PrefixLength } catch { }
                if ($prefix -gt 0) { '{0}/{1}' -f $u.Address, $prefix } else { $u.Address.ToString() }
            })
            $gateways = @($props.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq $inet -and $_.Address.ToString() -ne '0.0.0.0' } | ForEach-Object { $_.Address.ToString() })
            $dnsServers = @($props.DnsAddresses | Where-Object { $_.AddressFamily -eq $inet } | ForEach-Object { $_.ToString() })
            $dhcp = $null
            try { $dhcp = $props.GetIPv4Properties().IsDhcpEnabled } catch { }
            $mac = (@($nic.GetPhysicalAddress().GetAddressBytes() | ForEach-Object { $_.ToString('X2') })) -join '-'
            $result.Add([pscustomobject]@{
                Name         = $nic.Name
                Beschreibung = $nic.Description
                Adressen     = $addresses
                Ip           = $v4[0].Address.ToString()
                Gateway      = $gateways
                Dns          = $dnsServers
                Mac          = $mac
                Dhcp         = $dhcp
                Suffix       = $props.DnsSuffix
            })
        } catch { }
    }
    return @($result | Sort-Object @{ Expression = { if ($_.Gateway.Count -gt 0) { 0 } else { 1 } } }, Name)
}

function Get-PrimaryIp {
    $snap = @(Get-NetSnapshot)
    if ($snap.Count -gt 0) { return $snap[0].Ip }
    return ''
}

function Copy-PrimaryIp {
    $ip = Get-PrimaryIp
    if (-not $ip) { Show-Toast -Title 'Keine IPv4-Adresse' -Message 'Es ist keine aktive Netzwerkverbindung vorhanden.' -Kind Warn; return }
    Set-ClipboardText -Text $ip
    Show-Toast -Title 'IP kopiert' -Message $ip -Kind Ok
}

function Test-IpLiteral {
    param([string]$Value)
    $parsed = $null
    if ($Value -match '^\d{1,3}(\.\d{1,3}){3}$' -or $Value.Contains(':')) { return [Net.IPAddress]::TryParse($Value, [ref]$parsed) }
    return $false
}

function Test-HostLike {
    param([string]$Value)
    if (-not $Value -or $Value.Length -gt 253) { return $false }
    if (Test-IpLiteral $Value) { return $true }
    return ($Value -match '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,62})(?:\.[A-Za-z0-9-]{1,63})+$')
}

function Get-ClipboardHost {
    $t = (Get-ClipboardText).Trim()
    if (-not $t -or $t.Length -gt 300) { return '' }
    if ($t -match '^https?://([^/:\s]+)') { $t = $Matches[1] }
    if ($t -match '\s') { return '' }
    if (Test-HostLike $t) { return $t }
    return ''
}

function Select-BestAddress {
    param([object[]]$Addresses)
    $v4 = @($Addresses | Where-Object { $_ -and $_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork })
    if ($v4.Count) { return $v4[0] }
    $any = @($Addresses | Where-Object { $_ })
    if ($any.Count) { return $any[0] }
    return $null
}

function Get-TaskError {
    param($Task)
    $ex = $Task.Exception
    if (-not $ex) { if ($Task.IsCompleted) { return 'abgebrochen' } else { return 'Zeitüberschreitung' } }
    while ($ex.InnerException) { $ex = $ex.InnerException }
    return $ex.Message
}

function Wait-Task {
    param($Task, [scriptblock]$Then, $Data = $null, [int]$TimeoutMs = 15000)
    $script:App.Pending.Add(@{ Task = $Task; Then = $Then; Data = $Data; Watch = [Diagnostics.Stopwatch]::StartNew(); Timeout = $TimeoutMs })
    if (-not $script:App.PendingTimer.Enabled) { $script:App.PendingTimer.Start() }
}

function Step-PendingTasks {
    $list = $script:App.Pending
    for ($i = $list.Count - 1; $i -ge 0; $i--) {
        $job = $list[$i]
        if ($job.Task.IsCompleted -or $job.Watch.ElapsedMilliseconds -gt $job.Timeout) {
            $list.RemoveAt($i)
            Invoke-Guarded { & $job.Then $job.Task $job.Data } 'Hintergrundaufgabe'
        }
    }
    if ($list.Count -eq 0) { $script:App.PendingTimer.Stop() }
}

function Request-PublicIp {
    param([scriptblock]$Then)
    if ($script:App.PubIp -and ((Get-Date) - $script:App.PubIpAt).TotalSeconds -lt 120) { & $Then $script:App.PubIp ''; return }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $client = [Net.WebClient]::new()
    $client.Headers.Add('User-Agent', 'VER-IT-TrayTool/1.0')
    $url = [string](Get-Cfg 'OeffentlicheIpUrl' 'https://api.ipify.org')
    $task = $client.DownloadStringTaskAsync($url)
    Wait-Task -Task $task -TimeoutMs 8000 -Data @{ Client = $client; Then = $Then } -Then {
        param($task, $data)
        try { $data.Client.Dispose() } catch { }
        $ip = ''
        $err = ''
        if ($task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) { $ip = ([string]$task.Result).Trim() } else { $err = Get-TaskError $task }
        if ($ip -and $ip -notmatch '^[0-9A-Fa-f:.]{3,45}$') { $err = 'unerwartete Antwort'; $ip = '' }
        if ($ip) { $script:App.PubIp = $ip; $script:App.PubIpAt = Get-Date }
        & $data.Then $ip $err
    }
}

function Copy-PublicIp {
    Show-Toast -Title 'Öffentliche IP wird ermittelt …' -Kind Info -Ms 1500
    Request-PublicIp -Then {
        param($ip, $err)
        if ($ip) { Set-ClipboardText -Text $ip; Show-Toast -Title 'Öffentliche IP kopiert' -Message $ip -Kind Ok }
        else { Show-Toast -Title 'Öffentliche IP nicht ermittelbar' -Message $err -Kind Warn }
    }
}

function Update-TrayTooltip {
    if (-not $script:Tray) { return }
    $ip = Get-PrimaryIp
    $line = 'keine Verbindung'
    if ($ip) { $line = $ip }
    $txt = '{0}{1}{2}  ·  {3}' -f $script:AppName, "`n", $line, $env:COMPUTERNAME
    if ($txt.Length -gt 63) { $txt = $txt.Substring(0, 63) }
    $script:Tray.Text = $txt
}
#endregion

#region Passwörter
$script:Rng = [Security.Cryptography.RandomNumberGenerator]::Create()

function Get-RandomIndex {
    param([int]$Max)
    if ($Max -le 1) { return 0 }
    $buffer = [byte[]]::new(4)
    $range = [long]4294967296
    $limit = $range - ($range % $Max)
    do {
        $script:Rng.GetBytes($buffer)
        $value = [long][BitConverter]::ToUInt32($buffer, 0)
    } while ($value -ge $limit)
    return [int]($value % $Max)
}

function New-CharPassword {
    param([int]$Length = 16, [switch]$Gross, [switch]$Klein, [switch]$Ziffern, [switch]$Sonder, [switch]$Safe, [switch]$AlleZiffern)
    $sets = @()
    if ($Gross)   { $sets += @($(if ($Safe) { 'ABCDEFGHJKLMNPQRSTUVWX' } else { 'ABCDEFGHJKLMNPQRSTUVWXYZ' })) }
    if ($Klein)   { $sets += @($(if ($Safe) { 'abcdefghijkmnopqrstuvwx' } else { 'abcdefghijkmnopqrstuvwxyz' })) }
    if ($Ziffern) { $sets += @($(if ($AlleZiffern) { '0123456789' } else { '23456789' })) }
    if ($Sonder)  { $sets += @($(if ($Safe) { '!$%' } else { '!#$%&*+-=?@_' })) }
    if ($sets.Count -eq 0) { $sets = @('abcdefghijkmnopqrstuvwx') }
    $Length = [Math]::Max($Length, $sets.Count)
    $chars = [Collections.Generic.List[char]]::new()
    foreach ($set in $sets) { $chars.Add($set[(Get-RandomIndex $set.Length)]) }
    $all = -join $sets
    while ($chars.Count -lt $Length) { $chars.Add($all[(Get-RandomIndex $all.Length)]) }
    for ($i = $chars.Count - 1; $i -gt 0; $i--) {
        $j = Get-RandomIndex ($i + 1)
        $tmp = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $tmp
    }
    return @{ Text = (-join $chars); Bits = $Length * [Math]::Log($all.Length, 2) }
}

function New-WordPassword {
    param([int]$Count = 3, [switch]$Safe)
    $Count = [Math]::Max(2, [Math]::Min(8, $Count))
    $words = $script:WordList
    $parts = @(foreach ($n in 1..$Count) { $words[(Get-RandomIndex $words.Count)] })
    $sep = '-'
    if ($Safe) { $sep = '.' }
    $number = 10 + (Get-RandomIndex 90)
    $symbols = '!#$%&*+?'
    if ($Safe) { $symbols = '!$%' }
    $symbol = $symbols[(Get-RandomIndex $symbols.Length)]
    $text = ($parts -join $sep) + $sep + $number + $symbol
    $bits = $Count * [Math]::Log($words.Count, 2) + [Math]::Log(90, 2) + [Math]::Log($symbols.Length, 2)
    return @{ Text = $text; Bits = $bits }
}

function New-PasswordFromProfile {
    param([string]$ProfileName, [int]$Length = 0)
    $key = ([string]$ProfileName) -replace '\s', ''
    $prof = $script:PwProfile[$key]
    if (-not $prof) { $prof = $script:PwProfile['Stark'] }
    $safe = [bool](Get-Cfg 'Passwort.TastaturSicher' $true)
    switch ($prof.Modus) {
        'Woerter' { $r = New-WordPassword -Count ([int](Get-Cfg 'Passwort.MerkbarWoerter' 3)) -Safe:$safe }
        'PIN'     { $r = New-CharPassword -Length $prof.Laenge -Ziffern -AlleZiffern }
        default {
            $len = $prof.Laenge
            if ($Length -gt 0) { $len = [Math]::Max(4, [Math]::Min(128, $Length)) }
            $r = New-CharPassword -Length $len -Gross:$prof.Gross -Klein:$prof.Klein -Ziffern:$prof.Ziffern -Sonder:$prof.Sonder -Safe:$safe
        }
    }
    $r.Profil = $prof.Name
    return $r
}

function Copy-NewPassword {
    param([string]$ProfileName = '', [int]$Length = 0)
    if (-not $ProfileName) { $ProfileName = [string](Get-Cfg 'Passwort.Standardprofil' 'Stark') }
    $pw = New-PasswordFromProfile -ProfileName $ProfileName -Length $Length
    Set-ClipboardText -Text $pw.Text -Secret
    Start-ClipboardClear -Secret $pw.Text
    $rating = @(Get-StrengthRating $pw.Bits)[0]
    $msg = '{0}  ·  {1} Zeichen  ·  ~{2} Bit ({3})' -f $pw.Profil, $pw.Text.Length, [int]$pw.Bits, $rating
    $secs = [int](Get-Cfg 'Passwort.ZwischenablageLeerenNachSekunden' 60)
    if ($secs -gt 0) { $msg += ('  ·  wird nach {0} s geleert' -f $secs) }
    if ([bool](Get-Cfg 'Passwort.ImHinweisAnzeigen' $false)) { $msg = $pw.Text + "`n" + $msg }
    Show-Toast -Title 'Passwort kopiert' -Message $msg -Kind Ok -Ms 3500
}

function Get-StrengthRating {
    param([double]$Bits)
    if ($Bits -lt 40) { return @('schwach', $script:Theme.Bad) }
    if ($Bits -lt 64) { return @('mittel', $script:Theme.Warn) }
    if ($Bits -lt 90) { return @('stark', $script:Theme.Ok) }
    return @('sehr stark', $script:Theme.Ok)
}

function Get-SymbolName {
    param([string]$Char)
    if ($script:SpellSymbols.ContainsKey($Char)) { return $script:SpellSymbols[$Char] }
    return ('Zeichen {0}' -f $Char)
}

function Get-Spelling {
    param([string]$Text, [switch]$Woerter)
    $parts = [Collections.Generic.List[string]]::new()
    if ($Woerter) {
        foreach ($m in [regex]::Matches($Text, '[A-Za-z]+|\d+|.')) {
            $tok = $m.Value
            if ($tok -match '^[A-Za-z]+$') { $parts.Add($tok) }
            elseif ($tok -match '^\d+$') { $parts.Add('Zahl ' + $tok) }
            else { $parts.Add((Get-SymbolName $tok)) }
        }
    } else {
        foreach ($ch in $Text.ToCharArray()) {
            $c = [string]$ch
            if ($c -cmatch '^[A-Z]$') { $parts.Add('groß ' + $script:SpellLetters[$c.ToLowerInvariant()]) }
            elseif ($c -cmatch '^[a-z]$') { $parts.Add('klein ' + $script:SpellLetters[$c]) }
            elseif ($c -match '^\d$') { $parts.Add($c) }
            else { $parts.Add((Get-SymbolName $c)) }
        }
    }
    return ($parts -join '  ·  ')
}
#endregion

#region UI-Bausteine
function New-DarkForm {
    param([string]$Title, [int]$Width = 600, [int]$Height = 400, [switch]$Dialog, [switch]$Resizable)
    $f = [Windows.Forms.Form]::new()
    $f.Text = $Title
    $f.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $f.BackColor = $script:Theme.Bg
    $f.ForeColor = $script:Theme.Text
    $f.Font = $script:Fonts.Base
    $f.Icon = $script:FormIcon
    $f.StartPosition = [Windows.Forms.FormStartPosition]::CenterScreen
    $f.ClientSize = [Drawing.Size]::new((Px $Width), (Px $Height))
    $f.KeyPreview = $true
    if ($Dialog) {
        $f.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedDialog
        $f.MaximizeBox = $false
        $f.MinimizeBox = $false
        $f.ShowInTaskbar = $false
    } elseif (-not $Resizable) {
        $f.FormBorderStyle = [Windows.Forms.FormBorderStyle]::FixedSingle
        $f.MaximizeBox = $false
    }
    $f.add_HandleCreated({ param($s, $e) [VerIt.Native]::ApplyDarkFrame($s.Handle) })
    $f.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq [Windows.Forms.Keys]::Escape) { $s.Close() } })
    return $f
}

function New-Label {
    param([string]$Text = '', [switch]$Muted, $Font = $null)
    $l = [Windows.Forms.Label]::new()
    $l.Text = $Text
    $l.AutoSize = $true
    $l.BackColor = [Drawing.Color]::Transparent
    if ($Muted) { $l.ForeColor = $script:Theme.Muted } else { $l.ForeColor = $script:Theme.Text }
    if ($Font) { $l.Font = $Font } else { $l.Font = $script:Fonts.Base }
    return $l
}

function New-TextBox {
    param([string]$Text = '', [string]$Cue = '')
    $t = [Windows.Forms.TextBox]::new()
    $t.Text = $Text
    $t.BorderStyle = [Windows.Forms.BorderStyle]::FixedSingle
    $t.BackColor = $script:Theme.Surface2
    $t.ForeColor = $script:Theme.Text
    $t.Font = $script:Fonts.Base
    if ($Cue) {
        $t.Tag = $Cue
        $t.add_HandleCreated({ param($s, $e) [VerIt.Native]::SetCueBanner($s.Handle, [string]$s.Tag) })
    }
    return $t
}

function New-Button {
    param([string]$Text, [switch]$Primary, [int]$Width = 0)
    $b = [Windows.Forms.Button]::new()
    $b.Text = $Text
    $b.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $b.Font = $script:Fonts.Bold
    $b.Cursor = [Windows.Forms.Cursors]::Hand
    $b.UseVisualStyleBackColor = $false
    $b.FlatAppearance.BorderSize = 1
    if ($Primary) {
        $b.BackColor = $script:Theme.Accent
        $b.ForeColor = [Drawing.Color]::White
        $b.FlatAppearance.BorderColor = $script:Theme.Accent
        $b.FlatAppearance.MouseOverBackColor = $script:Theme.AccentHi
        $b.FlatAppearance.MouseDownBackColor = $script:Theme.AccentLo
    } else {
        $b.BackColor = $script:Theme.Surface2
        $b.ForeColor = $script:Theme.Text
        $b.FlatAppearance.BorderColor = $script:Theme.Border
        $b.FlatAppearance.MouseOverBackColor = $script:Theme.Hover
        $b.FlatAppearance.MouseDownBackColor = $script:Theme.Border
    }
    if ($Width -gt 0) {
        $b.Size = [Drawing.Size]::new((Px $Width), (Px 30))
    } else {
        $b.AutoSize = $true
        $b.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowOnly
        $b.MinimumSize = [Drawing.Size]::new((Px 88), (Px 30))
        $b.Padding = [Windows.Forms.Padding]::new((Px 8), 0, (Px 8), 0)
    }
    return $b
}

function New-CheckBox {
    param([string]$Text, [bool]$Checked = $false)
    $c = [Windows.Forms.CheckBox]::new()
    $c.Text = $Text
    $c.Checked = $Checked
    $c.AutoSize = $true
    $c.ForeColor = $script:Theme.Text
    $c.BackColor = $script:Theme.Bg
    $c.Font = $script:Fonts.Base
    $c.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $c.FlatAppearance.BorderColor = $script:Theme.Border
    $c.Cursor = [Windows.Forms.Cursors]::Hand
    return $c
}

function New-HostCombo {
    param([object[]]$History = @(), [string]$Text = '', [string]$Cue = 'Host oder IP-Adresse')
    $cb = [Windows.Forms.ComboBox]::new()
    $cb.DropDownStyle = [Windows.Forms.ComboBoxStyle]::DropDown
    $cb.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $cb.BackColor = $script:Theme.Surface2
    $cb.ForeColor = $script:Theme.Text
    $cb.Font = $script:Fonts.Base
    foreach ($entry in @($History)) { if ($entry) { [void]$cb.Items.Add([string]$entry) } }
    $cb.AutoCompleteMode = [Windows.Forms.AutoCompleteMode]::SuggestAppend
    $cb.AutoCompleteSource = [Windows.Forms.AutoCompleteSource]::ListItems
    $cb.Text = $Text
    $cb.Tag = $Cue
    $cb.add_HandleCreated({ param($s, $e) [VerIt.Native]::SetComboCue($s.Handle, [string]$s.Tag) })
    return $cb
}

function New-DropDown {
    param([string[]]$Items, [int]$Width = 160)
    $cb = [Windows.Forms.ComboBox]::new()
    $cb.DropDownStyle = [Windows.Forms.ComboBoxStyle]::DropDownList
    $cb.FlatStyle = [Windows.Forms.FlatStyle]::Flat
    $cb.BackColor = $script:Theme.Surface2
    $cb.ForeColor = $script:Theme.Text
    $cb.Font = $script:Fonts.Base
    $cb.Width = Px $Width
    foreach ($i in $Items) { [void]$cb.Items.Add($i) }
    return $cb
}

function New-ToolbarTable {
    param([object[]]$Columns)
    $bar = [Windows.Forms.TableLayoutPanel]::new()
    $bar.Dock = [Windows.Forms.DockStyle]::Top
    $bar.Height = Px 50
    $bar.BackColor = $script:Theme.Bg
    $bar.Padding = [Windows.Forms.Padding]::new((Px 12), (Px 10), (Px 12), (Px 4))
    $bar.ColumnCount = $Columns.Count
    $bar.RowCount = 1
    foreach ($col in $Columns) {
        if ($col -is [string] -and $col -eq 'auto') { [void]$bar.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::AutoSize)) }
        elseif ($col -is [string] -and $col.EndsWith('%')) { [void]$bar.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, [single]$col.TrimEnd('%'))) }
        else { [void]$bar.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Absolute, [single](Px ([int]$col)))) }
    }
    [void]$bar.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, [single]100))
    return $bar
}

function Add-ToolbarControl {
    param($Bar, $Control, [int]$Column, [string]$Anchor = 'Left', [switch]$Last)
    $Control.Anchor = $Anchor
    if ($Last) { $Control.Margin = [Windows.Forms.Padding]::new(0) } else { $Control.Margin = [Windows.Forms.Padding]::new(0, 0, (Px 8), 0) }
    $Bar.Controls.Add($Control, $Column, 0)
}

function New-DarkGrid {
    param([object[]]$Columns)
    $theme = $script:Theme
    $g = [Windows.Forms.DataGridView]::new()
    $g.Dock = [Windows.Forms.DockStyle]::Fill
    $g.ReadOnly = $true
    $g.AllowUserToAddRows = $false
    $g.AllowUserToDeleteRows = $false
    $g.AllowUserToResizeRows = $false
    $g.RowHeadersVisible = $false
    $g.SelectionMode = [Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
    $g.BackgroundColor = $theme.Surface
    $g.BorderStyle = [Windows.Forms.BorderStyle]::None
    $g.GridColor = $theme.Border
    $g.CellBorderStyle = [Windows.Forms.DataGridViewCellBorderStyle]::SingleHorizontal
    $g.EnableHeadersVisualStyles = $false
    $g.ColumnHeadersBorderStyle = [Windows.Forms.DataGridViewHeaderBorderStyle]::None
    $g.ColumnHeadersHeightSizeMode = [Windows.Forms.DataGridViewColumnHeadersHeightSizeMode]::DisableResizing
    $g.ColumnHeadersHeight = Px 30
    $g.ColumnHeadersDefaultCellStyle.BackColor = $theme.Surface2
    $g.ColumnHeadersDefaultCellStyle.ForeColor = $theme.Muted
    $g.ColumnHeadersDefaultCellStyle.SelectionBackColor = $theme.Surface2
    $g.ColumnHeadersDefaultCellStyle.Font = $script:Fonts.Bold
    $g.ColumnHeadersDefaultCellStyle.Padding = [Windows.Forms.Padding]::new((Px 6), 0, 0, 0)
    $g.DefaultCellStyle.BackColor = $theme.Surface
    $g.DefaultCellStyle.ForeColor = $theme.Text
    $g.DefaultCellStyle.SelectionBackColor = $theme.Hover
    $g.DefaultCellStyle.SelectionForeColor = $theme.Text
    $g.DefaultCellStyle.Font = $script:Fonts.Base
    $g.DefaultCellStyle.Padding = [Windows.Forms.Padding]::new((Px 6), 0, 0, 0)
    $g.RowTemplate.Height = Px 26
    $g.AutoSizeColumnsMode = [Windows.Forms.DataGridViewAutoSizeColumnsMode]::Fill
    foreach ($col in $Columns) {
        $c = [Windows.Forms.DataGridViewTextBoxColumn]::new()
        $c.HeaderText = [string]$col[0]
        $c.FillWeight = [single]$col[1]
        $c.SortMode = [Windows.Forms.DataGridViewColumnSortMode]::NotSortable
        [void]$g.Columns.Add($c)
    }
    $g.add_HandleCreated({ param($s, $e) foreach ($child in $s.Controls) { try { [VerIt.Native]::DarkScrollbars($child.Handle) } catch { } } })
    return $g
}

function Set-PopupPosition {
    param($Form, [Drawing.Size]$Size = [Drawing.Size]::Empty)
    if ($Size.IsEmpty) { $Size = $Form.Size }
    $wa = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
    $Form.Location = [Drawing.Point]::new($wa.Right - $Size.Width - (Px 12), $wa.Bottom - $Size.Height - (Px 12))
}

function Show-InputDialog {
    param([string[]]$Fields, $Owner = $null, [string]$Title = 'Textbaustein ergänzen')
    $f = New-DarkForm -Title $Title -Width 420 -Height 200 -Dialog
    $f.TopMost = $true
    $x = Px 16
    $y = Px 14
    $boxes = @{}
    $first = $null
    foreach ($name in $Fields) {
        $lbl = New-Label -Text $name -Muted
        $lbl.Location = [Drawing.Point]::new($x, $y)
        $f.Controls.Add($lbl)
        $y += Px 22
        $tb = New-TextBox
        $tb.Location = [Drawing.Point]::new($x, $y)
        $tb.Width = Px 388
        $f.Controls.Add($tb)
        $boxes[$name] = $tb
        if (-not $first) { $first = $tb }
        $y += Px 38
    }
    $ok = New-Button -Text 'Übernehmen' -Primary -Width 110
    $ok.DialogResult = [Windows.Forms.DialogResult]::OK
    $cancel = New-Button -Text 'Abbrechen' -Width 100
    $cancel.DialogResult = [Windows.Forms.DialogResult]::Cancel
    $y += Px 6
    $cancel.Location = [Drawing.Point]::new((Px 404) - $cancel.Width, $y)
    $ok.Location = [Drawing.Point]::new($cancel.Left - (Px 8) - $ok.Width, $y)
    $f.Controls.Add($ok)
    $f.Controls.Add($cancel)
    $f.AcceptButton = $ok
    $f.CancelButton = $cancel
    $f.ClientSize = [Drawing.Size]::new((Px 420), $y + (Px 46))
    if ($first) { $f.ActiveControl = $first }
    if ($Owner) { $result = $f.ShowDialog($Owner) } else { $result = $f.ShowDialog() }
    $answers = $null
    if ($result -eq [Windows.Forms.DialogResult]::OK) {
        $answers = @{}
        foreach ($name in $Fields) { $answers[$name] = $boxes[$name].Text }
    }
    $f.Dispose()
    return $answers
}
#endregion

#region Textbausteine und Platzhalter
function Expand-Placeholders {
    param([string]$Text, [hashtable]$Extra = @{}, $Owner = $null)
    $fields = @([regex]::Matches($Text, '\{\?([^{}]+)\}') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    if ($fields.Count -gt 0) {
        $answers = Show-InputDialog -Fields $fields -Owner $Owner
        if ($null -eq $answers) { return $null }
        foreach ($name in $fields) { $Text = $Text.Replace('{?' + $name + '}', [string]$answers[$name]) }
    }
    $now = Get-Date
    $de = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
    $techniker = [string](Get-Cfg 'Techniker' '')
    if (-not $techniker) { $techniker = $env:USERNAME }
    $map = @{
        DATUM          = $now.ToString('dd.MM.yyyy')
        ZEIT           = $now.ToString('HH:mm')
        WOCHENTAG      = $de.DateTimeFormat.GetDayName($now.DayOfWeek)
        TECHNIKER      = $techniker
        FIRMA          = [string](Get-Cfg 'Firma' '')
        RECHNER        = $env:COMPUTERNAME
        BENUTZER       = $env:USERNAME
        DOMAENE        = $env:USERDOMAIN
        ZWISCHENABLAGE = (Get-ClipboardText)
    }
    if ($Text -match '\{IP\}') { $map['IP'] = Get-PrimaryIp }
    foreach ($k in $Extra.Keys) { $map[[string]$k] = [string]$Extra[$k] }
    $result = [regex]::Replace($Text, '\{([A-Za-zÄÖÜäöü]+)\}', {
        param($m)
        $name = $m.Groups[1].Value.ToUpperInvariant()
        if ($map.ContainsKey($name)) { return [string]$map[$name] }
        return $m.Value
    })
    return ($result -replace '\r?\n', "`r`n")
}

function Invoke-TextOutput {
    param([string]$Text, [IntPtr]$Target = [IntPtr]::Zero, [string]$Label = 'Text', [hashtable]$Extra = @{})
    $owner = $null
    if ($script:Palette -and $script:Palette.Form.Visible) { $owner = $script:Palette.Form }
    $out = Expand-Placeholders -Text $Text -Extra $Extra -Owner $owner
    if ($null -eq $out) { Hide-Palette; return }
    Set-ClipboardText -Text $out
    $paste = [bool](Get-Cfg 'AutoEinfuegen' $true) -and ($Target -ne [IntPtr]::Zero) -and [VerIt.Native]::IsWindow($Target)
    if ($paste) {
        [void][VerIt.Native]::SetForegroundWindow($Target)
        Hide-Palette
        Start-Sleep -Milliseconds 160
        [Windows.Forms.SendKeys]::SendWait('^v')
        Show-Toast -Title ('{0} eingefügt' -f $Label) -Message (Get-Preview $out) -Kind Ok -Ms 1800
    } else {
        Hide-Palette
        Show-Toast -Title ('{0} kopiert' -f $Label) -Message (Get-Preview $out) -Kind Ok
    }
}
#endregion

#region Kunden-Aktionen
function Get-ActionGlyph {
    param([string]$Typ)
    switch ($Typ) {
        'url'       { return 0xE774 }
        'rdp'       { return 0xE7F4 }
        'pfad'      { return 0xE8B7 }
        'ping'      { return 0xE701 }
        'portcheck' { return 0xE839 }
        'text'      { return 0xE8C8 }
        'programm'  { return 0xE756 }
    }
    return 0xE71B
}

function Get-ActionTypeLabel {
    param([string]$Typ)
    switch ($Typ) {
        'url'       { return 'Web' }
        'rdp'       { return 'RDP' }
        'pfad'      { return 'Ordner' }
        'ping'      { return 'Ping' }
        'portcheck' { return 'Portcheck' }
        'text'      { return 'Text' }
        'programm'  { return 'Programm' }
    }
    return $Typ
}

function Invoke-CustomerAction {
    param($Kunde, $Aktion, [IntPtr]$Target = [IntPtr]::Zero)
    $typ = ([string]$Aktion.Typ).Trim().ToLowerInvariant()
    $ziel = ([string]$Aktion.Ziel).Trim()
    $name = '{0}  ›  {1}' -f $Kunde.Name, $Aktion.Name
    if (-not $ziel) { Show-Toast -Title 'Kein Ziel hinterlegt' -Message $name -Kind Warn; return }
    switch ($typ) {
        'url' {
            Start-Process -FilePath $ziel
        }
        'rdp' {
            $rdpArgs = @('/v:' + $ziel)
            if ($Aktion.Admin) { $rdpArgs += '/admin' }
            if ($Aktion.Vollbild) { $rdpArgs += '/f' }
            Start-Process -FilePath 'mstsc.exe' -ArgumentList $rdpArgs
        }
        'pfad' {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $ziel)
        }
        'ping' {
            Show-PingWindow -HostName $ziel -AutoStart
            return
        }
        'portcheck' {
            Show-PortWindow -HostName $ziel -Ports ([string]$Aktion.Ports) -AutoStart
            return
        }
        'text' {
            Invoke-TextOutput -Text $ziel -Target $Target -Label ([string]$Aktion.Name) -Extra @{ KUNDE = [string]$Kunde.Name }
            return
        }
        'programm' {
            $splat = @{ FilePath = $ziel }
            if ($Aktion.Argumente) { $splat['ArgumentList'] = [string]$Aktion.Argumente }
            if ($Aktion.Ordner) { $splat['WorkingDirectory'] = [string]$Aktion.Ordner }
            Start-Process @splat
        }
        default {
            Show-Toast -Title 'Unbekannter Aktionstyp' -Message ('"{0}" bei {1}' -f $Aktion.Typ, $name) -Kind Warn
            return
        }
    }
    Show-Toast -Title $name -Message 'wird geöffnet …' -Kind Info -Ms 1500
}
#endregion

#region IP-Info
function Add-InfoSection {
    param($Parent, [string]$Text)
    $l = New-Label -Text $Text -Font $script:Fonts.Bold
    $l.Margin = [Windows.Forms.Padding]::new(0, (Px 10), 0, (Px 2))
    $l.MaximumSize = [Drawing.Size]::new((Px 360), 0)
    $Parent.Controls.Add($l)
}

function Add-InfoRow {
    param($Parent, [string]$Key, [string]$Value, [string]$Section = '', [switch]$Pending)
    $row = [Windows.Forms.FlowLayoutPanel]::new()
    $row.FlowDirection = [Windows.Forms.FlowDirection]::LeftToRight
    $row.WrapContents = $false
    $row.AutoSize = $true
    $row.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
    $row.Margin = [Windows.Forms.Padding]::new(0)
    $row.BackColor = $script:Theme.Surface

    $k = New-Label -Text $Key -Muted -Font $script:Fonts.Small
    $k.AutoSize = $false
    $k.Size = [Drawing.Size]::new((Px 116), (Px 22))
    $k.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
    $k.Margin = [Windows.Forms.Padding]::new(0)

    $v = New-Label -Text $Value -Font $script:Fonts.Mono
    $v.MinimumSize = [Drawing.Size]::new((Px 240), (Px 22))
    $v.MaximumSize = [Drawing.Size]::new((Px 360), 0)
    $v.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
    $v.Margin = [Windows.Forms.Padding]::new(0)
    $v.Cursor = [Windows.Forms.Cursors]::Hand
    if ($Pending) { $v.Tag = ''; $v.ForeColor = $script:Theme.Muted } else { $v.Tag = $Value }
    $v.add_Click({
        param($s, $e)
        if ($s.Tag) { Set-ClipboardText -Text ([string]$s.Tag); Show-Toast -Title 'Kopiert' -Message ([string]$s.Tag) -Kind Ok -Ms 1400 }
    })
    $v.add_MouseEnter({ param($s, $e) if ($s.Tag) { $s.ForeColor = $script:Theme.Accent } })
    $v.add_MouseLeave({ param($s, $e) if ($s.Tag) { $s.ForeColor = $script:Theme.Text } })

    $row.Controls.Add($k)
    $row.Controls.Add($v)
    $Parent.Controls.Add($row)
    $script:App.IpRows.Add(@{ Key = $Key; Label = $v; Section = $Section })
    return $v
}

function Copy-IpInfoText {
    $sb = [Text.StringBuilder]::new()
    $last = $null
    foreach ($r in $script:App.IpRows) {
        if ($r.Section -ne $last) {
            if ($r.Section) { [void]$sb.AppendLine(''); [void]$sb.AppendLine($r.Section) }
            $last = $r.Section
        }
        $indent = ''
        if ($r.Section) { $indent = '  ' }
        [void]$sb.AppendLine(('{0}{1,-16}{2}' -f $indent, ($r.Key + ':'), $r.Label.Text))
    }
    Set-ClipboardText -Text $sb.ToString().TrimEnd()
    Show-Toast -Title 'IP-Info kopiert' -Message 'Alle Werte liegen in der Zwischenablage.' -Kind Ok
}

function Show-IpInfo {
    param([switch]$Toggle)
    $old = $script:App.IpWin
    if ($old -and -not $old.IsDisposed) {
        $old.Close()
        if ($Toggle) { return }
    }
    $theme = $script:Theme
    $snap = @(Get-NetSnapshot)
    $script:App.IpRows = [Collections.Generic.List[object]]::new()

    $f = [Windows.Forms.Form]::new()
    $f.Text = 'VER-IT IP-Info'
    $f.FormBorderStyle = [Windows.Forms.FormBorderStyle]::None
    $f.ShowInTaskbar = $false
    $f.TopMost = $true
    $f.StartPosition = [Windows.Forms.FormStartPosition]::Manual
    $f.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $f.BackColor = $theme.Border
    $f.Padding = [Windows.Forms.Padding]::new(1)
    $f.AutoSize = $true
    $f.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
    $f.KeyPreview = $true
    $f.Font = $script:Fonts.Base
    $f.add_HandleCreated({ param($s, $e) [VerIt.Native]::RoundCorners($s.Handle) })

    $body = [Windows.Forms.FlowLayoutPanel]::new()
    $body.FlowDirection = [Windows.Forms.FlowDirection]::TopDown
    $body.WrapContents = $false
    $body.AutoSize = $true
    $body.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
    $body.Dock = [Windows.Forms.DockStyle]::Fill
    $body.BackColor = $theme.Surface
    $body.Padding = [Windows.Forms.Padding]::new((Px 16), (Px 12), (Px 16), (Px 12))
    $f.Controls.Add($body)

    $title = New-Label -Text 'IP-Info' -Font $script:Fonts.Title
    $title.ForeColor = $theme.Accent
    $title.Margin = [Windows.Forms.Padding]::new(0, 0, 0, (Px 6))
    $body.Controls.Add($title)

    [void](Add-InfoRow $body 'Rechner' $env:COMPUTERNAME)
    [void](Add-InfoRow $body 'Benutzer' ('{0}\{1}' -f $env:USERDOMAIN, $env:USERNAME))
    $script:App.IpPubLabel = Add-InfoRow $body 'Öffentliche IP' 'wird ermittelt …' -Pending

    if ($snap.Count -eq 0) {
        Add-InfoSection $body 'Keine aktive Netzwerkverbindung'
    }
    foreach ($n in $snap) {
        $section = '{0}  ·  {1}' -f $n.Name, $n.Beschreibung
        Add-InfoSection $body $section
        foreach ($a in $n.Adressen) { [void](Add-InfoRow $body 'IPv4' $a $section) }
        if ($n.Gateway.Count) { [void](Add-InfoRow $body 'Gateway' ($n.Gateway -join ', ') $section) }
        if ($n.Dns.Count) { [void](Add-InfoRow $body 'DNS' ($n.Dns -join ', ') $section) }
        if ($n.Suffix) { [void](Add-InfoRow $body 'DNS-Suffix' $n.Suffix $section) }
        if ($n.Mac) { [void](Add-InfoRow $body 'MAC' $n.Mac $section) }
        if ($null -ne $n.Dhcp) {
            $dhcpText = 'nein (statisch)'
            if ($n.Dhcp) { $dhcpText = 'ja' }
            [void](Add-InfoRow $body 'DHCP' $dhcpText $section)
        }
    }

    $buttons = [Windows.Forms.FlowLayoutPanel]::new()
    $buttons.FlowDirection = [Windows.Forms.FlowDirection]::LeftToRight
    $buttons.AutoSize = $true
    $buttons.AutoSizeMode = [Windows.Forms.AutoSizeMode]::GrowAndShrink
    $buttons.WrapContents = $false
    $buttons.BackColor = $theme.Surface
    $buttons.Margin = [Windows.Forms.Padding]::new(0, (Px 14), 0, 0)
    $bCopy = New-Button -Text 'Alles kopieren' -Primary
    $bCopy.Margin = [Windows.Forms.Padding]::new(0, 0, (Px 8), 0)
    $bCopy.add_Click({ param($s, $e) Invoke-Guarded { Copy-IpInfoText } 'IP-Info' })
    $bNcpa = New-Button -Text 'Netzwerkverbindungen'
    $bNcpa.Margin = [Windows.Forms.Padding]::new(0)
    $bNcpa.add_Click({ param($s, $e) Invoke-Guarded { Start-Process -FilePath 'ncpa.cpl'; $s.FindForm().Close() } 'Netzwerkverbindungen' })
    $buttons.Controls.Add($bCopy)
    $buttons.Controls.Add($bNcpa)
    $body.Controls.Add($buttons)

    $hint = New-Label -Text 'Klick auf einen Wert kopiert ihn  ·  Strg+C kopiert alles  ·  Esc schließt' -Muted -Font $script:Fonts.Small
    $hint.Margin = [Windows.Forms.Padding]::new(0, (Px 10), 0, 0)
    $body.Controls.Add($hint)

    $f.add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [Windows.Forms.Keys]::Escape) { $s.Close() }
        elseif ($e.Control -and $e.KeyCode -eq [Windows.Forms.Keys]::C) { Invoke-Guarded { Copy-IpInfoText } 'IP-Info' }
    })
    $f.Tag = [Diagnostics.Stopwatch]::StartNew()
    $f.add_Deactivate({ param($s, $e) if (-not $s.IsDisposed -and $s.Tag.ElapsedMilliseconds -gt 400) { $s.Close() } })
    $f.add_FormClosed({ param($s, $e) $script:App.IpWin = $null; $script:App.IpPubLabel = $null })

    $script:App.IpWin = $f
    Set-PopupPosition -Form $f -Size ($f.GetPreferredSize([Drawing.Size]::Empty))
    $f.Show()
    Set-PopupPosition -Form $f
    $f.Activate()
    [void][VerIt.Native]::SetForegroundWindow($f.Handle)

    Request-PublicIp -Then {
        param($ip, $err)
        $lbl = $script:App.IpPubLabel
        if (-not $lbl -or $lbl.IsDisposed) { return }
        if ($ip) {
            $lbl.Text = $ip
            $lbl.Tag = $ip
            $lbl.ForeColor = $script:Theme.Text
        } else {
            $lbl.Text = 'nicht ermittelbar'
        }
        $win = $script:App.IpWin
        if ($win -and -not $win.IsDisposed) { Set-PopupPosition -Form $win }
    }
}
#endregion

#region Passwort-Generator (Fenster)
function Set-PwControls {
    param($st)
    $st.Loading = $true
    try {
        $prof = $script:PwProfile[$st.ProfileKeys[$st.Combo.SelectedIndex]]
        $isChar = $prof.Modus -eq 'Zeichen'
        if ($prof.Laenge -gt 0) { $st.Len.Value = [decimal]$prof.Laenge }
        $st.Len.Enabled = $prof.Modus -ne 'Woerter'
        $st.Upper.Checked = [bool]$prof.Gross
        $st.Lower.Checked = [bool]$prof.Klein
        $st.Digits.Checked = [bool]$prof.Ziffern
        $st.Symbols.Checked = [bool]$prof.Sonder
        foreach ($c in @($st.Upper, $st.Lower, $st.Digits, $st.Symbols)) { $c.Enabled = $isChar }
        $st.Safe.Enabled = $prof.Modus -ne 'PIN'
    } finally {
        $st.Loading = $false
    }
}

function Update-PwWindow {
    param($st)
    if ($st.Loading) { return }
    $prof = $script:PwProfile[$st.ProfileKeys[$st.Combo.SelectedIndex]]
    $safe = $st.Safe.Checked
    $len = [int]$st.Len.Value
    switch ($prof.Modus) {
        'Woerter' { $r = New-WordPassword -Count ([int](Get-Cfg 'Passwort.MerkbarWoerter' 3)) -Safe:$safe }
        'PIN'     { $r = New-CharPassword -Length $len -Ziffern -AlleZiffern }
        default {
            if (-not ($st.Upper.Checked -or $st.Lower.Checked -or $st.Digits.Checked -or $st.Symbols.Checked)) {
                $st.Loading = $true; $st.Lower.Checked = $true; $st.Loading = $false
            }
            $r = New-CharPassword -Length $len -Gross:$st.Upper.Checked -Klein:$st.Lower.Checked -Ziffern:$st.Digits.Checked -Sonder:$st.Symbols.Checked -Safe:$safe
        }
    }
    $st.Current = $r.Text
    $st.Out.Text = $r.Text
    $st.Spell.Text = Get-Spelling -Text $r.Text -Woerter:($prof.Modus -eq 'Woerter')
    $bits = [double]$r.Bits
    $rating = @(Get-StrengthRating $bits)
    $ratio = [Math]::Min(1.0, $bits / 128.0)
    $st.BarFill.Width = [int][Math]::Max((Px 4), $st.BarBg.ClientSize.Width * $ratio)
    $st.BarFill.BackColor = $rating[1]
    $st.Strength.Text = '~{0} Bit  ·  {1}' -f [int]$bits, $rating[0]
}

function Copy-PwWindowPassword {
    param($st)
    if (-not $st.Current) { return }
    Set-ClipboardText -Text $st.Current -Secret
    Start-ClipboardClear -Secret $st.Current
    $msg = '{0} Zeichen' -f $st.Current.Length
    $secs = [int](Get-Cfg 'Passwort.ZwischenablageLeerenNachSekunden' 60)
    if ($secs -gt 0) { $msg += ('  ·  wird nach {0} s geleert' -f $secs) }
    Show-Toast -Title 'Passwort kopiert' -Message $msg -Kind Ok
}

function Show-PasswordWindow {
    $w = $script:App.PwWin
    if ($w -and -not $w.IsDisposed) { $w.Activate(); return }
    $theme = $script:Theme
    $f = New-DarkForm -Title 'VER-IT  ·  Passwort-Generator' -Width 560 -Height 316
    $st = @{ Loading = $true; Current = ''; ProfileKeys = @($script:PwProfile.Keys) }
    $f.Tag = $st
    $x0 = Px 16
    $full = Px 528

    $out = [Windows.Forms.TextBox]::new()
    $out.ReadOnly = $true
    $out.BorderStyle = [Windows.Forms.BorderStyle]::FixedSingle
    $out.Font = $script:Fonts.MonoBig
    $out.TextAlign = [Windows.Forms.HorizontalAlignment]::Center
    $out.BackColor = $theme.Surface2
    $out.ForeColor = $theme.Text
    $out.Location = [Drawing.Point]::new($x0, (Px 16))
    $out.Width = $full
    $f.Controls.Add($out)

    $spell = New-Label -Muted -Font $script:Fonts.Small
    $spell.AutoSize = $false
    $spell.Location = [Drawing.Point]::new($x0, (Px 62))
    $spell.Size = [Drawing.Size]::new($full, (Px 46))
    $f.Controls.Add($spell)

    $lp = New-Label -Text 'Profil' -Muted
    $lp.Location = [Drawing.Point]::new($x0, (Px 124))
    $f.Controls.Add($lp)
    $names = @(foreach ($k in $st.ProfileKeys) { $script:PwProfile[$k].Name })
    $combo = New-DropDown -Items $names -Width 190
    $combo.Location = [Drawing.Point]::new((Px 70), (Px 120))
    $f.Controls.Add($combo)

    $ll = New-Label -Text 'Länge' -Muted
    $ll.Location = [Drawing.Point]::new((Px 290), (Px 124))
    $f.Controls.Add($ll)
    $num = [Windows.Forms.NumericUpDown]::new()
    $num.Minimum = 4
    $num.Maximum = 128
    $num.Value = 16
    $num.Width = Px 70
    $num.BorderStyle = [Windows.Forms.BorderStyle]::FixedSingle
    $num.BackColor = $theme.Surface2
    $num.ForeColor = $theme.Text
    $num.Location = [Drawing.Point]::new((Px 344), (Px 120))
    $f.Controls.Add($num)

    $cUpper = New-CheckBox -Text 'Großbuchstaben' -Checked $true
    $cLower = New-CheckBox -Text 'Kleinbuchstaben' -Checked $true
    $cDigits = New-CheckBox -Text 'Ziffern' -Checked $true
    $cSymbols = New-CheckBox -Text 'Sonderzeichen' -Checked $true
    $cSafe = New-CheckBox -Text 'Tastatur-sicher (QWERTZ = QWERTY: ohne y/z, Sonderzeichen nur ! $ %)' -Checked ([bool](Get-Cfg 'Passwort.TastaturSicher' $true))
    $cUpper.Location = [Drawing.Point]::new($x0, (Px 160))
    $cLower.Location = [Drawing.Point]::new((Px 150), (Px 160))
    $cDigits.Location = [Drawing.Point]::new((Px 290), (Px 160))
    $cSymbols.Location = [Drawing.Point]::new((Px 380), (Px 160))
    $cSafe.Location = [Drawing.Point]::new($x0, (Px 188))
    foreach ($c in @($cUpper, $cLower, $cDigits, $cSymbols, $cSafe)) { $f.Controls.Add($c) }

    $barBg = [Windows.Forms.Panel]::new()
    $barBg.BackColor = $theme.Surface2
    $barBg.Location = [Drawing.Point]::new($x0, (Px 230))
    $barBg.Size = [Drawing.Size]::new((Px 330), (Px 8))
    $barFill = [Windows.Forms.Panel]::new()
    $barFill.Dock = [Windows.Forms.DockStyle]::Left
    $barFill.Width = Px 4
    $barBg.Controls.Add($barFill)
    $f.Controls.Add($barBg)
    $strength = New-Label -Font $script:Fonts.Bold
    $strength.Location = [Drawing.Point]::new((Px 358), (Px 225))
    $f.Controls.Add($strength)

    $bNew = New-Button -Text 'Neu erzeugen' -Primary -Width 130
    $bCopy = New-Button -Text 'Kopieren' -Width 110
    $bClose = New-Button -Text 'Schließen' -Width 100
    $bClose.Location = [Drawing.Point]::new($x0 + $full - $bClose.Width, (Px 266))
    $bCopy.Location = [Drawing.Point]::new($bClose.Left - (Px 8) - $bCopy.Width, (Px 266))
    $bNew.Location = [Drawing.Point]::new($bCopy.Left - (Px 8) - $bNew.Width, (Px 266))
    foreach ($b in @($bNew, $bCopy, $bClose)) { $f.Controls.Add($b) }

    $st.Out = $out; $st.Spell = $spell; $st.Combo = $combo; $st.Len = $num
    $st.Upper = $cUpper; $st.Lower = $cLower; $st.Digits = $cDigits; $st.Symbols = $cSymbols; $st.Safe = $cSafe
    $st.BarBg = $barBg; $st.BarFill = $barFill; $st.Strength = $strength

    $regen = { param($s, $e) Invoke-Guarded { $form = $s.FindForm(); if ($form) { Update-PwWindow $form.Tag } } 'Passwort-Generator' }
    $combo.add_SelectedIndexChanged({ param($s, $e) Invoke-Guarded { $st = $s.FindForm().Tag; Set-PwControls $st; Update-PwWindow $st } 'Passwort-Generator' })
    $num.add_ValueChanged($regen)
    foreach ($c in @($cUpper, $cLower, $cDigits, $cSymbols, $cSafe)) { $c.add_CheckedChanged($regen) }
    $bNew.add_Click($regen)
    $bCopy.add_Click({ param($s, $e) Invoke-Guarded { Copy-PwWindowPassword $s.FindForm().Tag } 'Passwort-Generator' })
    $bClose.add_Click({ param($s, $e) $s.FindForm().Close() })
    $f.add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq [Windows.Forms.Keys]::F5) { Invoke-Guarded { Update-PwWindow $s.Tag } 'Passwort-Generator' }
        elseif ($e.Control -and $e.KeyCode -eq [Windows.Forms.Keys]::C -and $s.Tag.Out.SelectionLength -eq 0) { Invoke-Guarded { Copy-PwWindowPassword $s.Tag } 'Passwort-Generator' }
    })
    $f.AcceptButton = $bNew
    $f.add_FormClosed({ param($s, $e) $script:App.PwWin = $null })

    $defaultKey = ([string](Get-Cfg 'Passwort.Standardprofil' 'Stark')) -replace '\s', ''
    $index = 0
    for ($i = 0; $i -lt $st.ProfileKeys.Count; $i++) { if ($st.ProfileKeys[$i] -eq $defaultKey) { $index = $i } }
    $st.Loading = $false
    $combo.SelectedIndex = $index
    $script:App.PwWin = $f
    $f.Show()
    $f.Activate()
}
#endregion

#region Ping
$script:PingBuffer  = [Text.Encoding]::ASCII.GetBytes('abcdefghijklmnopqrstuvwabcdefghi')
$script:PingOptions = [Net.NetworkInformation.PingOptions]::new(128, $false)

function Write-PingLine {
    param($st, [string]$Text, [string]$Kind = 'Text')
    $rtb = $st.Out
    switch ($Kind) {
        'Warn'   { $color = $script:Theme.Warn }
        'Bad'    { $color = $script:Theme.Bad }
        'Muted'  { $color = $script:Theme.Muted }
        'Ok'     { $color = $script:Theme.Ok }
        'Accent' { $color = $script:Theme.Accent }
        default  { $color = $script:Theme.Text }
    }
    if ($rtb.GetLineFromCharIndex($rtb.TextLength) -gt 2000) {
        $rtb.ReadOnly = $false
        $rtb.Select(0, $rtb.GetFirstCharIndexFromLine(400))
        $rtb.SelectedText = ''
        $rtb.ReadOnly = $true
    }
    $rtb.SelectionStart = $rtb.TextLength
    $rtb.SelectionLength = 0
    $rtb.SelectionColor = $color
    if ($Text) { $rtb.AppendText(('{0:HH:mm:ss}  {1}' -f (Get-Date), $Text) + "`n") } else { $rtb.AppendText("`n") }
    $rtb.SelectionStart = $rtb.TextLength
    $rtb.ScrollToCaret()
}

function Update-PingStats {
    param($st)
    if ($st.Sent -eq 0) { return }
    $lost = $st.Sent - $st.Recv
    $pct = [int][Math]::Round(100.0 * $lost / $st.Sent)
    $txt = 'Gesendet {0}  ·  Empfangen {1}  ·  Verloren {2} ({3} %)' -f $st.Sent, $st.Recv, $lost, $pct
    if ($st.Recv -gt 0) {
        $avg = [int][Math]::Round($st.Sum / $st.Recv)
        $txt += ('  ·  Min {0} ms  ·  Ø {1} ms  ·  Max {2} ms' -f $st.Min, $avg, $st.Max)
    }
    $st.Stats.Text = $txt
    if ($lost -eq 0) { $st.Stats.ForeColor = $script:Theme.Text } elseif ($st.Recv -eq 0) { $st.Stats.ForeColor = $script:Theme.Bad } else { $st.Stats.ForeColor = $script:Theme.Warn }
}

function Register-PingResult {
    param($st, [int]$Ms)
    $st.Graph.Add($Ms)
    if ($Ms -ge 0) {
        $st.Recv++
        $st.Sum += $Ms
        if ($st.Recv -eq 1 -or $Ms -lt $st.Min) { $st.Min = $Ms }
        if ($Ms -gt $st.Max) { $st.Max = $Ms }
        if ($st.WasDown) {
            $st.WasDown = $false
            Write-PingLine $st ('{0} antwortet wieder.' -f $st.HostName) 'Ok'
            Show-Toast -Title ('{0} antwortet wieder' -f $st.HostName) -Message ('Antwortzeit {0} ms' -f $Ms) -Kind Ok -Ms 6000
            [Media.SystemSounds]::Asterisk.Play()
        }
        $st.FailRun = 0
    } else {
        $st.FailRun++
        if ($st.FailRun -eq 3 -and -not $st.WasDown) {
            $st.WasDown = $true
            if ($st.Recv -gt 0) {
                Write-PingLine $st ('{0} antwortet nicht mehr.' -f $st.HostName) 'Bad'
                Show-Toast -Title ('{0} antwortet nicht mehr' -f $st.HostName) -Message '3 Anfragen in Folge ohne Antwort' -Kind Warn -Ms 6000
                [Media.SystemSounds]::Exclamation.Play()
            }
        }
    }
    Update-PingStats $st
}

function Complete-PingReply {
    param($st, $Task)
    if ($Task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) {
        Write-PingLine $st ('Fehler: {0}' -f (Get-TaskError $Task)) 'Bad'
        Register-PingResult $st -1
        return
    }
    $reply = $Task.Result
    $status = [string]$reply.Status
    if ($status -eq 'Success') {
        $ms = [int]$reply.RoundtripTime
        $timeText = 'Zeit={0}ms' -f $ms
        if ($ms -lt 1) { $timeText = 'Zeit<1ms' }
        $ttl = ''
        if ($reply.Options) { $ttl = ' TTL={0}' -f $reply.Options.Ttl }
        Write-PingLine $st ('Antwort von {0}: Bytes={1} {2}{3}' -f $reply.Address, $reply.Buffer.Length, $timeText, $ttl)
        Register-PingResult $st $ms
    } elseif ($status -eq 'TimedOut') {
        Write-PingLine $st 'Zeitüberschreitung der Anforderung.' 'Warn'
        Register-PingResult $st -1
    } else {
        switch ($status) {
            'DestinationHostUnreachable'    { $txt = 'Zielhost nicht erreichbar.' }
            'DestinationNetworkUnreachable' { $txt = 'Zielnetz nicht erreichbar.' }
            'TtlExpired'                    { $txt = 'TTL beim Transit abgelaufen.' }
            default                         { $txt = $status }
        }
        Write-PingLine $st ('Antwort von {0}: {1}' -f $reply.Address, $txt) 'Bad'
        Register-PingResult $st -1
    }
}

function Start-PingRun {
    param($st)
    if ($st.Running) { Stop-PingRun $st; return }
    $h = $st.Host.Text.Trim()
    if (-not $h) { Show-Toast -Title 'Host fehlt' -Message 'Bitte Host oder IP-Adresse eingeben.' -Kind Warn; return }
    Add-History 'PingVerlauf' $h
    if (-not $st.Host.Items.Contains($h)) { $st.Host.Items.Insert(0, $h) }
    if ($st.Ping) {
        try { $st.Ping.SendAsyncCancel() } catch { }
        try { $st.Ping.Dispose() } catch { }
    }
    $st.Ping = [Net.NetworkInformation.Ping]::new()
    $st.Task = $null
    $st.Sent = 0; $st.Recv = 0; $st.Sum = [long]0; $st.Min = 0; $st.Max = 0; $st.FailRun = 0; $st.WasDown = $false
    $st.Graph.ClearValues()
    $st.Out.Clear()
    $st.HostName = $h
    $st.Remaining = -1
    if (-not $st.Continuous.Checked) { $st.Remaining = [Math]::Max(1, [int](Get-Cfg 'Ping.Anzahl' 4)) }
    $st.Ip = $null
    $st.Resolve = $null
    if (Test-IpLiteral $h) {
        $st.Ip = [Net.IPAddress]::Parse($h)
        Write-PingLine $st ('Ping wird ausgeführt für {0} mit 32 Bytes Daten:' -f $st.Ip) 'Muted'
        $st.NextAt = [DateTime]::UtcNow
    } else {
        $st.Resolve = [Net.Dns]::GetHostAddressesAsync($h)
        Write-PingLine $st ('Löse {0} auf …' -f $h) 'Muted'
    }
    $st.Running = $true
    $st.Button.Text = 'Stopp'
    $st.Stats.Text = 'Läuft …'
    $st.Stats.ForeColor = $script:Theme.Muted
    $st.Form.Text = 'VER-IT  ·  Ping  ·  ' + $h
    $st.Timer.Start()
}

function Stop-PingRun {
    param($st, [switch]$Silent)
    $st.Running = $false
    $st.Timer.Stop()
    $st.Button.Text = 'Start'
    if ($st.Task -and -not $st.Task.IsCompleted -and $st.Sent -gt 0) { $st.Sent-- }
    $st.Task = $null
    if ($Silent -or $st.Sent -eq 0) { return }
    $lost = $st.Sent - $st.Recv
    $pct = [int][Math]::Round(100.0 * $lost / $st.Sent)
    Write-PingLine $st ''
    Write-PingLine $st ('Ping-Statistik für {0}: Gesendet = {1}, Empfangen = {2}, Verloren = {3} ({4} % Verlust)' -f $st.Ip, $st.Sent, $st.Recv, $lost, $pct) 'Accent'
    if ($st.Recv -gt 0) {
        Write-PingLine $st ('Antwortzeiten: Minimum = {0} ms, Maximum = {1} ms, Mittelwert = {2} ms' -f $st.Min, $st.Max, [int][Math]::Round($st.Sum / $st.Recv)) 'Accent'
    }
    Update-PingStats $st
}

function Step-Ping {
    param($st)
    if (-not $st.Running) { $st.Timer.Stop(); return }
    if ($st.Resolve) {
        if (-not $st.Resolve.IsCompleted) { return }
        $task = $st.Resolve
        $st.Resolve = $null
        $ip = $null
        if ($task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) { $ip = Select-BestAddress @($task.Result) }
        if (-not $ip) {
            $reason = 'keine Adresse gefunden'
            if ($task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) { $reason = Get-TaskError $task }
            Write-PingLine $st ('{0} konnte nicht aufgelöst werden: {1}' -f $st.HostName, $reason) 'Bad'
            $st.Stats.Text = 'Name nicht auflösbar.'
            $st.Stats.ForeColor = $script:Theme.Bad
            Stop-PingRun $st -Silent
            return
        }
        $st.Ip = $ip
        Write-PingLine $st ('Ping wird ausgeführt für {0} [{1}] mit 32 Bytes Daten:' -f $st.HostName, $ip) 'Muted'
        $st.NextAt = [DateTime]::UtcNow
    }
    if ($st.Task) {
        if (-not $st.Task.IsCompleted) { return }
        $task = $st.Task
        $st.Task = $null
        Complete-PingReply $st $task
        if ($st.Remaining -gt 0) {
            $st.Remaining--
            if ($st.Remaining -eq 0) { Stop-PingRun $st; return }
        }
    }
    if ([DateTime]::UtcNow -ge $st.NextAt) {
        $st.NextAt = [DateTime]::UtcNow.AddMilliseconds([Math]::Max(200, [int](Get-Cfg 'Ping.IntervallMs' 1000)))
        $st.Task = $st.Ping.SendPingAsync($st.Ip, [int](Get-Cfg 'Ping.TimeoutMs' 2000), $script:PingBuffer, $script:PingOptions)
        $st.Sent++
    }
}

function Show-PingWindow {
    param([string]$HostName = '', [switch]$AutoStart, [switch]$FromClipboard)
    if (-not $HostName -and $FromClipboard) {
        $HostName = Get-ClipboardHost
        if ($HostName) { $AutoStart = $true }
    }
    $theme = $script:Theme
    $f = New-DarkForm -Title 'VER-IT  ·  Ping' -Width 680 -Height 480 -Resizable
    $f.MinimumSize = [Drawing.Size]::new((Px 560), (Px 380))
    $st = @{
        Form = $f; Running = $false; Ping = $null; Task = $null; Resolve = $null; Ip = $null; HostName = ''
        Sent = 0; Recv = 0; Min = 0; Max = 0; Sum = [long]0; Remaining = -1; NextAt = [DateTime]::MinValue
        FailRun = 0; WasDown = $false; AutoStart = [bool]$AutoStart
    }
    $f.Tag = $st

    $bar = New-ToolbarTable -Columns @('100%', 'auto', 'auto', 'auto')
    $cbHost = New-HostCombo -History $script:State.PingVerlauf -Text $HostName
    $chk = New-CheckBox -Text 'Dauerping' -Checked ([bool](Get-Cfg 'Ping.Dauerping' $true))
    $btn = New-Button -Text 'Start' -Primary -Width 92
    $btnCopy = New-Button -Text 'Kopieren' -Width 92
    Add-ToolbarControl $bar $cbHost 0 'Left,Right'
    Add-ToolbarControl $bar $chk 1
    Add-ToolbarControl $bar $btn 2
    Add-ToolbarControl $bar $btnCopy 3 -Last

    $graphWrap = [Windows.Forms.Panel]::new()
    $graphWrap.Dock = [Windows.Forms.DockStyle]::Top
    $graphWrap.Height = Px 108
    $graphWrap.BackColor = $theme.Bg
    $graphWrap.Padding = [Windows.Forms.Padding]::new((Px 12), (Px 6), (Px 12), (Px 4))
    $graph = [VerIt.PingGraph]::new()
    $graph.Dock = [Windows.Forms.DockStyle]::Fill
    $graph.Font = $script:Fonts.Small
    $graph.UiScale = [single]$script:Scale
    $graph.Back = $theme.Surface
    $graph.Grid = $theme.Border
    $graph.Label = $theme.Muted
    $graph.Lost = $theme.Accent
    $graphWrap.Controls.Add($graph)

    $stats = [Windows.Forms.Label]::new()
    $stats.Dock = [Windows.Forms.DockStyle]::Top
    $stats.Height = Px 30
    $stats.Padding = [Windows.Forms.Padding]::new((Px 14), 0, (Px 12), 0)
    $stats.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
    $stats.Font = $script:Fonts.Bold
    $stats.ForeColor = $theme.Muted
    $stats.BackColor = $theme.Bg
    $stats.Text = 'Bereit. Host eingeben und Enter drücken.'

    $outWrap = [Windows.Forms.Panel]::new()
    $outWrap.Dock = [Windows.Forms.DockStyle]::Fill
    $outWrap.BackColor = $theme.Bg
    $outWrap.Padding = [Windows.Forms.Padding]::new((Px 12), 0, (Px 12), (Px 12))
    $outInner = [Windows.Forms.Panel]::new()
    $outInner.Dock = [Windows.Forms.DockStyle]::Fill
    $outInner.BackColor = $theme.Surface
    $outInner.Padding = [Windows.Forms.Padding]::new((Px 10), (Px 8), (Px 4), (Px 4))
    $out = [Windows.Forms.RichTextBox]::new()
    $out.Dock = [Windows.Forms.DockStyle]::Fill
    $out.ReadOnly = $true
    $out.BorderStyle = [Windows.Forms.BorderStyle]::None
    $out.BackColor = $theme.Surface
    $out.ForeColor = $theme.Text
    $out.Font = $script:Fonts.Mono
    $out.DetectUrls = $false
    $out.WordWrap = $false
    $out.HideSelection = $false
    $out.add_HandleCreated({ param($s, $e) [VerIt.Native]::DarkScrollbars($s.Handle) })
    $outInner.Controls.Add($out)
    $outWrap.Controls.Add($outInner)

    $f.Controls.Add($outWrap)
    $f.Controls.Add($stats)
    $f.Controls.Add($graphWrap)
    $f.Controls.Add($bar)

    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 100
    $timer.Tag = $st
    $timer.add_Tick({
        param($s, $e)
        $st = $s.Tag
        try { Step-Ping $st } catch {
            Write-Log ('Ping: {0}' -f $_.Exception.Message) 'ERROR'
            try { Write-PingLine $st ('Fehler: {0}' -f $_.Exception.Message) 'Bad' } catch { }
            Stop-PingRun $st -Silent
        }
    })

    $st.Host = $cbHost; $st.Continuous = $chk; $st.Button = $btn; $st.Graph = $graph
    $st.Stats = $stats; $st.Out = $out; $st.Timer = $timer

    $btn.add_Click({ param($s, $e) Invoke-Guarded { Start-PingRun $s.FindForm().Tag } 'Ping' })
    $btnCopy.add_Click({
        param($s, $e)
        Invoke-Guarded {
            $st = $s.FindForm().Tag
            $txt = ($st.Out.Text.TrimEnd() + "`n`n" + $st.Stats.Text).Trim()
            Set-ClipboardText -Text ($txt -replace '\r?\n', "`r`n")
            Show-Toast -Title 'Ping-Ausgabe kopiert' -Kind Ok
        } 'Ping'
    })
    $f.AcceptButton = $btn
    $f.add_Shown({
        param($s, $e)
        $st = $s.Tag
        [void]$st.Host.Focus()
        if ($st.AutoStart) { Invoke-Guarded { Start-PingRun $st } 'Ping' } else { $st.Host.SelectAll() }
    })
    $f.add_FormClosed({
        param($s, $e)
        $st = $s.Tag
        $st.Running = $false
        try { $st.Timer.Stop(); $st.Timer.Dispose() } catch { }
        if ($st.Ping) {
            try { $st.Ping.SendAsyncCancel() } catch { }
            try { $st.Ping.Dispose() } catch { }
        }
    })
    $f.Show()
    $f.Activate()
}
#endregion

#region Portcheck
function ConvertTo-PortList {
    param([string]$Text)
    $set = [Collections.Generic.SortedSet[int]]::new()
    foreach ($tok in ($Text -split '[,;\s]+')) {
        $t = $tok.Trim().ToLowerInvariant()
        if (-not $t) { continue }
        if ($t -match '^(\d{1,5})-(\d{1,5})$') {
            $a = [int]$Matches[1]
            $b = [int]$Matches[2]
            if ($a -gt $b) { $tmp = $a; $a = $b; $b = $tmp }
            if (($b - $a) -gt 1024) { throw 'Maximal 1024 Ports pro Prüfung.' }
            for ($p = $a; $p -le $b; $p++) { if ($p -ge 1 -and $p -le 65535) { [void]$set.Add($p) } }
        } elseif ($t -match '^\d{1,5}$') {
            $p = [int]$t
            if ($p -lt 1 -or $p -gt 65535) { throw ('Port außerhalb 1-65535: {0}' -f $t) }
            [void]$set.Add($p)
        } elseif ($script:PortAliases.ContainsKey($t)) {
            [void]$set.Add([int]$script:PortAliases[$t])
        } else {
            throw ('Unbekannte Portangabe: {0}' -f $tok)
        }
        if ($set.Count -gt 1024) { throw 'Maximal 1024 Ports pro Prüfung.' }
    }
    return [int[]]@($set)
}

function Get-PortName {
    param([int]$Port)
    if ($script:PortNames.ContainsKey($Port)) { return $script:PortNames[$Port] }
    return ''
}

function Set-PortRow {
    param($st, $Probe)
    $row = $Probe.Tag
    $state = [string]$Probe.State
    $label = $script:PortStateText[$state]
    if (-not $label) { $label = $state }
    switch ($state) {
        'open'     { $info = '{0} ms' -f $Probe.ElapsedMs; $color = $script:Theme.Ok;   $st.CountOpen++ }
        'closed'   { $info = 'Verbindung abgelehnt';        $color = $script:Theme.Bad;  $st.CountClosed++ }
        'filtered' { $info = 'keine Antwort';               $color = $script:Theme.Warn; $st.CountFiltered++ }
        default    { $info = [string]$Probe.Detail;         $color = $script:Theme.Muted; $st.CountOther++ }
    }
    $row.Cells[2].Value = $label
    $row.Cells[3].Value = $info
    $style = $row.Cells[2].Style
    $style.ForeColor = $color
    $style.SelectionForeColor = $color
    $style.Font = $script:Fonts.Bold
}

function Update-PortSummary {
    param($st)
    $txt = '{0} von {1} geprüft  ·  {2} offen  ·  {3} geschlossen  ·  {4} gefiltert' -f $st.Done, $st.Total, $st.CountOpen, $st.CountClosed, $st.CountFiltered
    if ($st.CountOther -gt 0) { $txt += ('  ·  {0} sonstige' -f $st.CountOther) }
    if ($st.Ip) { $txt = ('{0} ({1})  ·  ' -f $st.HostName, $st.Ip) + $txt }
    $st.Summary.Text = $txt
    $st.Summary.ForeColor = $script:Theme.Text
}

function Start-PortCheck {
    param($st)
    if ($st.Running) { Stop-PortCheck $st -Cancelled; return }
    $h = $st.Host.Text.Trim()
    if (-not $h) { Show-Toast -Title 'Host fehlt' -Message 'Bitte Host oder IP-Adresse eingeben.' -Kind Warn; return }
    try { $ports = @(ConvertTo-PortList $st.Ports.Text) } catch { Show-Toast -Title 'Portangabe prüfen' -Message $_.Exception.Message -Kind Warn; return }
    if ($ports.Count -eq 0) { Show-Toast -Title 'Keine Ports' -Message 'Bitte mindestens einen Port angeben, z. B. 443, 3389 oder rdp.' -Kind Warn; return }
    Add-History 'PortVerlauf' $h
    if (-not $st.Host.Items.Contains($h)) { $st.Host.Items.Insert(0, $h) }

    $st.Grid.Rows.Clear()
    $st.Queue = [Collections.Generic.Queue[object]]::new()
    $st.Active = [Collections.Generic.List[object]]::new()
    foreach ($p in $ports) {
        $idx = $st.Grid.Rows.Add([string]$p, (Get-PortName $p), 'wartet', '')
        $probe = [VerIt.PortProbe]::new([int]$p)
        $probe.Tag = $st.Grid.Rows[$idx]
        $st.Grid.Rows[$idx].Cells[2].Style.ForeColor = $script:Theme.Muted
        $st.Queue.Enqueue($probe)
    }
    $st.Total = $ports.Count
    $st.Done = 0; $st.CountOpen = 0; $st.CountClosed = 0; $st.CountFiltered = 0; $st.CountOther = 0
    $st.TimeoutMs = [Math]::Max(200, [int](Get-Cfg 'Portcheck.TimeoutMs' 1500))
    $st.Parallel = [Math]::Max(1, [int](Get-Cfg 'Portcheck.Parallel' 64))
    $st.HostName = $h
    $st.Started = Get-Date
    $st.Ip = $null
    $st.Resolve = $null
    if (Test-IpLiteral $h) { $st.Ip = [Net.IPAddress]::Parse($h) } else { $st.Resolve = [Net.Dns]::GetHostAddressesAsync($h) }
    $st.Running = $true
    $st.Button.Text = 'Abbrechen'
    $st.Form.Text = 'VER-IT  ·  Portcheck  ·  ' + $h
    $st.Summary.Text = 'Prüfe {0} Port(s) auf {1} …' -f $st.Total, $h
    $st.Summary.ForeColor = $script:Theme.Muted
    $st.Timer.Start()
}

function Stop-PortCheck {
    param($st, [switch]$Cancelled, [switch]$Silent)
    $st.Running = $false
    $st.Timer.Stop()
    $st.Button.Text = 'Prüfen'
    if ($Cancelled) {
        foreach ($probe in @($st.Active)) { $probe.Cancel(); Set-PortRow $st $probe; $st.Done++ }
        foreach ($probe in @($st.Queue)) { $probe.Tag.Cells[2].Value = 'abgebrochen' }
        $st.Active.Clear()
        $st.Queue.Clear()
    }
    if ($Silent) { return }
    Update-PortSummary $st
    $st.Summary.Text += ('  ·  {0:N1} s' -f ((Get-Date) - $st.Started).TotalSeconds)
}

function Step-PortCheck {
    param($st)
    if (-not $st.Running) { $st.Timer.Stop(); return }
    if ($st.Resolve) {
        if (-not $st.Resolve.IsCompleted) { return }
        $task = $st.Resolve
        $st.Resolve = $null
        $ip = $null
        if ($task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion) { $ip = Select-BestAddress @($task.Result) }
        if (-not $ip) {
            $reason = 'keine Adresse gefunden'
            if ($task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion) { $reason = Get-TaskError $task }
            Stop-PortCheck $st -Silent
            foreach ($row in $st.Grid.Rows) { $row.Cells[2].Value = '-' }
            $st.Summary.Text = '{0} konnte nicht aufgelöst werden: {1}' -f $st.HostName, $reason
            $st.Summary.ForeColor = $script:Theme.Bad
            return
        }
        $st.Ip = $ip
    }
    if (-not $st.Ip) { return }
    for ($i = $st.Active.Count - 1; $i -ge 0; $i--) {
        $probe = $st.Active[$i]
        if ($probe.IsDone) {
            Set-PortRow $st $probe
            $st.Active.RemoveAt($i)
            $st.Done++
        }
    }
    while ($st.Active.Count -lt $st.Parallel -and $st.Queue.Count -gt 0) {
        $probe = $st.Queue.Dequeue()
        $probe.Tag.Cells[2].Value = 'prüft …'
        $probe.Start($st.Ip, $st.TimeoutMs)
        $st.Active.Add($probe)
    }
    Update-PortSummary $st
    if ($st.Done -ge $st.Total) { Stop-PortCheck $st }
}

function Copy-PortResults {
    param($st)
    if ($st.Grid.Rows.Count -eq 0) { Show-Toast -Title 'Nichts zu kopieren' -Message 'Erst eine Prüfung starten.' -Kind Warn; return }
    $sb = [Text.StringBuilder]::new()
    $ipText = ''
    if ($st.Ip) { $ipText = ' ({0})' -f $st.Ip }
    [void]$sb.AppendLine(('Portcheck {0}{1}  ·  {2:dd.MM.yyyy HH:mm}' -f $st.HostName, $ipText, (Get-Date)))
    foreach ($row in $st.Grid.Rows) {
        [void]$sb.AppendLine(('  {0,5}/tcp  {1,-22} {2,-14} {3}' -f $row.Cells[0].Value, $row.Cells[1].Value, $row.Cells[2].Value, $row.Cells[3].Value))
    }
    Set-ClipboardText -Text $sb.ToString().TrimEnd()
    Show-Toast -Title 'Portcheck kopiert' -Message $st.Summary.Text -Kind Ok
}

function Show-PortWindow {
    param([string]$HostName = '', [string]$Ports = '', [switch]$AutoStart, [switch]$FromClipboard)
    if (-not $HostName -and $FromClipboard) { $HostName = Get-ClipboardHost }
    $presets = @(Get-Cfg 'PortVorlagen' @() | Where-Object { $_ -and $_.Name })
    if (-not $Ports -and $presets.Count) { $Ports = [string]$presets[0].Ports }
    $theme = $script:Theme

    $f = New-DarkForm -Title 'VER-IT  ·  Portcheck' -Width 720 -Height 500 -Resizable
    $f.MinimumSize = [Drawing.Size]::new((Px 620), (Px 380))
    $st = @{ Form = $f; Running = $false; AutoStart = [bool]($AutoStart -and $HostName); Presets = $presets; Total = 0; Done = 0 }
    $f.Tag = $st

    $bar = New-ToolbarTable -Columns @('42%', '58%', 180, 'auto', 'auto')
    $cbHost = New-HostCombo -History $script:State.PortVerlauf -Text $HostName
    $tbPorts = New-TextBox -Text $Ports -Cue 'Ports: 443, 3389, 5060-5062, rdp …'
    $presetNames = @('Vorlage …') + @($presets | ForEach-Object { [string]$_.Name })
    $cbPreset = New-DropDown -Items $presetNames -Width 170
    $cbPreset.SelectedIndex = 0
    $btn = New-Button -Text 'Prüfen' -Primary -Width 96
    $btnCopy = New-Button -Text 'Kopieren' -Width 92
    Add-ToolbarControl $bar $cbHost 0 'Left,Right'
    Add-ToolbarControl $bar $tbPorts 1 'Left,Right'
    Add-ToolbarControl $bar $cbPreset 2 'Left,Right'
    Add-ToolbarControl $bar $btn 3
    Add-ToolbarControl $bar $btnCopy 4 -Last

    $gridWrap = [Windows.Forms.Panel]::new()
    $gridWrap.Dock = [Windows.Forms.DockStyle]::Fill
    $gridWrap.BackColor = $theme.Bg
    $gridWrap.Padding = [Windows.Forms.Padding]::new((Px 12), (Px 6), (Px 12), 0)
    $grid = New-DarkGrid -Columns @(@('Port', 12), @('Dienst', 34), @('Status', 20), @('Zeit / Info', 34))
    $gridWrap.Controls.Add($grid)

    $bottom = [Windows.Forms.Panel]::new()
    $bottom.Dock = [Windows.Forms.DockStyle]::Bottom
    $bottom.Height = Px 74
    $bottom.BackColor = $theme.Bg
    $bottom.Padding = [Windows.Forms.Padding]::new((Px 14), (Px 6), (Px 14), (Px 8))
    $summary = [Windows.Forms.Label]::new()
    $summary.Dock = [Windows.Forms.DockStyle]::Top
    $summary.Height = Px 26
    $summary.Font = $script:Fonts.Bold
    $summary.ForeColor = $theme.Muted
    $summary.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
    $summary.Text = 'Bereit. Host und Ports eingeben, Enter startet die Prüfung.'
    $hint = [Windows.Forms.Label]::new()
    $hint.Dock = [Windows.Forms.DockStyle]::Fill
    $hint.Font = $script:Fonts.Small
    $hint.ForeColor = $theme.Muted
    $hint.Text = 'TCP-Verbindungstest. "gefiltert" = keine Antwort innerhalb des Timeouts (Firewall verwirft). UDP-Dienste wie SIP/RTP über UDP oder NTP lassen sich so nicht prüfen.'
    $bottom.Controls.Add($hint)
    $bottom.Controls.Add($summary)

    $f.Controls.Add($gridWrap)
    $f.Controls.Add($bottom)
    $f.Controls.Add($bar)

    $timer = [Windows.Forms.Timer]::new()
    $timer.Interval = 50
    $timer.Tag = $st
    $timer.add_Tick({
        param($s, $e)
        $st = $s.Tag
        try { Step-PortCheck $st } catch {
            Write-Log ('Portcheck: {0}' -f $_.Exception.Message) 'ERROR'
            Stop-PortCheck $st -Silent
            $st.Summary.Text = 'Fehler: {0}' -f $_.Exception.Message
            $st.Summary.ForeColor = $script:Theme.Bad
        }
    })

    $st.Host = $cbHost; $st.Ports = $tbPorts; $st.Button = $btn; $st.Grid = $grid
    $st.Summary = $summary; $st.Timer = $timer
    $st.Queue = [Collections.Generic.Queue[object]]::new()
    $st.Active = [Collections.Generic.List[object]]::new()

    $cbPreset.add_SelectedIndexChanged({
        param($s, $e)
        if ($s.SelectedIndex -le 0) { return }
        $st = $s.FindForm().Tag
        $st.Ports.Text = [string]$st.Presets[$s.SelectedIndex - 1].Ports
    })
    $btn.add_Click({ param($s, $e) Invoke-Guarded { Start-PortCheck $s.FindForm().Tag } 'Portcheck' })
    $btnCopy.add_Click({ param($s, $e) Invoke-Guarded { Copy-PortResults $s.FindForm().Tag } 'Portcheck' })
    $f.AcceptButton = $btn
    $f.add_Shown({
        param($s, $e)
        $st = $s.Tag
        if ($st.Host.Text) { [void]$st.Ports.Focus() } else { [void]$st.Host.Focus() }
        if ($st.AutoStart) { Invoke-Guarded { Start-PortCheck $st } 'Portcheck' }
    })
    $f.add_FormClosed({
        param($s, $e)
        $st = $s.Tag
        $st.Running = $false
        try { $st.Timer.Stop(); $st.Timer.Dispose() } catch { }
        foreach ($probe in @($st.Active)) { try { $probe.Cancel() } catch { } }
    })
    $f.Show()
    $f.Activate()
}
#endregion

#region Schnellstart (Suchpalette)
function New-Entry {
    param(
        [string]$Id, [string]$Group, [string]$Title, [string]$Sub = '', [string]$Badge = '',
        [int]$Glyph = 0, [scriptblock]$Run, $Data = $null, [string]$Extra = '', [switch]$Paste, [switch]$Top
    )
    return @{
        Id = $Id; Group = $Group; Title = $Title; Sub = $Sub; Badge = $Badge; Glyph = $Glyph
        Run = $Run; Data = $Data; Paste = [bool]$Paste; Top = [bool]$Top
        Search = ('{0} {1} {2} {3}' -f $Title, $Sub, $Badge, $Extra).ToLowerInvariant()
        Uses = [int]$script:State.Nutzung[$Id]
    }
}

function Get-HotkeyBadge {
    param([string]$Name, [string]$Default = 'Tool')
    $t = $script:App.HotkeyText[$Name]
    if ($t) { return $t }
    return $Default
}

function Get-PaletteEntries {
    $list = [Collections.Generic.List[object]]::new()
    $ip = Get-PrimaryIp
    $ipSub = 'keine aktive Verbindung'
    if ($ip) { $ipSub = $ip }
    $defaultPw = ([string](Get-Cfg 'Passwort.Standardprofil' 'Stark')) -replace '\s', ''

    $list.Add((New-Entry -Id 'tool:ip' -Group 'Tool' -Title 'IP-Info anzeigen' -Sub 'Rechner, IPv4, Gateway, DNS, MAC, öffentliche IP' -Badge (Get-HotkeyBadge 'IpInfo') -Glyph 0xE774 -Extra 'netzwerk adresse' -Run { Show-IpInfo }))
    $list.Add((New-Entry -Id 'tool:ipcopy' -Group 'Tool' -Title 'Eigene IP kopieren' -Sub $ipSub -Badge 'Tool' -Glyph 0xE8C8 -Extra 'ip adresse' -Run { Copy-PrimaryIp }))
    $list.Add((New-Entry -Id 'tool:pubip' -Group 'Tool' -Title 'Öffentliche IP kopieren' -Sub 'WAN-Adresse dieses Anschlusses' -Badge 'Tool' -Glyph 0xE774 -Extra 'wan extern public' -Run { Copy-PublicIp }))
    foreach ($key in $script:PwProfile.Keys) {
        $prof = $script:PwProfile[$key]
        switch ($prof.Modus) {
            'Woerter' { $desc = 'Wörter + Zahl + Zeichen, gut am Telefon durchzugeben' }
            'PIN'     { $desc = '{0} Ziffern' -f $prof.Laenge }
            default {
                $desc = '{0} Zeichen' -f $prof.Laenge
                if (-not $prof.Sonder) { $desc += ', ohne Sonderzeichen' }
            }
        }
        $badge = 'Passwort'
        if ($key -eq $defaultPw) { $badge = Get-HotkeyBadge 'Passwort' 'Passwort' }
        $list.Add((New-Entry -Id ('tool:pw:' + $key) -Group 'Tool' -Title ('Passwort kopieren: {0}' -f $prof.Name) -Sub $desc -Badge $badge -Glyph 0xE8D7 -Data $key -Extra 'pw kennwort generator' -Run { param($en) Copy-NewPassword -ProfileName $en.Data }))
    }
    $list.Add((New-Entry -Id 'tool:pwgen' -Group 'Tool' -Title 'Passwort-Generator öffnen' -Sub 'Profil, Länge, Zeichensätze, Buchstabiertafel' -Badge 'Tool' -Glyph 0xE8D7 -Extra 'pw kennwort' -Run { Show-PasswordWindow }))
    $list.Add((New-Entry -Id 'tool:ping' -Group 'Tool' -Title 'Ping' -Sub 'Dauerping mit Grafik und Statistik  ·  Tipp: ping <host>' -Badge (Get-HotkeyBadge 'Ping') -Glyph 0xE701 -Run { Show-PingWindow -FromClipboard }))
    $list.Add((New-Entry -Id 'tool:port' -Group 'Tool' -Title 'Portcheck' -Sub 'TCP-Ports prüfen  ·  Tipp: port <host> 443,3389' -Badge (Get-HotkeyBadge 'Portcheck') -Glyph 0xE839 -Run { Show-PortWindow -FromClipboard }))
    $list.Add((New-Entry -Id 'tool:ncpa' -Group 'Tool' -Title 'Netzwerkverbindungen öffnen' -Sub 'ncpa.cpl' -Badge 'Windows' -Glyph 0xE839 -Extra 'adapter' -Run { Start-Process -FilePath 'ncpa.cpl' }))
    $list.Add((New-Entry -Id 'tool:config' -Group 'Tool' -Title 'Konfiguration bearbeiten' -Sub $script:ConfigPath -Badge 'Einstellungen' -Glyph 0xE70F -Extra 'kunden textbausteine hotkeys' -Run { Open-ConfigEditor }))
    $list.Add((New-Entry -Id 'tool:reload' -Group 'Tool' -Title 'Konfiguration neu laden' -Badge 'Einstellungen' -Glyph 0xE72C -Run { Invoke-ConfigReload }))
    $list.Add((New-Entry -Id 'tool:info' -Group 'Tool' -Title 'Hotkeys & Info' -Sub ('Version {0}' -f $script:AppVersion) -Badge 'Info' -Glyph 0xE765 -Extra 'hilfe tastenkombination' -Run { Show-InfoWindow }))
    $list.Add((New-Entry -Id 'tool:quit' -Group 'Tool' -Title 'Tray-Tool beenden' -Badge 'Tool' -Glyph 0xE7E8 -Extra 'exit schließen' -Run { Stop-App }))

    foreach ($t in @(Get-Cfg 'Textbausteine' @())) {
        if (-not $t -or -not $t.Name) { continue }
        $cat = [string]$t.Kategorie
        $badge = 'Text'
        if ($cat) { $badge = $cat }
        $list.Add((New-Entry -Id ('text:{0}:{1}' -f $cat, $t.Name) -Group 'Text' -Title ([string]$t.Name) -Sub (Get-Preview ([string]$t.Text) 110) -Badge $badge -Glyph 0xE77F -Data $t -Extra 'textbaustein' -Paste -Run {
            param($en, $target)
            Invoke-TextOutput -Text ([string]$en.Data.Text) -Target $target -Label ([string]$en.Data.Name)
        }))
    }

    foreach ($k in @(Get-Cfg 'Kunden' @())) {
        if (-not $k) { continue }
        $kName = [string]$k.Name
        $kShort = [string]$k.Kuerzel
        $kId = $kShort
        if (-not $kId) { $kId = $kName }
        foreach ($a in @($k.Aktionen)) {
            if (-not $a -or -not $a.Name) { continue }
            $typ = ([string]$a.Typ).ToLowerInvariant()
            $badge = 'Kunde'
            if ($kShort) { $badge = $kShort }
            $list.Add((New-Entry -Id ('kunde:{0}:{1}' -f $kId, $a.Name) -Group 'Kunde' -Title ('{0}  ›  {1}' -f $kName, $a.Name) -Sub ('{0}  ·  {1}' -f (Get-ActionTypeLabel $typ), $a.Ziel) -Badge $badge -Glyph (Get-ActionGlyph $typ) -Data @{ Kunde = $k; Aktion = $a } -Extra ('{0} {1} kunde' -f $kShort, $typ) -Paste:($typ -eq 'text') -Run {
                param($en, $target)
                Invoke-CustomerAction -Kunde $en.Data.Kunde -Aktion $en.Data.Aktion -Target $target
            }))
        }
    }
    return $list
}

function Get-DynamicEntries {
    param([string]$Query)
    $out = [Collections.Generic.List[object]]::new()
    $q = $Query.Trim()
    if ($q -match '^ping\s+(\S+)$') {
        $target = $Matches[1]
        $out.Add((New-Entry -Id 'dyn:ping' -Group 'Tool' -Title ('Ping  →  {0}' -f $target) -Sub 'Ping-Fenster öffnen und sofort starten' -Badge 'Befehl' -Glyph 0xE701 -Data $target -Top -Run { param($en) Show-PingWindow -HostName $en.Data -AutoStart }))
    } elseif ($q -match '^(?:port|ports|pc)\s+(\S+)(?:\s+(.+))?$') {
        $target = $Matches[1]
        $ports = [string]$Matches[2]
        $sub = 'Ports aus der ersten Vorlage'
        if ($ports) { $sub = 'Ports: ' + $ports }
        $out.Add((New-Entry -Id 'dyn:port' -Group 'Tool' -Title ('Portcheck  →  {0}' -f $target) -Sub $sub -Badge 'Befehl' -Glyph 0xE839 -Data @{ Host = $target; Ports = $ports } -Top -Run { param($en) Show-PortWindow -HostName $en.Data.Host -Ports $en.Data.Ports -AutoStart }))
    } elseif ($q -match '^rdp\s+(\S+)$') {
        $target = $Matches[1]
        $out.Add((New-Entry -Id 'dyn:rdp' -Group 'Tool' -Title ('RDP  →  {0}' -f $target) -Sub 'Remotedesktopverbindung öffnen' -Badge 'Befehl' -Glyph 0xE7F4 -Data $target -Top -Run { param($en) Start-Process -FilePath 'mstsc.exe' -ArgumentList ('/v:' + $en.Data) }))
    } elseif ($q -match '^(?:pw|passwort|kennwort)(?:\s+(\d{1,3}))?$') {
        $len = 0
        if ($Matches[1]) { $len = [Math]::Max(4, [Math]::Min(128, [int]$Matches[1])) }
        $title = 'Passwort kopieren (Standardprofil)'
        if ($len) { $title = 'Passwort mit {0} Zeichen kopieren' -f $len }
        $out.Add((New-Entry -Id 'dyn:pw' -Group 'Tool' -Title $title -Sub 'Kryptografisch zufällig, landet nicht im Zwischenablageverlauf' -Badge 'Befehl' -Glyph 0xE8D7 -Data $len -Top -Run { param($en) Copy-NewPassword -Length ([int]$en.Data) }))
    } elseif ($q -match '^https?://\S+$') {
        $out.Add((New-Entry -Id 'dyn:url' -Group 'Tool' -Title ('Öffnen  →  {0}' -f $q) -Sub 'Im Standardbrowser öffnen' -Badge 'Befehl' -Glyph 0xE774 -Data $q -Top -Run { param($en) Start-Process -FilePath $en.Data }))
    } elseif ($q -match '^\\\\\S+') {
        $out.Add((New-Entry -Id 'dyn:path' -Group 'Tool' -Title ('Öffnen  →  {0}' -f $q) -Sub 'Im Explorer öffnen' -Badge 'Befehl' -Glyph 0xE8B7 -Data $q -Top -Run { param($en) Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $en.Data) }))
    }
    if ($out.Count -eq 0 -and (Test-HostLike $q)) {
        $out.Add((New-Entry -Id 'dyn:hping' -Group 'Tool' -Title ('Ping  →  {0}' -f $q) -Badge 'Befehl' -Glyph 0xE701 -Data $q -Run { param($en) Show-PingWindow -HostName $en.Data -AutoStart }))
        $out.Add((New-Entry -Id 'dyn:hport' -Group 'Tool' -Title ('Portcheck  →  {0}' -f $q) -Badge 'Befehl' -Glyph 0xE839 -Data $q -Run { param($en) Show-PortWindow -HostName $en.Data -AutoStart }))
        $out.Add((New-Entry -Id 'dyn:hrdp' -Group 'Tool' -Title ('RDP  →  {0}' -f $q) -Badge 'Befehl' -Glyph 0xE7F4 -Data $q -Run { param($en) Start-Process -FilePath 'mstsc.exe' -ArgumentList ('/v:' + $en.Data) }))
    }
    return $out
}

function Update-PaletteResults {
    $p = $script:Palette
    if (-not $p) { return }
    $raw = $p.TextBox.Text.Trim()
    $query = $raw.ToLowerInvariant()
    $terms = @($query -split '\s+' | Where-Object { $_ })
    switch ($p.Mode) {
        'Kunden' { $groups = @('Kunde') }
        'Text'   { $groups = @('Text') }
        'Tools'  { $groups = @('Tool') }
        default  { $groups = @('Tool', 'Text', 'Kunde') }
    }

    $scored = [Collections.Generic.List[object]]::new()
    $index = 0
    foreach ($en in $p.Entries) {
        $index++
        if ($groups -notcontains $en.Group) { continue }
        $score = 0
        if ($terms.Count -gt 0) {
            $hit = $true
            foreach ($t in $terms) { if ($en.Search.IndexOf($t, [StringComparison]::Ordinal) -lt 0) { $hit = $false; break } }
            if (-not $hit) { continue }
            $title = $en.Title.ToLowerInvariant()
            if ($title.StartsWith($query)) { $score += 100 } elseif ($title.Contains($query)) { $score += 60 }
            foreach ($t in $terms) { if ($title.Contains($t)) { $score += 10 } }
        }
        $score += [Math]::Min([int]$en.Uses, 25) * 2
        $scored.Add([pscustomobject]@{ Entry = $en; Score = $score; Index = $index })
    }
    $ranked = @($scored | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Index'; Descending = $false } | Select-Object -First 60 | ForEach-Object { $_.Entry })

    $final = [Collections.Generic.List[object]]::new()
    if ($raw -and ($p.Mode -eq 'Alle' -or $p.Mode -eq 'Tools')) {
        $dyn = @(Get-DynamicEntries $raw)
        foreach ($d in $dyn) { if ($d.Top) { $final.Add($d) } }
        foreach ($r in $ranked) { $final.Add($r) }
        foreach ($d in $dyn) { if (-not $d.Top) { $final.Add($d) } }
    } else {
        foreach ($r in $ranked) { $final.Add($r) }
    }

    $list = $p.List
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        foreach ($en in $final) {
            $glyph = ''
            if ($en.Glyph -gt 0 -and $script:Fonts.GlyphUi) { $glyph = [string][char]$en.Glyph }
            [void]$list.Items.Add([VerIt.PaletteItem]::new([string]$en.Title, [string]$en.Sub, [string]$en.Badge, $glyph, $en))
        }
        if ($list.Items.Count -eq 0) {
            switch ($p.Mode) {
                'Kunden' { $tip = 'Kunden legst du unter Einstellungen > Konfiguration bearbeiten an.' }
                'Text'   { $tip = 'Textbausteine legst du unter Einstellungen > Konfiguration bearbeiten an.' }
                default  { $tip = 'Befehle: ping <host>  ·  port <host> 443,3389  ·  rdp <host>  ·  pw 20' }
            }
            [void]$list.Items.Add([VerIt.PaletteItem]::new('Keine Treffer', $tip, '', '', $null))
        } else {
            $list.SelectedIndex = 0
        }
    } finally {
        $list.EndUpdate()
    }
}

function Set-PaletteMode {
    param([string]$Mode)
    $p = $script:Palette
    $p.Mode = $Mode
    foreach ($name in @($p.Tabs.Keys)) {
        $lbl = $p.Tabs[$name]
        if ($name -eq $Mode) { $lbl.BackColor = $script:Theme.Accent; $lbl.ForeColor = [Drawing.Color]::White }
        else { $lbl.BackColor = $script:Theme.Surface2; $lbl.ForeColor = $script:Theme.Muted }
    }
    Update-PaletteResults
}

function Switch-PaletteMode {
    param([switch]$Back)
    $modes = $script:PaletteModes
    $i = [Array]::IndexOf($modes, $script:Palette.Mode)
    if ($Back) { $i = ($i - 1 + $modes.Count) % $modes.Count } else { $i = ($i + 1) % $modes.Count }
    Set-PaletteMode $modes[$i]
}

function Hide-Palette {
    $p = $script:Palette
    if ($p -and $p.Form.Visible) { $p.Form.Hide() }
}

function Show-Palette {
    param([string]$Mode = 'Alle', [switch]$FromHotkey)
    $p = $script:Palette
    if ($p.Form.Visible) {
        if ($p.Mode -eq $Mode) { Hide-Palette; return }
        Set-PaletteMode $Mode
        [void]$p.TextBox.Focus()
        return
    }
    $p.Target = [IntPtr]::Zero
    if ($FromHotkey) { $p.Target = $script:App.LastForeground }
    $p.Entries = @(Get-PaletteEntries)
    $p.Suppress = $true
    $p.TextBox.Text = ''
    $p.Suppress = $false
    Set-PaletteMode $Mode
    $wa = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position).WorkingArea
    $x = $wa.Left + [int](($wa.Width - $p.Form.Width) / 2)
    $y = $wa.Top + [int]($wa.Height * 0.2)
    $p.Form.Location = [Drawing.Point]::new($x, $y)
    $p.Form.Show()
    $p.Form.Activate()
    [void][VerIt.Native]::SetForegroundWindow($p.Form.Handle)
    [void]$p.TextBox.Focus()
}

function Invoke-PaletteSelection {
    $p = $script:Palette
    $item = $p.List.SelectedItem
    if ($null -eq $item -or $null -eq $item.Payload) { return }
    $en = $item.Payload
    $target = $p.Target
    if (-not ([string]$en.Id).StartsWith('dyn:')) {
        $script:State.Nutzung[$en.Id] = 1 + [int]$script:State.Nutzung[$en.Id]
        Save-State
    }
    $p.Busy = $true
    try {
        if (-not $en.Paste) { Hide-Palette }
        & $en.Run $en $target
    } finally {
        $p.Busy = $false
        Hide-Palette
    }
}

function Initialize-Palette {
    $theme = $script:Theme
    $rows = 8
    $rowH = Px 48
    $headH = Px 60
    $footH = Px 32

    $f = [Windows.Forms.Form]::new()
    $f.Text = 'VER-IT Schnellstart'
    $f.FormBorderStyle = [Windows.Forms.FormBorderStyle]::None
    $f.ShowInTaskbar = $false
    $f.TopMost = $true
    $f.StartPosition = [Windows.Forms.FormStartPosition]::Manual
    $f.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $f.BackColor = $theme.Accent
    $f.Padding = [Windows.Forms.Padding]::new(1)
    $f.Icon = $script:FormIcon
    $f.Font = $script:Fonts.Base
    $f.ClientSize = [Drawing.Size]::new((Px 700), ($headH + 1 + $rows * $rowH + $footH + 2))
    $f.add_HandleCreated({ param($s, $e) [VerIt.Native]::RoundCorners($s.Handle) })

    $body = [Windows.Forms.Panel]::new()
    $body.Dock = [Windows.Forms.DockStyle]::Fill
    $body.BackColor = $theme.Surface

    $head = [Windows.Forms.Panel]::new()
    $head.Dock = [Windows.Forms.DockStyle]::Top
    $head.Height = $headH
    $head.BackColor = $theme.Surface
    $tb = [Windows.Forms.TextBox]::new()
    $tb.BorderStyle = [Windows.Forms.BorderStyle]::None
    $tb.BackColor = $theme.Surface
    $tb.ForeColor = $theme.Text
    $tb.Font = $script:Fonts.Big
    $tb.Dock = [Windows.Forms.DockStyle]::Fill
    $th = $tb.PreferredHeight
    $padTop = [int](($headH - $th) / 2)
    $head.Padding = [Windows.Forms.Padding]::new((Px 14), $padTop, (Px 16), [Math]::Max(0, $headH - $th - $padTop))
    $glyph = [Windows.Forms.Label]::new()
    $glyph.Dock = [Windows.Forms.DockStyle]::Left
    $glyph.Width = Px 36
    $glyph.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
    $glyph.ForeColor = $theme.Accent
    $glyph.BackColor = $theme.Surface
    if ($script:Fonts.GlyphUi) { $glyph.Font = $script:Fonts.GlyphUi; $glyph.Text = [string][char]0xE721 } else { $glyph.Font = $script:Fonts.Big; $glyph.Text = '>' }
    $head.Controls.Add($tb)
    $head.Controls.Add($glyph)
    $tb.Tag = 'Suchen ... oder Befehl: ping 10.0.0.1  ·  port host 443  ·  rdp host  ·  pw 20'
    $tb.add_HandleCreated({ param($s, $e) [VerIt.Native]::SetCueBanner($s.Handle, [string]$s.Tag) })

    $sep = [Windows.Forms.Panel]::new()
    $sep.Dock = [Windows.Forms.DockStyle]::Top
    $sep.Height = 1
    $sep.BackColor = $theme.Border

    $list = [VerIt.PaletteList]::new()
    $list.Dock = [Windows.Forms.DockStyle]::Fill
    $list.BackColor = $theme.Surface
    $list.ForeColor = $theme.Text
    $list.ItemHeight = [Math]::Min(255, $rowH)
    $list.UiScale = [single]$script:Scale
    $list.TitleFont = $script:Fonts.Item
    $list.SubFont = $script:Fonts.Small
    $list.BadgeFont = $script:Fonts.Small
    $list.GlyphFont = $script:Fonts.GlyphUi
    $list.RowBack = $theme.Surface
    $list.RowSelected = $theme.Hover
    $list.Accent = $theme.Accent
    $list.TitleColor = $theme.Text
    $list.SubColor = $theme.Muted
    $list.BadgeBack = $theme.Surface2
    $list.add_HandleCreated({ param($s, $e) [VerIt.Native]::DarkScrollbars($s.Handle) })

    $foot = [Windows.Forms.FlowLayoutPanel]::new()
    $foot.Dock = [Windows.Forms.DockStyle]::Bottom
    $foot.Height = $footH
    $foot.BackColor = $theme.Surface2
    $foot.WrapContents = $false
    $foot.Padding = [Windows.Forms.Padding]::new((Px 10), (Px 6), (Px 10), 0)
    $tabs = @{}
    foreach ($mode in $script:PaletteModes) {
        $l = [Windows.Forms.Label]::new()
        $l.AutoSize = $true
        $l.Text = $mode
        $l.Tag = $mode
        $l.Font = $script:Fonts.Small
        $l.Padding = [Windows.Forms.Padding]::new((Px 8), (Px 2), (Px 8), (Px 2))
        $l.Margin = [Windows.Forms.Padding]::new(0, 0, (Px 4), 0)
        $l.Cursor = [Windows.Forms.Cursors]::Hand
        $l.add_Click({ param($s, $e) Invoke-Guarded { Set-PaletteMode ([string]$s.Tag); [void]$script:Palette.TextBox.Focus() } 'Schnellstart' })
        $foot.Controls.Add($l)
        $tabs[$mode] = $l
    }
    $hint = [Windows.Forms.Label]::new()
    $hint.AutoSize = $true
    $hint.Font = $script:Fonts.Small
    $hint.ForeColor = $theme.Muted
    $hint.Text = 'Tab Bereich  ·  ↑↓ Auswahl  ·  Enter ausführen  ·  Esc schließen'
    $hint.Margin = [Windows.Forms.Padding]::new((Px 18), (Px 2), 0, 0)
    $foot.Controls.Add($hint)

    $body.Controls.Add($list)
    $body.Controls.Add($sep)
    $body.Controls.Add($head)
    $body.Controls.Add($foot)
    $f.Controls.Add($body)

    $script:Palette = @{
        Form = $f; TextBox = $tb; List = $list; Tabs = $tabs; Mode = 'Alle'
        Target = [IntPtr]::Zero; Entries = @(); Busy = $false; Suppress = $false
    }

    $navKeys = [Windows.Forms.Keys[]]@('Tab', 'Up', 'Down', 'Return', 'Escape', 'PageUp', 'PageDown')
    $script:Palette.NavKeys = $navKeys
    $tb.add_PreviewKeyDown({ param($s, $e) if ($script:Palette.NavKeys -contains $e.KeyCode) { $e.IsInputKey = $true } })
    $tb.add_TextChanged({ param($s, $e) if (-not $script:Palette.Suppress) { Invoke-Guarded { Update-PaletteResults } 'Schnellstart' } })
    $tb.add_KeyDown({
        param($s, $e)
        $keys = [Windows.Forms.Keys]
        $l = $script:Palette.List
        $code = $e.KeyCode
        if ($code -eq $keys::Down -or $code -eq $keys::Up -or $code -eq $keys::PageDown -or $code -eq $keys::PageUp) {
            $e.SuppressKeyPress = $true
            $e.Handled = $true
            if ($l.Items.Count -gt 0) {
                $step = 1
                if ($code -eq $keys::PageDown -or $code -eq $keys::PageUp) { $step = 7 }
                if ($code -eq $keys::Up -or $code -eq $keys::PageUp) { $step = -$step }
                $l.SelectedIndex = [Math]::Max(0, [Math]::Min($l.Items.Count - 1, $l.SelectedIndex + $step))
            }
        } elseif ($code -eq $keys::Return) {
            $e.SuppressKeyPress = $true
            $e.Handled = $true
            Invoke-Guarded { Invoke-PaletteSelection } 'Schnellstart'
        } elseif ($code -eq $keys::Escape) {
            $e.SuppressKeyPress = $true
            $e.Handled = $true
            Hide-Palette
        } elseif ($code -eq $keys::Tab) {
            $e.SuppressKeyPress = $true
            $e.Handled = $true
            Invoke-Guarded { Switch-PaletteMode -Back:$e.Shift } 'Schnellstart'
        } elseif ($code -eq $keys::Back -and $s.TextLength -eq 0 -and $script:Palette.Mode -ne 'Alle') {
            $e.SuppressKeyPress = $true
            Invoke-Guarded { Set-PaletteMode 'Alle' } 'Schnellstart'
        }
    })
    $list.add_MouseMove({
        param($s, $e)
        $i = $s.IndexFromPoint($e.Location)
        if ($i -ge 0 -and $i -ne $s.SelectedIndex) { $s.SelectedIndex = $i }
    })
    $list.add_MouseClick({ param($s, $e) Invoke-Guarded { Invoke-PaletteSelection } 'Schnellstart' })
    $f.add_Deactivate({ param($s, $e) if (-not $script:Palette.Busy) { $s.Hide() } })
}
#endregion

#region Tray-Menü
function New-ContextMenu {
    [Windows.Forms.ToolStripManager]::Renderer = [VerIt.DarkRenderer]::new()
    $m = [Windows.Forms.ContextMenuStrip]::new()
    $m.Font = $script:Fonts.Base
    $m.ImageScalingSize = [Drawing.Size]::new((Px 16), (Px 16))
    $m.ShowImageMargin = $true
    $m.add_Opening({ param($s, $e) Invoke-Guarded { Update-MenuDynamic } 'Menü' })
    return $m
}

function Add-MenuItem {
    param($Parent, [string]$Text, [scriptblock]$OnClick = $null, $Tag = $null, [int]$Glyph = 0, [string]$Keys = '')
    $mi = [Windows.Forms.ToolStripMenuItem]::new($Text)
    if ($null -ne $Tag) { $mi.Tag = $Tag }
    if ($Glyph -gt 0) { $img = Get-GlyphImage $Glyph; if ($img) { $mi.Image = $img } }
    if ($Keys) { $mi.ShortcutKeyDisplayString = $Keys }
    if ($OnClick) { $mi.add_Click($OnClick) }
    Add-MenuChild $Parent $mi
    return $mi
}

function Add-MenuChild {
    param($Parent, $Item)
    if ($Parent -is [Windows.Forms.ToolStripMenuItem]) {
        $Parent.DropDown.Font = $script:Fonts.Base
        $Parent.DropDown.ImageScalingSize = [Drawing.Size]::new((Px 16), (Px 16))
        [void]$Parent.DropDownItems.Add($Item)
    } else {
        [void]$Parent.Items.Add($Item)
    }
}

function Add-MenuSeparator {
    param($Parent)
    Add-MenuChild $Parent ([Windows.Forms.ToolStripSeparator]::new())
}

function Add-MenuNote {
    param($Parent, [string]$Text)
    $mi = [Windows.Forms.ToolStripMenuItem]::new($Text)
    $mi.Enabled = $false
    Add-MenuChild $Parent $mi
}

function Update-TrayMenu {
    $m = $script:Menu
    $m.SuspendLayout()
    try {
        $m.Items.Clear()
        $hk = $script:App.HotkeyText

        $header = [Windows.Forms.ToolStripLabel]::new('VER-IT  ·  Tray-Tool')
        $header.Tag = 'header'
        $header.Font = $script:Fonts.Bold
        $header.Margin = [Windows.Forms.Padding]::new((Px 4), (Px 6), 0, (Px 4))
        [void]$m.Items.Add($header)

        $script:App.MenuIp = Add-MenuItem $m 'IP wird ermittelt …' -Glyph 0xE8C8 -OnClick { param($s, $e) Invoke-Guarded { Copy-PrimaryIp } 'IP kopieren' }
        Add-MenuSeparator $m

        [void](Add-MenuItem $m 'Schnellstart …' -Glyph 0xE721 -Keys $hk['Schnellstart'] -OnClick { param($s, $e) Invoke-Guarded { Show-Palette -Mode 'Alle' } 'Schnellstart' })
        [void](Add-MenuItem $m 'IP-Info …' -Glyph 0xE774 -Keys $hk['IpInfo'] -OnClick { param($s, $e) Invoke-Guarded { Show-IpInfo } 'IP-Info' })

        $pw = Add-MenuItem $m 'Passwort' -Glyph 0xE8D7 -Keys $hk['Passwort']
        foreach ($key in $script:PwProfile.Keys) {
            $prof = $script:PwProfile[$key]
            $label = $prof.Name
            if ($prof.Modus -ne 'Woerter') { $label = '{0}  ({1})' -f $prof.Name, $prof.Laenge }
            [void](Add-MenuItem $pw $label -Tag $key -OnClick { param($s, $e) Invoke-Guarded { Copy-NewPassword -ProfileName ([string]$s.Tag) } 'Passwort' })
        }
        Add-MenuSeparator $pw
        [void](Add-MenuItem $pw 'Generator …' -OnClick { param($s, $e) Invoke-Guarded { Show-PasswordWindow } 'Passwort-Generator' })

        [void](Add-MenuItem $m 'Ping …' -Glyph 0xE701 -Keys $hk['Ping'] -OnClick { param($s, $e) Invoke-Guarded { Show-PingWindow -FromClipboard } 'Ping' })
        [void](Add-MenuItem $m 'Portcheck …' -Glyph 0xE839 -Keys $hk['Portcheck'] -OnClick { param($s, $e) Invoke-Guarded { Show-PortWindow -FromClipboard } 'Portcheck' })
        Add-MenuSeparator $m

        $tbm = Add-MenuItem $m 'Textbausteine' -Glyph 0xE77F -Keys $hk['Textbausteine']
        $snippets = @(Get-Cfg 'Textbausteine' @() | Where-Object { $_ -and $_.Name })
        if ($snippets.Count -eq 0) { Add-MenuNote $tbm '(noch keine – in der Konfiguration anlegen)' }
        $groups = @($snippets | Group-Object -Property { [string]$_.Kategorie })
        foreach ($grp in $groups) {
            $parent = $tbm
            if ($groups.Count -gt 1) {
                $catName = $grp.Name
                if (-not $catName) { $catName = 'Allgemein' }
                $parent = Add-MenuItem $tbm $catName
            }
            foreach ($t in $grp.Group) {
                [void](Add-MenuItem $parent ([string]$t.Name) -Tag $t -OnClick { param($s, $e) Invoke-Guarded { Invoke-TextOutput -Text ([string]$s.Tag.Text) -Label ([string]$s.Tag.Name) } 'Textbaustein' })
            }
        }

        $km = Add-MenuItem $m 'Kunden' -Glyph 0xE716 -Keys $hk['Kunden']
        $customers = @(Get-Cfg 'Kunden' @() | Where-Object { $_ -and $_.Name })
        if ($customers.Count -eq 0) { Add-MenuNote $km '(noch keine – in der Konfiguration anlegen)' }
        foreach ($k in $customers) {
            $label = [string]$k.Name
            if ($k.Kuerzel) { $label = '{0}  ({1})' -f $k.Name, $k.Kuerzel }
            $sub = Add-MenuItem $km $label
            $actions = @($k.Aktionen | Where-Object { $_ -and $_.Name })
            if ($actions.Count -eq 0) { Add-MenuNote $sub '(keine Aktionen)' }
            foreach ($a in $actions) {
                $typ = ([string]$a.Typ).ToLowerInvariant()
                [void](Add-MenuItem $sub ([string]$a.Name) -Glyph (Get-ActionGlyph $typ) -Tag @{ K = $k; A = $a } -OnClick { param($s, $e) Invoke-Guarded { Invoke-CustomerAction -Kunde $s.Tag.K -Aktion $s.Tag.A } 'Kundenaktion' })
            }
        }
        Add-MenuSeparator $m

        $set = Add-MenuItem $m 'Einstellungen' -Glyph 0xE713
        [void](Add-MenuItem $set 'Konfiguration bearbeiten …' -Glyph 0xE70F -OnClick { param($s, $e) Invoke-Guarded { Open-ConfigEditor } 'Konfiguration' })
        [void](Add-MenuItem $set 'Konfiguration neu laden' -Glyph 0xE72C -OnClick { param($s, $e) Invoke-Guarded { Invoke-ConfigReload } 'Konfiguration' })
        [void](Add-MenuItem $set 'Konfigurationsordner öffnen' -Glyph 0xE8B7 -OnClick { param($s, $e) Invoke-Guarded { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $script:DataDir) } 'Konfiguration' })
        [void](Add-MenuItem $set 'Protokoll öffnen' -Glyph 0xE8A5 -OnClick { param($s, $e) Invoke-Guarded { if (Test-Path -LiteralPath $script:LogPath) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $script:LogPath) } else { Show-Toast -Title 'Noch kein Protokoll' -Kind Info } } 'Protokoll' })
        Add-MenuSeparator $set
        $script:App.MenuAutostart = Add-MenuItem $set 'Mit Windows starten' -OnClick { param($s, $e) Invoke-Guarded { Set-Autostart (-not (Test-Autostart)); $s.Checked = Test-Autostart } 'Autostart' }
        Add-MenuSeparator $set
        [void](Add-MenuItem $set 'Hotkeys & Info …' -Glyph 0xE765 -OnClick { param($s, $e) Invoke-Guarded { Show-InfoWindow } 'Info' })

        [void](Add-MenuItem $m 'Beenden' -Glyph 0xE7E8 -OnClick { param($s, $e) Stop-App })
    } finally {
        $m.ResumeLayout()
    }
}

function Update-MenuDynamic {
    $snap = @(Get-NetSnapshot)
    if ($snap.Count -gt 0) {
        $script:App.MenuIp.Text = 'IP {0}   ({1})' -f $snap[0].Ip, $snap[0].Name
        $script:App.MenuIp.ToolTipText = 'Klicken zum Kopieren'
    } else {
        $script:App.MenuIp.Text = 'Keine Netzwerkverbindung'
    }
    $script:App.MenuAutostart.Checked = Test-Autostart
}
#endregion

#region Hotkeys
function ConvertTo-Hotkey {
    param([string]$Spec)
    $mods = 0
    $keyName = $null
    foreach ($raw in ($Spec -split '\+')) {
        $part = $raw.Trim()
        if (-not $part) { continue }
        switch -Regex ($part) {
            '^(strg|ctrl|control)$'   { $mods = $mods -bor 0x2; break }
            '^alt$'                   { $mods = $mods -bor 0x1; break }
            '^(umschalt|shift|hoch)$' { $mods = $mods -bor 0x4; break }
            '^(win|windows)$'         { $mods = $mods -bor 0x8; break }
            default                   { $keyName = $part }
        }
    }
    if (-not $keyName -or $mods -eq 0) { return $null }
    $aliases = @{
        leertaste = 'Space'; space = 'Space'; enter = 'Return'; eingabe = 'Return'; pause = 'Pause'
        druck = 'PrintScreen'; einfg = 'Insert'; entf = 'Delete'; pos1 = 'Home'; ende = 'End'
        bildauf = 'PageUp'; bildab = 'PageDown'; plus = 'Oemplus'; minus = 'OemMinus'
        komma = 'Oemcomma'; punkt = 'OemPeriod'; tab = 'Tab'; esc = 'Escape'
    }
    $lower = $keyName.ToLowerInvariant()
    if ($aliases.ContainsKey($lower)) { $enumName = $aliases[$lower] }
    elseif ($keyName -match '^[0-9]$') { $enumName = 'D' + $keyName }
    elseif ($lower -match '^(?:numpad|num)([0-9])$') { $enumName = 'NumPad' + $Matches[1] }
    else { $enumName = $keyName }
    try { $key = [Windows.Forms.Keys]([Enum]::Parse([Windows.Forms.Keys], $enumName, $true)) } catch { return $null }
    $vk = [int]$key -band 0xFFFF
    if ($vk -eq 0) { return $null }

    $parts = [Collections.Generic.List[string]]::new()
    if ($mods -band 0x2) { $parts.Add('Strg') }
    if ($mods -band 0x1) { $parts.Add('Alt') }
    if ($mods -band 0x4) { $parts.Add('Umschalt') }
    if ($mods -band 0x8) { $parts.Add('Win') }
    $display = $key.ToString()
    if ($key -eq [Windows.Forms.Keys]::Space) { $display = 'Leertaste' }
    elseif ($display -match '^D([0-9])$') { $display = $Matches[1] }
    $parts.Add($display)
    return @{ Mods = $mods; Vk = $vk; Text = ($parts -join '+') }
}

function Register-Hotkeys {
    $script:Hotkeys.UnregisterAll()
    $script:App.HotkeyById = @{}
    $script:App.HotkeyText = @{}
    $script:App.HotkeyStatus = @{}
    $fails = [Collections.Generic.List[string]]::new()
    $id = 0
    foreach ($name in @($script:HotkeyActions.Keys)) {
        $id++
        $def = $script:HotkeyActions[$name]
        $spec = [string](Get-Cfg ('Hotkeys.' + $name) $def.Default)
        if ([string]::IsNullOrWhiteSpace($spec) -or $spec.Trim() -match '^(aus|off|none|-)$') { $script:App.HotkeyStatus[$name] = 'aus'; continue }
        $hk = ConvertTo-Hotkey $spec
        if (-not $hk) {
            $script:App.HotkeyStatus[$name] = 'ungültig'
            $fails.Add(('{0}: "{1}" ist ungültig' -f $def.Label, $spec))
            continue
        }
        $err = $script:Hotkeys.Register($id, [uint32]$hk.Mods, [uint32]$hk.Vk)
        if ($err -eq 0) {
            $script:App.HotkeyById[$id] = $name
            $script:App.HotkeyText[$name] = $hk.Text
            $script:App.HotkeyStatus[$name] = 'aktiv'
        } else {
            $script:App.HotkeyStatus[$name] = 'belegt'
            $fails.Add(('{0}: {1} ist schon von einem anderen Programm belegt' -f $def.Label, $hk.Text))
        }
    }
    $script:App.HotkeyFehler = @($fails)
    foreach ($f in $fails) { Write-Log ('Hotkey: {0}' -f $f) 'WARN' }
}
#endregion

#region Einstellungen, Info, Autostart, Beenden
function Open-ConfigEditor {
    $editor = [string](Get-Cfg 'Editor' 'notepad.exe')
    if (-not $editor) { $editor = 'notepad.exe' }
    Start-Process -FilePath $editor -ArgumentList ('"{0}"' -f $script:ConfigPath)
}

function Invoke-ConfigReload {
    $ok = Import-Config
    if ($ok) {
        Register-Hotkeys
        Update-TrayMenu
        if ($script:App.HotkeyFehler.Count -gt 0) {
            Show-Toast -Title 'Konfiguration geladen, Hotkey-Konflikt' -Message ($script:App.HotkeyFehler -join "`n") -Kind Warn -Ms 7000
        } else {
            Show-Toast -Title 'Konfiguration neu geladen' -Message 'Kunden, Textbausteine und Hotkeys sind aktuell.' -Kind Ok
        }
    } else {
        Show-Toast -Title 'Konfiguration fehlerhaft' -Message ('{0}  Die bisherige Konfiguration bleibt aktiv.' -f $script:App.ConfigError) -Kind Error -Ms 8000
    }
}

function Get-AutostartCommand {
    $exe = Join-Path $script:ScriptDir 'VER-IT-TrayTool.exe'
    if (Test-Path -LiteralPath $exe) { return ('"{0}"' -f $exe) }
    $ps = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    return ('"{0}" -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{1}"' -f $ps, $script:ScriptPath)
}

function Test-Autostart {
    try { return ($null -ne (Get-ItemProperty -LiteralPath $script:RunKey -Name $script:RunName -ErrorAction Stop)) } catch { return $false }
}

function Set-Autostart {
    param([bool]$Enabled)
    if ($Enabled) {
        [void](New-ItemProperty -LiteralPath $script:RunKey -Name $script:RunName -Value (Get-AutostartCommand) -PropertyType String -Force)
        Show-Toast -Title 'Autostart aktiviert' -Message 'Das Tray-Tool startet mit der Windows-Anmeldung.' -Kind Ok
    } else {
        Remove-ItemProperty -LiteralPath $script:RunKey -Name $script:RunName -ErrorAction SilentlyContinue
        Show-Toast -Title 'Autostart deaktiviert' -Kind Info
    }
}

function Show-InfoWindow {
    $w = $script:App.InfoWin
    if ($w -and -not $w.IsDisposed) { $w.Activate(); return }
    $theme = $script:Theme
    $f = New-DarkForm -Title 'VER-IT Tray-Tool  ·  Hotkeys & Info' -Width 500 -Height 420
    $x = Px 20
    $y = Px 16

    $title = New-Label -Text 'VER-IT Tray-Tool' -Font $script:Fonts.Title
    $title.ForeColor = $theme.Accent
    $title.Location = [Drawing.Point]::new($x, $y)
    $f.Controls.Add($title)
    $y += Px 32
    $sub = New-Label -Text ('Version {0}  ·  Created by Maximilian Verbaast' -f $script:AppVersion) -Muted
    $sub.Location = [Drawing.Point]::new($x, $y)
    $f.Controls.Add($sub)
    $y += Px 34

    $h = New-Label -Text 'Hotkeys' -Font $script:Fonts.Bold
    $h.Location = [Drawing.Point]::new($x, $y)
    $f.Controls.Add($h)
    $y += Px 26
    foreach ($name in @($script:HotkeyActions.Keys)) {
        $def = $script:HotkeyActions[$name]
        $status = [string]$script:App.HotkeyStatus[$name]
        $keyText = [string]$script:App.HotkeyText[$name]
        if (-not $keyText) { $keyText = [string](Get-Cfg ('Hotkeys.' + $name) $def.Default) }
        switch ($status) {
            'aktiv'    { $color = $theme.Ok }
            'aus'      { $color = $theme.Muted; $keyText = '-' }
            default    { $color = $theme.Bad }
        }
        $l1 = New-Label -Text $def.Label
        $l1.Location = [Drawing.Point]::new($x, $y)
        $l2 = New-Label -Text $keyText -Font $script:Fonts.Mono
        $l2.Location = [Drawing.Point]::new($x + (Px 170), $y)
        $l3 = New-Label -Text $status
        $l3.ForeColor = $color
        $l3.Location = [Drawing.Point]::new($x + (Px 360), $y)
        foreach ($c in @($l1, $l2, $l3)) { $f.Controls.Add($c) }
        $y += Px 24
    }
    $y += Px 10
    $tip = New-Label -Text 'Linksklick aufs Tray-Symbol: IP-Info  ·  Rechtsklick: Menü' -Muted
    $tip.Location = [Drawing.Point]::new($x, $y)
    $f.Controls.Add($tip)
    $y += Px 30
    $cfgLabel = New-Label -Text 'Konfiguration' -Font $script:Fonts.Bold
    $cfgLabel.Location = [Drawing.Point]::new($x, $y)
    $f.Controls.Add($cfgLabel)
    $y += Px 24
    $cfgPath = New-Label -Text $script:ConfigPath -Muted -Font $script:Fonts.Small
    $cfgPath.Location = [Drawing.Point]::new($x, $y)
    $cfgPath.MaximumSize = [Drawing.Size]::new((Px 460), 0)
    $f.Controls.Add($cfgPath)
    $y += Px 40

    $bEdit = New-Button -Text 'Konfiguration bearbeiten' -Primary
    $bClose = New-Button -Text 'Schließen' -Width 100
    $bClose.Location = [Drawing.Point]::new((Px 480) - $bClose.Width, $y)
    $f.Controls.Add($bClose)
    $f.Controls.Add($bEdit)
    $bEdit.Location = [Drawing.Point]::new($bClose.Left - (Px 8) - $bEdit.PreferredSize.Width, $y)
    $bEdit.add_Click({ param($s, $e) Invoke-Guarded { Open-ConfigEditor } 'Konfiguration' })
    $bClose.add_Click({ param($s, $e) $s.FindForm().Close() })
    $f.ClientSize = [Drawing.Size]::new((Px 500), $y + (Px 50))
    $f.add_FormClosed({ param($s, $e) $script:App.InfoWin = $null })
    $script:App.InfoWin = $f
    $f.Show()
    $f.Activate()
}

function Step-Watch {
    if ($script:ExitSignal.WaitOne(0)) { Stop-App; return }
    if ($script:ShowSignal.WaitOne(0)) { Show-Palette -Mode 'Alle' }
    $script:App.WatchTicks++
    if ($script:App.WatchTicks % 4 -eq 0) {
        try {
            $stamp = [IO.File]::GetLastWriteTimeUtc($script:ConfigPath)
            if ($stamp -ne $script:App.ConfigStamp) {
                Start-Sleep -Milliseconds 200
                Invoke-ConfigReload
            }
        } catch { }
    }
    if ($script:App.WatchTicks % 60 -eq 0) { Update-TrayTooltip }
}

function Stop-App {
    if ($script:App.Stopping) { return }
    $script:App.Stopping = $true
    Write-Log 'Wird beendet'
    try { Clear-SecretClipboard -Quiet } catch { }
    foreach ($t in @($script:App.PendingTimer, $script:App.ClipTimer, $script:App.WatchTimer, $script:App.StartTimer)) { try { $t.Stop() } catch { } }
    try { $script:Hotkeys.Dispose() } catch { }
    try { $script:Tray.Visible = $false; $script:Tray.Dispose() } catch { }
    foreach ($frm in @([Windows.Forms.Application]::OpenForms)) { try { $frm.Close() } catch { } }
    $script:AppContext.ExitThread()
}
#endregion

#region Start
try {
    if ((Test-Path -LiteralPath $script:LogPath) -and (Get-Item -LiteralPath $script:LogPath).Length -gt 1MB) {
        Move-Item -LiteralPath $script:LogPath -Destination ($script:LogPath + '.old') -Force
    }
} catch { }
Write-Log ('Start {0} {1} (PowerShell {2}, DPI-Faktor {3:N2})' -f $script:AppName, $script:AppVersion, $PSVersionTable.PSVersion, $script:Scale)

Import-State
[void](Import-Config -Initial)
Initialize-Icons
Initialize-Toast
Initialize-Palette

$script:App.PendingTimer = [Windows.Forms.Timer]::new()
$script:App.PendingTimer.Interval = 100
$script:App.PendingTimer.add_Tick({ param($s, $e) Step-PendingTasks })

$script:App.ClipTimer = [Windows.Forms.Timer]::new()
$script:App.ClipTimer.add_Tick({ param($s, $e) Invoke-Guarded { Clear-SecretClipboard } 'Zwischenablage' })

$script:App.WatchTimer = [Windows.Forms.Timer]::new()
$script:App.WatchTimer.Interval = 500
$script:App.WatchTimer.add_Tick({ param($s, $e) Invoke-Guarded { Step-Watch } 'Überwachung' })

$script:Menu = New-ContextMenu
$script:Tray = [Windows.Forms.NotifyIcon]::new()
$script:Tray.Icon = $script:TrayIconObj
$script:Tray.Text = $script:AppName
$script:Tray.ContextMenuStrip = $script:Menu
$script:Tray.add_MouseClick({
    param($s, $e)
    if ($e.Button -eq [Windows.Forms.MouseButtons]::Left) { Invoke-Guarded { Show-IpInfo -Toggle } 'IP-Info' }
})

$script:Hotkeys = [VerIt.HotkeyWindow]::new()
$script:Hotkeys.add_HotkeyPressed({
    param($s, $e)
    $name = $script:App.HotkeyById[$e.Id]
    if (-not $name) { return }
    $script:App.LastForeground = [VerIt.Native]::GetForegroundWindow()
    $action = $script:HotkeyActions[$name]
    Invoke-Guarded $action.Run $action.Label
})

Register-Hotkeys
Update-TrayMenu
Update-TrayTooltip
$script:Tray.Visible = $true

$script:App.StartTimer = [Windows.Forms.Timer]::new()
$script:App.StartTimer.Interval = 800
$script:App.StartTimer.add_Tick({
    param($s, $e)
    $s.Stop()
    Invoke-Guarded {
        $quick = [string]$script:App.HotkeyText['Schnellstart']
        if (-not $quick) { $quick = 'Tray-Menü' }
        if ($script:App.ConfigError) {
            Show-Toast -Title 'Konfiguration fehlerhaft' -Message ('{0}  Es gilt die Standardkonfiguration.' -f $script:App.ConfigError) -Kind Error -Ms 9000
        } elseif ($script:App.HotkeyFehler.Count -gt 0) {
            Show-Toast -Title 'VER-IT Tray-Tool läuft, Hotkey-Konflikt' -Message (($script:App.HotkeyFehler -join "`n") + "`nBelegung in der Konfiguration ändern.") -Kind Warn -Ms 9000
        } elseif ($script:App.FirstRun) {
            Show-Toast -Title 'VER-IT Tray-Tool ist bereit' -Message ('Schnellstart: {0}. Kunden und Textbausteine pflegst du unter Einstellungen > Konfiguration bearbeiten.' -f $quick) -Kind Info -Ms 8000
        } else {
            Show-Toast -Title 'VER-IT Tray-Tool läuft' -Message ('Schnellstart: {0}  ·  Linksklick aufs Symbol: IP-Info' -f $quick) -Kind Info -Ms 3500
        }
    } 'Start'
})

[Windows.Forms.Application]::add_ThreadException({
    param($s, $e)
    Write-Log ('Unbehandelter Fehler: {0}' -f $e.Exception) 'ERROR'
    Show-Toast -Title 'Unerwarteter Fehler' -Message $e.Exception.Message -Kind Error -Ms 6000
})

$script:AppContext = [Windows.Forms.ApplicationContext]::new()
$script:App.WatchTimer.Start()
$script:App.StartTimer.Start()
try {
    [Windows.Forms.Application]::Run($script:AppContext)
} finally {
    try { if ($script:Tray) { $script:Tray.Visible = $false; $script:Tray.Dispose() } } catch { }
    try { $script:Mutex.ReleaseMutex() } catch { }
    try { $script:Mutex.Dispose() } catch { }
    Write-Log 'Beendet'
}
#endregion
