<p align="right"><a href="../README.md">English</a> | Deutsch</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../images/icon-dark.png">
    <img src="../images/icon-light.png" width="128" alt="Queet-Symbol">
  </picture>
</p>

<h1 align="center">Queet</h1>

<p align="center">
  Queet beendet eine App, sobald du ihr letztes Fenster schließt.<br>
  Fenster zu, Programm zu.
</p>

<p align="center">
  <a href="https://github.com/zzuuuiii/Queet/releases/latest/download/Queet.dmg"><b>Queet herunterladen</b></a> (DMG, macOS 14 oder neuer, Apple-Chip und Intel)
</p>

<p align="center">
  <img src="../images/settings.png" width="45.6%" alt="Einstellungen von Queet">
  <img src="../images/right-click.png" width="51.4%" alt="Rechtsklick auf eine App im Finder mit „App beenden“">
</p>

## Wie es sich verhält

- Minimierte Fenster und Fenster auf anderen Schreibtischen oder im Vollbild halten die App offen.
- Startet eine App gerade oder kommt ein Öffnen-Dialog, wartet Queet etwas länger. Apps, die beim Laden ihr Fenster wechseln, werden nicht aus Versehen beendet.
- Auch Apps, die sich beim Schließen nur verstecken, werden beendet.
- Mit ⌘Q ist eine App wirklich zu. Läuft sie danach unsichtbar weiter oder startet sie sich im Hintergrund neu, beendet Queet auch den Rest.
- Menüleisten-Apps und Hintergrundprogramme fasst Queet nie an. Der Finder bleibt immer offen.

## App beenden per Rechtsklick

Um eine App zu löschen, die noch im Hintergrund läuft: Rechtsklick auf die App im Finder, dann „App beenden“. Queet beendet sie zuerst normal und, wenn sie hängt, hart, samt allem, was von ihr noch läuft. Mit „Beenden und in den Papierkorb“ landet sie danach gleich im Papierkorb.

Bei einem Sichern-Dialog wartet Queet, bis du dich entschieden hast.

## Installieren

1. `Queet.dmg` laden und Queet in den Ordner „Programme“ ziehen.
2. Queet öffnen. Weil Queet nicht bei Apple beglaubigt ist, blockiert macOS das erste Öffnen. Dann unter Systemeinstellungen > Datenschutz & Sicherheit auf „Trotzdem öffnen“ klicken.
3. Queet unter Bedienungshilfen erlauben. Nur so sieht Queet, wann ein Fenster zugeht.

Danach startet Queet bei jeder Anmeldung von selbst und läuft unsichtbar. Stürzt es ab oder beendet ein anderes Programm es gewaltsam, startet es von selbst neu. Öffnest du Queet noch einmal, kommen die Einstellungen: ein- und ausschalten, Wartezeit und Apps, die nie beendet werden sollen.

Queet aktualisiert sich selbst: Einmal am Tag sucht es nach einer neuen Version und installiert sie still im Hintergrund. Bei offenen Einstellungen kannst du auch sofort über das Menü Queet > Nach Updates suchen nachsehen.

## Sprache

Queet gibt es auf Deutsch und Englisch und folgt der Systemsprache (auch der Sprache, die du in den Systemeinstellungen für Queet einstellst). Ist sie weder Deutsch noch Englisch, zeigt Queet Englisch.

## Datenschutz

Queet sendet keine Daten und hat kein Konto. Die einzige Netzwerkanfrage ist die Update-Suche: Sie fragt einmal am Tag bei GitHub nach der neuesten Version. Abschalten: `defaults write com.zzuuuiii.queet auto-update -bool false`.

## Selbst bauen

```sh
./build.sh                # bauen und in /Applications installieren
./build.sh --no-install   # nur bauen, erzeugt auch Queet.dmg
```

Braucht Xcode 26 oder neuer. Ohne Zertifikat wird die App ad hoc signiert und aktualisiert sich nicht selbst. Veröffentlichte Versionen werden auf GitHub gebaut und signiert (`.github/workflows/release.yml`).

## Lizenz

GPL-3.0
