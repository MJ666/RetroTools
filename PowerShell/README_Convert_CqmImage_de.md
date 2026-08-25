# Convert-CqmImage.ps1

Ein PowerShell-Skript zur Konvertierung von Diskettenimages zwischen dem
**CopyQM-Format (.cqm)** und einem unkomprimierten **RAW-Sektorabbild**
(.img, .dsk, ...) — in beide Richtungen.

Die Lese-/Schreiblogik wurde aus dem MAME-Emulator-Treiber `cqm_image.c`
(abgeleitet von LIBDSK, © John Elliott / Matt Knoth) 1:1 nach PowerShell
portiert, inklusive der (leicht fehlerhaften) CRC-Berechnung von CopyQM,
damit erzeugte Dateien mit echten CQM-Tools kompatibel bleiben.

> **Hinweis:** Alle Bildschirmausgaben und Fehlermeldungen des Skripts
> sind auf Englisch gehalten (Code-Kommentare ebenfalls). Diese Anleitung
> ist auf Deutsch, damit sie sich leichter nachschlagen lässt.

## Voraussetzungen

- PowerShell 5.1 (Windows) oder PowerShell 7.x (plattformübergreifend)
- Keine externen Module nötig

## Das CQM-Format kurz erklärt

Eine CQM-Datei besteht aus:

1. einem **133-Byte-Header** (Magic `CQ`, Sektorgröße, Geometrie,
   Beschreibung, Volume-Label, CRC, Header-Prüfsumme, ...)
2. einem optionalen **Kommentarblock**
3. den **Sektordaten**, lauflängenkodiert (RLE):

   ```
   int16 länge
     länge > 0 : es folgen "länge" Bytes wörtliche (literal) Daten
     länge < 0 : es folgt 1 Byte, das "-länge" mal wiederholt wird
     länge = 0 : kein Effekt (wird ignoriert)
   ```

CopyQM hat außerdem einen bekannten Bug in seiner CRC32-Berechnung: beim
Tabellenzugriff werden nur 6 statt 8 Bit des Index verwendet
(`& 0x3F` statt `& 0xFF`). Dieser Bug wird im Skript absichtlich exakt
nachgebildet — nur so stimmt die berechnete CRC mit echten CQM-Dateien
überein.

## Verwendung

### CQM → RAW entpacken

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img
```

Das Format der Quelldatei wird automatisch anhand der Magic-Bytes `CQ`
erkannt (`-Mode Auto`, Standardeinstellung).

### RAW → CQM packen

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.img -OutputFile udossys.cqm `
    -SectorSize 256 -SectorsPerTrack 16 -Heads 2
```

Die Anzahl der Spuren (`-Tracks`) wird automatisch aus der Dateigröße
berechnet, falls nicht explizit angegeben. Ist die Dateigröße nicht durch
`SectorSize × SectorsPerTrack × Heads` teilbar, muss `-Tracks` manuell
gesetzt werden.

### Nur den Header anzeigen

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -ShowHeader
```

Gibt alle im Header enthaltenen Informationen aus: Sektorgröße,
Sektoren/Spur, Köpfe, genutzte/gesamte Spuren, Beschreibung, Volume-Label,
Sektor-Basis (`secbase`), Interleave, Skew, Blind-/Density-Flags,
Kommentarlänge, Header-Prüfsumme sowie die CRC aus dem Header im Vergleich
zur beim Entpacken tatsächlich berechneten CRC. `-ShowHeader` kann auch mit
`-OutputFile` kombiniert werden, um Header-Info und Konvertierung in einem
Schritt zu erhalten.

## Parameter-Übersicht

| Parameter          | Beschreibung                                                                 | Standard        |
|---------------------|-------------------------------------------------------------------------------|------------------|
| `-InputFile`        | Pfad zur Quelldatei (Pflicht)                                                | —                |
| `-OutputFile`        | Pfad zur Zieldatei (Pflicht, außer bei reinem `-ShowHeader`)                 | —                |
| `-Mode`              | `Auto`, `ToRaw` oder `ToCqm` — erzwingt die Konvertierungsrichtung           | `Auto`           |
| `-ShowHeader`        | Zeigt alle CQM-Header-Informationen an                                      | aus              |
| `-Force`             | Überschreibt eine bereits existierende Zieldatei                            | aus              |
| `-SectorSize`        | Sektorgröße in Byte (nur RAW → CQM)                                         | `256`            |
| `-SectorsPerTrack`   | Sektoren pro Spur (nur RAW → CQM)                                           | `16`             |
| `-Heads`             | Anzahl Köpfe/Seiten (nur RAW → CQM)                                         | `2`              |
| `-Tracks`            | Anzahl Spuren; `0` = automatisch aus Dateigröße berechnen                   | `0` (auto)       |
| `-SecBase`           | Sektor-Basiswert im Header                                                  | `0`              |
| `-Interleave`        | Interleave-Wert im Header                                                   | `0`              |
| `-Skew`              | Skew-Wert im Header                                                         | `0`              |
| `-Density`           | Density-Flag (0 = DD, 1 = HD)                                               | `0`              |
| `-Blind`             | Blind-Transfer-Flag                                                         | `0`              |
| `-Description`       | Freitext-Beschreibung im Header                                             | automatisch      |
| `-VolumeLabel`        | Volume-Label im Header                                                      | `** NONE **`     |

## Beispiele

```powershell
# Standard-Rundlauf für ein 640K-Doppelseiten-Image (256B/Sektor, 16 Sek./Spur, 2 Köpfe)
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img
.\Convert-CqmImage.ps1 -InputFile udossys.img -OutputFile udossys_neu.cqm

# Vorhandene Datei überschreiben
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img -Force

# Nur Header-Infos ansehen, ohne zu konvertieren
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -ShowHeader

# Header anzeigen UND gleichzeitig entpacken
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img -ShowHeader

# Eigene Geometrie und eigene Spuranzahl vorgeben
.\Convert-CqmImage.ps1 -InputFile image.raw -OutputFile image.cqm `
    -SectorSize 512 -SectorsPerTrack 9 -Heads 2 -Tracks 80 `
    -Description "Mein 720K DOS-Image" -VolumeLabel "MEINDISK"
```

## CRC-Prüfung

Beim Entpacken (CQM → RAW) wird die im Header gespeicherte CRC mit der
während des Entpackens berechneten CRC verglichen und das Ergebnis
angezeigt (`CRC check passed` / Warnung bei Abweichung, Meldungstexte sind
englisch). Ist die
Header-CRC `0`, handelt es sich um ein sehr altes CQM-Image, bei dem keine
Prüfung möglich ist — das ist normal und kein Fehler.

Beim Packen (RAW → CQM) wird die CRC über die Rohdaten berechnet und
korrekt in den neuen Header geschrieben, sodass die erzeugte Datei mit
anderen CQM-kompatiblen Tools funktioniert.

## Hinweis zu relativen Pfaden

Das Skript löst `-OutputFile` explizit gegen den PowerShell-Standort
(`$PWD`) auf. Das verhindert ein bekanntes PowerShell-Problem, bei dem
relative Pfade in manchen Konsolen (z. B. wenn der Prozess in
`C:\WINDOWS\system32` gestartet wurde) am tatsächlichen Speicherort
vorbeigeschrieben werden und zu „Access denied“-Fehlern führen.

## Kompressionsstrategie

Die Diskettendaten werden als **ein durchgehender RLE-Strom über das
gesamte Abbild** komprimiert (nicht zurückgesetzt an jeder 256-Byte-
Sektorgrenze). Das entspricht der Strategie, die reale, mit dem
DOS-Programm CopyQM.EXE erzeugte CQM-Dateien verwenden — der CQM-Decoder
ist ohnehin komplett sektor-unabhängig, RLE-Läufe dürfen also problemlos
über Sektorgrenzen hinweglaufen.

**Mindest-Lauflänge für RLE-Läufe:** Ein RUN-Chunk kostet immer fix 3 Byte
(2 Byte Länge + 1 Byte Wert), erzwingt danach aber einen neuen
Literal-Chunk mit eigenem 2-Byte-Header, der sonst nicht nötig wäre —
macht 5 Byte Overhead, unabhängig von der Lauflänge L. Bleiben die L
Bytes stattdessen literal, kosten sie schlicht L Byte (kein zusätzlicher
Header, da Teil eines bereits offenen Literal-Chunks). Bei L=5 ist das
exakt gleich teuer (5 vs. 5 Byte) — es gibt dabei **keinen kausal
begründbaren Vorteil**, nur einen rein datenabhängigen Zufallseffekt
darauf, wie sich die Leseposition für den nachfolgenden Text verschiebt.
Einen echten, garantierten Gewinn gibt es erst ab L=6 (6 Byte literal vs.
5 Byte gesplittet = 1 Byte gespart). Der Original-CopyQM/MAME-Algorithmus
verwendet fest L=4 und verschenkt dadurch bei kurzen Läufen Platz (z. B.
kostet ein isolierter 4er-Lauf wie in `"LD HL,0000H"` 5 statt 4 Byte).
Dieses Skript verwendet **L=6** als Schwelle — der einzige Wert, bei dem
ein Splitten ausschließlich dann passiert, wenn es nachweislich hilft —
und erzeugt dadurch auf echten Daten trotzdem noch etwas **kleinere**
Dateien als das Original-Tool.

## Bekannte Einschränkungen

- Es werden keine Kommentarblöcke in neu erzeugten CQM-Dateien geschrieben
  (Kommentarlänge wird immer auf 0 gesetzt). Vorhandene Kommentare in
  Quelldateien werden beim Entpacken korrekt übersprungen.
- Für sehr große Abbilder kann die Verarbeitung (CRC-Berechnung und
  RLE-Kompression, byteweise in reinem PowerShell-Code) einige Sekunden
  bis wenige Minuten dauern.

## Quelle / Lizenzhinweis

Die Portierung basiert auf `cqm_image.c` aus dem MAME-Projekt
(© 2008 Matt Knoth, abgeleitet von LIBDSK © 2001–2005 John Elliott,
GNU LGPL v2+). Dieses Skript selbst enthält keinen Originalcode, sondern
eine funktionale Neuimplementierung der gleichen Logik in PowerShell.
