#requires -Version 5.1
<#
.SYNOPSIS
    Installiert (oder entfernt) das VER-IT Tray-Tool für den aktuellen Benutzer.

.DESCRIPTION
    - Kopiert das Tool nach %LOCALAPPDATA%\Programs\VER-IT\TrayTool (keine Adminrechte nötig)
    - Erzeugt das VER-IT-Symbol (.ico) und eine kleine Starter-EXE ohne Konsolenfenster
      (kompiliert mit dem in Windows enthaltenen .NET-Compiler csc.exe)
    - Legt einen Startmenü-Eintrag an und aktiviert den Autostart
    - Startet das Tool

.PARAMETER Ziel
    Installationsordner. Standard: %LOCALAPPDATA%\Programs\VER-IT\TrayTool

.PARAMETER KeinAutostart
    Autostart bei der Windows-Anmeldung nicht einrichten.

.PARAMETER KeinStart
    Das Tool nach der Installation nicht starten.

.PARAMETER Deinstallieren
    Tool beenden, Autostart, Startmenü-Eintrag und Programmordner entfernen.

.PARAMETER KonfigEntfernen
    Zusammen mit -Deinstallieren: auch Konfiguration, Verlauf und Protokoll löschen.

.NOTES
    VER-IT Tray-Tool 1.0.0  -  Created by Maximilian Verbaast
#>
[CmdletBinding()]
param(
    [string]$Ziel = (Join-Path $env:LOCALAPPDATA 'Programs\VER-IT\TrayTool'),
    [switch]$KeinAutostart,
    [switch]$KeinStart,
    [switch]$Deinstallieren,
    [switch]$KonfigEntfernen
)

$ErrorActionPreference = 'Stop'
$quelle      = $PSScriptRoot
$appName     = 'VER-IT Tray-Tool'
$scriptName  = 'VER-IT-TrayTool.ps1'
$exeName     = 'VER-IT-TrayTool.exe'
$icoName     = 'VER-IT-TrayTool.ico'
$runKey      = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$startMenu   = Join-Path ([Environment]::GetFolderPath('Programs')) 'VER-IT'
$shortcut    = Join-Path $startMenu 'VER-IT Tray-Tool.lnk'
$configDir   = Join-Path $env:APPDATA 'VER-IT\TrayTool'
$logDir      = Join-Path $env:LOCALAPPDATA 'VER-IT\TrayTool'
$psExe       = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Write-Banner {
    Write-Host ''
    Write-Host '  ██╗   ██╗███████╗██████╗       ██╗████████╗' -ForegroundColor Red
    Write-Host '  ██║   ██║██╔════╝██╔══██╗      ██║╚══██╔══╝' -ForegroundColor Red
    Write-Host '  ██║   ██║█████╗  ██████╔╝█████╗██║   ██║   ' -ForegroundColor Red
    Write-Host '  ╚██╗ ██╔╝██╔══╝  ██╔══██╗╚════╝██║   ██║   ' -ForegroundColor Red
    Write-Host '   ╚████╔╝ ███████╗██║  ██║      ██║   ██║   ' -ForegroundColor Red
    Write-Host '    ╚═══╝  ╚══════╝╚═╝  ╚═╝      ╚═╝   ╚═╝   ' -ForegroundColor Red
    Write-Host '  Tray-Tool  ·  Created by Maximilian Verbaast' -ForegroundColor DarkGray
    Write-Host ''
}

function Write-Step {
    param([string]$Text, [ValidateSet('OK', 'INFO', 'WARN', 'FEHLER')][string]$State = 'OK')
    $color = @{ OK = 'Green'; INFO = 'Gray'; WARN = 'Yellow'; FEHLER = 'Red' }[$State]
    Write-Host ('  [{0,-6}] ' -f $State) -ForegroundColor $color -NoNewline
    Write-Host $Text
}

function Get-TrayToolProcess {
    return @(Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -like ('*' + $scriptName + '*') })
}

function Stop-TrayTool {
    # Rückgabe: 'none' (lief nicht), 'stopped' (sauber beendet), 'killed' (hart beendet)
    if ((Get-TrayToolProcess).Count -eq 0) { return 'none' }
    # 1. Sauber beenden lassen (das Tool lauscht auf dieses Signal)
    try {
        $signal = [Threading.EventWaitHandle]::OpenExisting('Local\VER-IT.TrayTool.Exit')
        [void]$signal.Set()
        $signal.Dispose()
    } catch { }
    $deadline = (Get-Date).AddSeconds(6)
    do {
        $running = Get-TrayToolProcess
        if ($running.Count -eq 0) { return 'stopped' }
        Start-Sleep -Milliseconds 300
    } while ((Get-Date) -lt $deadline)
    # 2. Notfalls hart beenden
    foreach ($p in $running) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 400
    return 'killed'
}

function New-RoundedPath {
    param([Drawing.RectangleF]$Rect, [single]$Radius)
    $p = [Drawing.Drawing2D.GraphicsPath]::new()
    $d = [single][Math]::Max(1.0, [Math]::Min($Radius * 2, [Math]::Min($Rect.Width, $Rect.Height)))
    $p.AddArc([single]$Rect.X, [single]$Rect.Y, $d, $d, [single]180, [single]90)
    $p.AddArc([single]($Rect.Right - $d), [single]$Rect.Y, $d, $d, [single]270, [single]90)
    $p.AddArc([single]($Rect.Right - $d), [single]($Rect.Bottom - $d), $d, $d, [single]0, [single]90)
    $p.AddArc([single]$Rect.X, [single]($Rect.Bottom - $d), $d, $d, [single]90, [single]90)
    $p.CloseFigure()
    return $p
}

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
        $path = New-RoundedPath -Rect $rect -Radius ([single]($s * 0.24))
        $bg = [Drawing.Drawing2D.LinearGradientBrush]::new($rect, [Drawing.Color]::FromArgb(36, 38, 46), [Drawing.Color]::FromArgb(10, 11, 14), [single]90)
        $g.FillPath($bg, $path)
        $bg.Dispose()
        if ($Size -ge 24) {
            $edge = [Drawing.Pen]::new([Drawing.Color]::FromArgb(90, 255, 46, 76), [single][Math]::Max(1, $s / 48))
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

function Write-IconFile {
    # Mehrgrößen-ICO mit 32-Bit-Bitmaps (inkl. Alphakanal und AND-Maske)
    param([string]$Path, [int[]]$Sizes = @(16, 20, 24, 32, 40, 48, 64, 256))
    $images = @(foreach ($size in $Sizes) {
        $bmp = New-BrandBitmap $size
        $rect = [Drawing.Rectangle]::new(0, 0, $size, $size)
        $data = $bmp.LockBits($rect, [Drawing.Imaging.ImageLockMode]::ReadOnly, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $stride = $data.Stride
        $pixels = [byte[]]::new($stride * $size)
        [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $pixels, 0, $pixels.Length)
        $bmp.UnlockBits($data)
        $bmp.Dispose()

        $maskStride = [int]([Math]::Ceiling($size / 32.0) * 4)
        $ms = [IO.MemoryStream]::new()
        $bw = [IO.BinaryWriter]::new($ms)
        $bw.Write([int]40)
        $bw.Write([int]$size)
        $bw.Write([int]($size * 2))
        $bw.Write([int16]1)
        $bw.Write([int16]32)
        $bw.Write([int]0)
        $bw.Write([int]($size * $size * 4 + $maskStride * $size))
        $bw.Write([int]0)
        $bw.Write([int]0)
        $bw.Write([int]0)
        $bw.Write([int]0)
        for ($y = $size - 1; $y -ge 0; $y--) { $bw.Write($pixels, $y * $stride, $size * 4) }
        for ($y = $size - 1; $y -ge 0; $y--) {
            $row = [byte[]]::new($maskStride)
            for ($x = 0; $x -lt $size; $x++) {
                if ($pixels[$y * $stride + $x * 4 + 3] -eq 0) { $row[$x -shr 3] = [byte]($row[$x -shr 3] -bor (0x80 -shr ($x -band 7))) }
            }
            $bw.Write($row)
        }
        $bw.Flush()
        @{ Size = $size; Bytes = $ms.ToArray() }
        $bw.Dispose()
    })

    $fs = [IO.File]::Create($Path)
    $w = [IO.BinaryWriter]::new($fs)
    try {
        $w.Write([int16]0)
        $w.Write([int16]1)
        $w.Write([int16]$images.Count)
        $offset = 6 + 16 * $images.Count
        foreach ($img in $images) {
            $dim = $img.Size
            if ($dim -ge 256) { $dim = 0 }
            $w.Write([byte]$dim)
            $w.Write([byte]$dim)
            $w.Write([byte]0)
            $w.Write([byte]0)
            $w.Write([int16]1)
            $w.Write([int16]32)
            $w.Write([int]$img.Bytes.Length)
            $w.Write([int]$offset)
            $offset += $img.Bytes.Length
        }
        foreach ($img in $images) { $w.Write($img.Bytes) }
    } finally {
        $w.Dispose()
    }
}

$launcherSource = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;

[assembly: AssemblyTitle("VER-IT Tray-Tool")]
[assembly: AssemblyDescription("Startet das VER-IT Tray-Tool ohne Konsolenfenster")]
[assembly: AssemblyCompany("VER-IT")]
[assembly: AssemblyProduct("VER-IT Tray-Tool")]
[assembly: AssemblyCopyright("Created by Maximilian Verbaast")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

internal static class Program
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int MessageBox(IntPtr hWnd, string text, string caption, uint type);

    [STAThread]
    private static int Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "VER-IT-TrayTool.ps1");
        if (!File.Exists(script))
        {
            MessageBox(IntPtr.Zero, "VER-IT-TrayTool.ps1 wurde nicht gefunden:\n" + script, "VER-IT Tray-Tool", 0x10);
            return 1;
        }
        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        ProcessStartInfo psi = new ProcessStartInfo(ps, "-NoProfile -NoLogo -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"");
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        try { Process.Start(psi); }
        catch (Exception ex)
        {
            MessageBox(IntPtr.Zero, "Start fehlgeschlagen: " + ex.Message, "VER-IT Tray-Tool", 0x10);
            return 2;
        }
        return 0;
    }
}
'@

function New-Launcher {
    param([string]$ExePath, [string]$IconPath)
    $csc = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if (-not $csc) { return 'csc.exe (.NET Framework 4.x) nicht gefunden' }
    $src = Join-Path ([IO.Path]::GetTempPath()) ('VER-IT-Launcher-{0}.cs' -f [guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllText($src, $launcherSource, [Text.UTF8Encoding]::new($true))
    try {
        $cscArgs = @('/nologo', '/target:winexe', '/optimize+', '/platform:anycpu', ('/win32icon:{0}' -f $IconPath), ('/out:{0}' -f $ExePath), $src)
        $output = & $csc @cscArgs 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $ExePath)) { return ('csc.exe meldet: {0}' -f (($output | Out-String).Trim())) }
        return ''
    } finally {
        Remove-Item -LiteralPath $src -Force -ErrorAction SilentlyContinue
    }
}

function New-Shortcut {
    param([string]$Path, [string]$Target, [string]$Arguments, [string]$WorkDir, [string]$Icon)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($Path)
    $lnk.TargetPath = $Target
    $lnk.Arguments = $Arguments
    $lnk.WorkingDirectory = $WorkDir
    $lnk.IconLocation = '{0},0' -f $Icon
    $lnk.Description = 'VER-IT Tray-Tool: IP, Passwörter, Ping, Portcheck, Textbausteine, Kunden'
    $lnk.Save()
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
}

function Wait-IfDoubleClicked {
    # Bei "Mit PowerShell ausführen" schließt sich das Fenster sonst sofort
    $cmd = [Environment]::GetCommandLineArgs() -join ' '
    if ($PSCommandPath -and $cmd.IndexOf([IO.Path]::GetFileName($PSCommandPath), [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        Write-Host ''
        Read-Host '  Enter drücken zum Schließen' | Out-Null
    }
}

# ---------------------------------------------------------------------------
Write-Banner
try {
    if ($Deinstallieren) {
        Write-Host '  Deinstallation' -ForegroundColor White
        Write-Host ''
        switch (Stop-TrayTool) {
            'stopped' { Write-Step 'Tray-Tool beendet' }
            'killed'  { Write-Step 'Tray-Tool hart beendet' 'WARN' }
            default   { Write-Step 'Tray-Tool lief nicht' 'INFO' }
        }
        Remove-ItemProperty -LiteralPath $runKey -Name $appName -ErrorAction SilentlyContinue
        Write-Step 'Autostart entfernt'
        if (Test-Path -LiteralPath $startMenu) { Remove-Item -LiteralPath $startMenu -Recurse -Force }
        Write-Step 'Startmenü-Eintrag entfernt'
        $zielVoll = [IO.Path]::GetFullPath($Ziel).TrimEnd('\')
        if ($zielVoll -notmatch '\\VER-IT\\TrayTool$') {
            Write-Step ('Programmordner nicht gelöscht (Sicherheitsprüfung): {0}' -f $zielVoll) 'WARN'
        } elseif (Test-Path -LiteralPath $zielVoll) {
            Remove-Item -LiteralPath $zielVoll -Recurse -Force
            Write-Step ('Programmordner entfernt: {0}' -f $zielVoll)
        }
        if ($KonfigEntfernen) {
            foreach ($d in @($configDir, $logDir)) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force } }
            Write-Step 'Konfiguration, Verlauf und Protokoll entfernt'
        } else {
            Write-Step ('Konfiguration bleibt erhalten: {0}' -f $configDir) 'INFO'
        }
        Write-Host ''
        Write-Host '  Fertig.' -ForegroundColor Green
        Wait-IfDoubleClicked
        return
    }

    Write-Host '  Installation' -ForegroundColor White
    Write-Host ''
    $quellSkript = Join-Path $quelle $scriptName
    if (-not (Test-Path -LiteralPath $quellSkript)) { throw ('{0} liegt nicht neben dem Installer ({1}).' -f $scriptName, $quelle) }
    if ($PSVersionTable.PSEdition -eq 'Core') { Write-Step 'Läuft in PowerShell 7 - das Tool selbst nutzt Windows PowerShell 5.1 (ist in Windows enthalten).' 'INFO' }

    Add-Type -AssemblyName System.Drawing

    switch (Stop-TrayTool) {
        'stopped' { Write-Step 'Laufende Instanz beendet' }
        'killed'  { Write-Step 'Laufende Instanz hart beendet' 'WARN' }
    }

    if (-not (Test-Path -LiteralPath $Ziel)) { [void](New-Item -ItemType Directory -Path $Ziel -Force) }
    foreach ($file in @($scriptName, 'LIESMICH.txt', 'Install-VERIT-TrayTool.ps1')) {
        $src = Join-Path $quelle $file
        $dst = Join-Path $Ziel $file
        if ((Test-Path -LiteralPath $src) -and ([IO.Path]::GetFullPath($src) -ne [IO.Path]::GetFullPath($dst))) {
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
    }
    Get-ChildItem -LiteralPath $Ziel -File | Unblock-File -ErrorAction SilentlyContinue
    Write-Step ('Dateien kopiert nach {0}' -f $Ziel)

    $icoPath = Join-Path $Ziel $icoName
    Write-IconFile -Path $icoPath
    Write-Step 'VER-IT-Symbol erzeugt'

    $exePath = Join-Path $Ziel $exeName
    $launcherError = New-Launcher -ExePath $exePath -IconPath $icoPath
    if ($launcherError) {
        Write-Step ('Starter-EXE nicht erstellt ({0}). Es wird direkt über PowerShell gestartet.' -f $launcherError) 'WARN'
        $startTarget = $psExe
        $startArgs = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $Ziel $scriptName)
        $runValue = '"{0}" {1}' -f $psExe, $startArgs
    } else {
        Write-Step 'Starter-EXE ohne Konsolenfenster erstellt'
        $startTarget = $exePath
        $startArgs = ''
        $runValue = '"{0}"' -f $exePath
    }

    try {
        New-Shortcut -Path $shortcut -Target $startTarget -Arguments $startArgs -WorkDir $Ziel -Icon $icoPath
        Write-Step 'Startmenü-Eintrag "VER-IT Tray-Tool" angelegt'
    } catch {
        Write-Step ('Startmenü-Eintrag nicht möglich: {0}' -f $_.Exception.Message) 'WARN'
    }

    if ($KeinAutostart) {
        Remove-ItemProperty -LiteralPath $runKey -Name $appName -ErrorAction SilentlyContinue
        Write-Step 'Autostart nicht eingerichtet (-KeinAutostart)' 'INFO'
    } else {
        [void](New-ItemProperty -LiteralPath $runKey -Name $appName -Value $runValue -PropertyType String -Force)
        Write-Step 'Autostart bei der Windows-Anmeldung eingerichtet'
    }

    if (-not $KeinStart) {
        if ($startArgs) { Start-Process -FilePath $startTarget -ArgumentList $startArgs -WindowStyle Hidden } else { Start-Process -FilePath $startTarget }
        Write-Step 'Tray-Tool gestartet: Symbol unten rechts im Infobereich'
    }

    Write-Host ''
    Write-Host '  Fertig. Schnellstart mit Strg+Alt+Leertaste.' -ForegroundColor Green
    Write-Host '  Tipp: Damit das Symbol immer sichtbar ist, in den Windows-Einstellungen unter' -ForegroundColor DarkGray
    Write-Host '  Personalisierung > Taskleiste > Andere Taskleistensymbole "VER-IT Tray-Tool" einschalten.' -ForegroundColor DarkGray
} catch {
    Write-Host ''
    Write-Step $_.Exception.Message 'FEHLER'
}
Wait-IfDoubleClicked
