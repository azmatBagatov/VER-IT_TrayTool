@echo off
setlocal
title VER-IT Tray-Tool (Administrator)

:: --- Adminrechte pruefen, sonst per UAC neu starten -------------------------
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Fordere Administratorrechte an ...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

cd /d "%~dp0"

:: --- Download-Sperre (Mark of the Web) von allen Dateien entfernen ----------
powershell -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0' -File | Unblock-File" >nul 2>&1

:menu
cls
echo.
echo   VER-IT Tray-Tool  -  Administrator
echo   ----------------------------------
echo   [1] Installieren
echo   [2] Tool direkt starten (ohne Installation)
echo   [3] Deinstallieren
echo   [4] Beenden
echo.
choice /c 1234 /n /m "  Auswahl: "
if errorlevel 4 goto end
if errorlevel 3 goto uninstall
if errorlevel 2 goto run
if errorlevel 1 goto install

:install
if not exist "%~dp0Install-VERIT-TrayTool.ps1" goto missing
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-VERIT-TrayTool.ps1"
goto end

:run
if not exist "%~dp0VER-IT-TrayTool.ps1" goto missing
start "" powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0VER-IT-TrayTool.ps1"
echo.
echo   Tray-Tool gestartet - Symbol unten rechts im Infobereich.
timeout /t 3 >nul
goto end

:uninstall
if not exist "%~dp0Install-VERIT-TrayTool.ps1" goto missing
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-VERIT-TrayTool.ps1" -Deinstallieren
goto end

:missing
echo.
echo   Die Skripte liegen nicht neben dieser CMD-Datei.
echo   Bitte Start-als-Admin.cmd in den entpackten Ordner VER-IT-TrayTool legen.
pause
goto end

:end
endlocal
