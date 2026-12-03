VER-IT Tray-Tool 1.0.0 – Created by Maximilian Verbaast

- Zweck: Helfer im Infobereich der Taskleiste für den IT-Support – IP-Info, Passwörter, Ping, Portcheck, Textbausteine für Tickets und Kunden-Schnellzugriffe, alles per Hotkey, Tray-Menü oder Schnellstart-Suche
- Voraussetzung: Windows 10/11 mit Windows PowerShell 5.1 (ist in Windows enthalten), keine Adminrechte, keine Zusatzmodule
- Installation: ZIP entpacken → Rechtsklick auf „Install-VERIT-TrayTool.ps1“ → „Mit PowerShell ausführen“
- Was die Installation macht: Programmordner %LOCALAPPDATA%\Programs\VER-IT\TrayTool, VER-IT-Symbol, Starter-EXE ohne Konsolenfenster, Startmenü-Eintrag „VER-IT Tray-Tool“, Autostart bei der Anmeldung, Tool wird direkt gestartet
- Installer-Optionen: -KeinAutostart, -KeinStart, -Ziel <Ordner>
- Ohne Installation testen: Rechtsklick auf „VER-IT-TrayTool.ps1“ → „Mit PowerShell ausführen“ (startet sich unsichtbar neu und landet im Infobereich)
- Symbol dauerhaft sichtbar machen: Einstellungen → Personalisierung → Taskleiste → Andere Taskleistensymbole → „VER-IT Tray-Tool“ einschalten
- Linksklick aufs Symbol: IP-Info · Rechtsklick: Menü · Startmenü-Eintrag bei laufendem Tool: öffnet den Schnellstart

- Hotkey Strg+Alt+Leertaste: Schnellstart – sucht über Tools, Textbausteine und Kunden, Tab wechselt den Bereich (Alle / Kunden / Text / Tools)
- Hotkey Strg+Alt+I: IP-Info – Rechner, Benutzer, öffentliche IP, je Adapter IPv4, Gateway, DNS, DNS-Suffix, MAC, DHCP; Klick auf einen Wert kopiert ihn, Strg+C kopiert alles
- Hotkey Strg+Alt+P: Passwort im Standardprofil direkt in die Zwischenablage
- Hotkey Strg+Alt+N: Ping – steht eine IP oder ein FQDN in der Zwischenablage, startet der Ping sofort damit
- Hotkey Strg+Alt+O: Portcheck – Host aus der Zwischenablage wird vorbelegt
- Hotkey Strg+Alt+T: Schnellstart im Bereich Textbausteine
- Hotkey Strg+Alt+K: Schnellstart im Bereich Kunden
- Hotkeys ändern oder abschalten: in der Konfiguration unter „Hotkeys“, z. B. "Strg+Umschalt+P" oder "aus"; erlaubt sind Strg, Alt, Umschalt, Win plus Buchstabe, Ziffer, F1–F12, Leertaste, Pos1, Ende, Einfg, Entf, Bildauf, Bildab
- Deutsche Tastatur: Strg+Alt entspricht AltGr – deshalb nicht mit Q, E, M, 2, 3, 7, 8, 9, 0, ß, + oder < belegen, sonst lassen sich @ € µ { [ ] } \ ~ | nicht mehr tippen
- Word nutzt Strg+Alt+I/N/O/P/T/K für Ansichten bzw. Sonderfunktionen – solange das Tool läuft, haben die Hotkeys Vorrang; bei Bedarf umbelegen
- Belegt ein anderes Programm einen Hotkey, meldet das Tool das beim Start; Übersicht unter Einstellungen → Hotkeys & Info

- Schnellstart-Befehle: ping <host> · port <host> 443,3389 · rdp <host> · pw · pw 20 · URL eingeben · \\server\freigabe eingeben
- Reine IP oder FQDN eintippen → Ping, Portcheck und RDP werden direkt angeboten
- Häufig genutzte Einträge rutschen automatisch nach oben

- Textbausteine kopieren in die Zwischenablage; per Hotkey geöffnet werden sie zusätzlich direkt ins vorher aktive Fenster eingefügt (abschaltbar mit "AutoEinfuegen": false)
- Platzhalter: {DATUM} {ZEIT} {WOCHENTAG} {TECHNIKER} {FIRMA} {RECHNER} {BENUTZER} {DOMAENE} {IP} {ZWISCHENABLAGE} {KUNDE}
- Rückfragen: {?Beliebiger Text} öffnet vor dem Einfügen ein Eingabefeld, z. B. {?Ticketnummer} oder {?Name}; mehrere Rückfragen kommen in einem Dialog
- Zeilenumbrüche im Text als \n schreiben

- Kunden-Aktionstypen: rdp (Ziel host oder host:port, optional "Admin": true, "Vollbild": true) · url · pfad (UNC oder lokaler Ordner) · ping · portcheck (mit "Ports") · text (wird kopiert/eingefügt, z. B. Ansprechpartner) · programm (mit "Argumente", optional "Ordner")
- Kunden erscheinen im Tray-Menü unter „Kunden“ und im Schnellstart (Suche nach Name, Kürzel, Aktion oder Ziel)

- Passwortprofile: Stark (16) · Sehr stark (24) · Merkbar (Wörter.Wörter.Wörter.Zahl+Zeichen, gut fürs Telefon) · WLAN-Schlüssel (20, ohne Sonderzeichen) · PIN (6)
- Kryptografischer Zufall (RandomNumberGenerator), jede gewählte Zeichenklasse ist garantiert enthalten, verwechselbare Zeichen (I l O 0 1) sind ausgeschlossen
- „TastaturSicher“: ohne y/z und nur ! $ % als Sonderzeichen – tippt sich auf QWERTZ und QWERTY gleich, z. B. am Anmeldebildschirm mit falschem Layout oder bei BitLocker
- Kopierte Passwörter landen nicht im Windows-Zwischenablageverlauf (Win+V) und nicht in der Cloud-Synchronisierung und werden nach 60 s aus der Zwischenablage entfernt (einstellbar)
- Generator-Fenster zeigt Stärke in Bit und eine Buchstabiertafel (Anton, Berta, Cäsar …) zum Durchgeben am Telefon

- Ping: Dauerping mit Verlaufsgrafik, Zeitstempeln und Statistik; meldet per Hinweis und Ton, wenn ein Host nicht mehr bzw. wieder antwortet – praktisch beim Server-Neustart
- Portcheck: bis zu 64 Ports parallel, Bereiche (5060-5062) und Namen (rdp, https, smb, ldaps …) erlaubt, Vorlagen für Domänencontroller, Mail/Exchange, 3CX, SonicWall, Veeam, Datenbanken
- Portcheck-Status: offen = Verbindung angenommen · geschlossen = abgelehnt · gefiltert = keine Antwort im Timeout (Firewall verwirft)
- Portcheck prüft nur TCP – UDP-Dienste wie SIP/RTP über UDP oder NTP sind so nicht prüfbar
- Ergebnisse von Ping und Portcheck lassen sich mit „Kopieren“ direkt ins Ticket übernehmen

- Konfiguration: %APPDATA%\VER-IT\TrayTool\config.json – wird beim ersten Start mit Beispielen angelegt; öffnen über Menü → Einstellungen → Konfiguration bearbeiten
- Nach dem Speichern lädt das Tool die Konfiguration automatisch neu; Fehler in der JSON-Datei werden gemeldet, die vorherige Konfiguration bleibt dann aktiv
- Datei als UTF-8 speichern (Standard im Windows-Editor), Backslashes in Pfaden doppelt schreiben: "\\\\nas01\\Kunden"
- Weitere Einstellungen: Techniker, Firma, Editor, OeffentlicheIpUrl, Ping (TimeoutMs, IntervallMs, Dauerping, Anzahl), Portcheck (TimeoutMs, Parallel), PortVorlagen, Passwort (Standardprofil, TastaturSicher, MerkbarWoerter, ZwischenablageLeerenNachSekunden, NichtImZwischenablageVerlauf, ImHinweisAnzeigen)
- Verlauf und Nutzungsstatistik: state.json im selben Ordner · Protokoll: %LOCALAPPDATA%\VER-IT\TrayTool\traytool.log

- Autostart ein/aus: Menü → Einstellungen → Mit Windows starten, oder Windows-Einstellungen → Apps → Autostart
- Deinstallation: PowerShell im Programmordner öffnen und .\Install-VERIT-TrayTool.ps1 -Deinstallieren ausführen; mit -KonfigEntfernen werden auch Konfiguration, Verlauf und Protokoll gelöscht
- Fehlersuche: powershell.exe -STA -File .\VER-IT-TrayTool.ps1 -Vordergrund – läuft dann sichtbar in der Konsole und schreibt das Protokoll mit
- Umgebungen mit Gruppenrichtlinie „AllSigned“: Skript mit dem Firmen-Codesigning-Zertifikat signieren (Set-AuthenticodeSignature), sonst blockiert PowerShell den Start
