# VER-IT_TrayTool
Tray Tool / PW Generator / Portchecker / Ping / IP-Info / Textbausteine / Shortcuts


Installieren: ZIP entpacken, Rechtsklick auf Install-VERIT-TrayTool.ps1 → „Mit PowerShell ausführen“. Der Installer legt ein Symbol, eine Start-EXE ohne Konsolenfenster, einen Startmenü-Eintrag und den Autostart an und startet das Tool.

Hotkeys (in der Konfiguration änderbar):

Hotkey	Funktion
Strg+Alt+Leertaste	Schnellstart-Suche über Tools, Textbausteine und Kunden. Versteht auch Befehle wie ping 10.0.0.1, port host 443,3389, rdp host und pw 20
Strg+Alt+I	IP-Info mit IPv4, Gateway, DNS, MAC und öffentlicher IP. Ein Klick kopiert den Wert, Strg+C kopiert alles. Linksklick aufs Tray-Symbol geht auch
Strg+Alt+P	Kopiert ein neues Passwort direkt in die Zwischenablage
Strg+Alt+N	Dauerping mit Verlaufsgrafik. Steht eine IP in der Zwischenablage, startet er sofort damit
Strg+Alt+O	Portcheck mit Vorlagen für DC, Exchange, 3CX, SonicWall und Veeam
Strg+Alt+T / Strg+Alt+K	Schnellstart direkt bei den Textbausteinen bzw. Kunden

Was es sonst noch kann:

Textbausteine haben Platzhalter wie {DATUM} oder {TECHNIKER} und Rückfragen wie {?Ticketnummer}. Über den Hotkey geöffnet, werden sie direkt ins Ticketfenster eingefügt.
Kunden-Zugriffe öffnen RDP (auch mit /admin), Web-Oberflächen und Ordner, starten Ping oder Portcheck oder kopieren Notizen wie den Ansprechpartner.
Passwörter
Sie sind kryptografisch zufällig und lassen sich auf QWERTZ und QWERTY gleich tippen (ohne y/z, Sonderzeichen nur ! $ %).
Im Windows-Zwischenablageverlauf (Win+V) landen sie nicht, und nach 60 Sekunden werden sie aus der Zwischenablage gelöscht.
Der Generator zeigt eine Buchstabiertafel zum Durchgeben am Telefon.
Ping meldet sich mit Hinweis und Ton, wenn ein Host ausfällt oder nach einem Neustart wieder antwortet.
