# MCZ2-Image-Tools (Zilog MCZ/RIO 4.2)

PowerShell-Werkzeuge für Raw-Images des Zilog-MCZ/RIO-4.x-Dateisystems
(77 Zylinder, 2 Seiten, 26 Sektoren pro Spur, aus IMD konvertiert).

| Datei | Zweck |
|---|---|
| `Mcz2Common.ps1` | Gemeinsame Funktionen. Muss im selben Ordner wie die beiden Skripte liegen. |
| `Extract-Mcz2Image.ps1` | Extrahiert alle Dateien mit Metadaten. |
| `MCZ2-SectorExplorer.ps1` | Interaktiver Sektor-Betrachter mit Decodierung der Verwaltungsrecords. |

## Extract-Mcz2Image.ps1

```powershell
.\Extract-Mcz2Image.ps1 -ImagePath .\disk.img
.\Extract-Mcz2Image.ps1 -ImagePath .\disk.img -OutputPath D:\out -WriteFileInfo -IncludeOrphans
```

| Parameter | Bedeutung |
|---|---|
| `-ImagePath` | Raw-Image (erwartete Größe 1021696 Byte). |
| `-OutputPath` | Zielordner. Standard: `<Imagename>_extract` neben dem Image. |
| `-WriteFileInfo` | Schreibt je Datei `<name>.fileinfo` (Layout von Extract-MczImage.ps1 / k1520DiskTool). |
| `-IncludeOrphans` | Rettet zusätzlich Deskriptoren, die nicht im Directory stehen (gelöschte oder veraltete Dateien), nach `_orphans`. |
| `-TrimFill` | Heuristische Dateilänge (Füllbytes 0xFF/0xAA abschneiden, Text bis zum ersten 0xFF) statt der Deskriptor-Formel. |
| `-RawBlocks` | Schreibt die vollständigen 512-Byte-Blöcke ohne Kürzen. |

Ergebnis: die Dateien, `_manifest.json` (Disk-ID, Allokationsmap, je Datei: Zeigerblöcke, Blockliste, Typ, Datum,
Attribute, Größe, Längenquelle, MD5, Probleme) und optional `.fileinfo`-Dateien. Probleme (fehlender Deskriptor,
abweichender Spiegel-Zeigersektor, ungültige Zeiger) erscheinen als Warnungen und im Manifest.

### Dateilänge

Standard: `(Records - 1) * Recordlänge + Bytes im letzten Record` (Deskriptor 0x0D, 0x0F, 0x16). Das ist für
Textdateien exakt. Programme behalten ihr Auffüllen bis zum vollen letzten Record.
Ist die Formel ungültig, greift die ältere Heuristik (`LengthSource` im Manifest zeigt die verwendete Regel).

### .fileinfo

Gleiches Layout wie bei Extract-MczImage.ps1: `fs=udos`, `name`, `typ` (P/D/A/B), `eig` (W E L S R F oder `-`),
`start` (Entry-Point, nur Typ P), `satz` (Recordlänge), `block` (Blocklänge), `rest` (Bytes im letzten Record),
`segment` (`Start:Länge` dezimal), `mem` (`low:high:stack`), `zusatz`, `erst`, `geaend`.
Annahmen: `zusatz` = Subtyp des Deskriptors (Bits 0-3); mehrere
Segmente werden mit Leerzeichen getrennt; `start`/`mem` sind bei anderen Typen als P `0000`. Ungültige Datumsfelder werden
als `000000` mit Kommentarzeile geschrieben.

## MCZ2-SectorExplorer.ps1

```powershell
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img            # interaktiv
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img -Lsn 1145   # einen Sektor ausgeben (LSN ab 1 gezählt)
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img -Track 44 -Sector 0
```

| Befehl | Bedeutung |
|---|---|
| `s <lsn>` / `s 0x478` / `s <spur>:<sek>` | Sektor anzeigen (Hex, ASCII, Klassifizierung und decodierter Record). |
| `ts <spur> <sek>` | Nach Spur (Zylinder*2+Seite, 0..153) und Sektor. |
| `cs <zyl> <seite> <sek>` | Nach Zylinder, Seite und Sektor. |
| `base 0` / `base 1` | Sektorzählung 0..25 (Standard) oder 1..26 (IMD-Stil) für Eingabe und Anzeige. |
| `t <spur>` | Erster Sektor einer Spur. |
| `n` / `p` | Nächster / vorheriger Sektor. |
| `dir` | Directory mit Typ und Datum. |
| `f <name>` | Deskriptorsektoren, Zeigerblock, Erweiterungen und Blockliste einer Datei. |
| `go` | Blockliste des aktuellen Sektors, falls er ein Zeigersektor ist. |
| `map` | Allokationsmap je Zylinder (X = belegter Block). |
| `map owner` | Allokationsmap je Sektor (wie im MCZ-Explorer): `d` Deskriptor, `p` Zeigersektor, `e` Extension, `f` Dateidaten, `R` Verzeichnisdaten, `A` Allokationsmap, `#` belegt ohne Besitzer, `!` zugeordnet aber als frei markiert, `x` beschädigt, `.` frei. Die Ausgabe ist farbig. |
| `map <Name>` | Allokationsmap mit Hervorhebung der Blöcke einer Datei (X). |
| `find <text>` / `find 0x<hex>` | Alle Sektoren durchsuchen. |
| `q` | Beenden. |

Decodiert werden: Datei-Deskriptor, Zeigersektor, Zeiger-Erweiterungssektor.

## Diskettenformat (aus den Images abgeleitet)

**Geometrie.** Das Image ist zylinderweise abgelegt: Zyl0/Seite0, Zyl0/Seite1, Zyl1/Seite0, ... Zylinder 0 / Seite 0
hat 26 x 128 Byte (0xD00 Byte), alle anderen Spuren 26 x 256 Byte. LSN = logische Sektornummer, ab 1 gezählt, in
Dateireihenfolge (LSN 1..26 = die 128-Byte-Sektoren von Spur 0); Offset = `0xD00 + (LSN-27)*256` für LSN >= 27.
Spur = (LSN-1) div 26 (Zyl*2+Seite), Sektor in der Spur = (LSN-1) mod 26 (ab 0 gezählt; `base 1` zeigt 1..26).

**Blöcke.** Allokationseinheit ist ein Block aus 2 Sektoren (512 Byte) = LSN b und b+1 mit ungerader b (in der Spur ab 0
gezählt also gerade Sektornummern 0, 2, 4 ...). Alle Zeiger nennen einen Block über die LSN seines ERSTEN Sektors.
Bei einer Datei ist der Zeigerwert die LSN des Deskriptor-Sektors; der Zeigersektor ist der nächste Sektor (LSN+1).

**Deskriptorsektor** (256 Byte, doppelt abgelegt: primär und Spiegel)

| Offset | Bedeutung |
|---|---|
| 0x04 | File-ID = Zeigerblock der Datei |
| 0x06 | Rückzeiger auf den Directory-Eintrag |
| 0x08 / 0x0A | Erster / letzter Datenrecord (FFFF = keiner) |
| 0x0C | Typ: Bit 7 P, 6 D, 5 A, 4 B; Bits 0-3 Subtyp |
| 0x0D | Anzahl Records (u16) |
| 0x0F / 0x11 | Recordlänge / Blocklänge |
| 0x13 | Eigenschaften: 7 W, 6 E, 5 L, 4 S, 3 R, 2 F |
| 0x14 | Entry-Point (Typ P) |
| 0x16 | Bytes im letzten Record |
| 0x18 / 0x20 | Erstell- / Änderungsdatum, ASCII YYMMDD |
| 0x28 | Segmentliste (Start, Länge), Typ P |
| 0x7A / 0x7C / 0x7E | LOW / HIGH / STACK (Typ P) |
| 0x80 | Spiegel-Zeigerblock |
| 0x88 | Namenslänge, danach der Name |

Der Deskriptor liegt nicht immer direkt vor seinem Zeigersektor (der Deskriptor kann überschrieben sein). Er wird über das Wort
bei 0x04 gefunden.

**Zeigersektor.** Byte 0 = Anzahl, Byte 1 = 1. Einträge ab 0x0A: e0 = primärer Zeigerblock, e1 = Spiegel,
e2 = primär, e3..e[Anzahl] = Datenblöcke in Dateireihenfolge. Das Wort bei Offset 4 (und 8) kann einen
Erweiterungsblock nennen. Primärer und gespiegelter Zeigersektor sind identisch.

**Erweiterungssektor** (große Dateien, deren Blockliste nicht in den Zeigersektor passt). Liegt bei (Erweiterungs-Block-ID - 1).
Byte 0 = Anzahl, Byte 1 = 2, e0 = Besitzer, e1..e[Anzahl] = weitere Datenblöcke, die die Liste des Zeigersektors fortsetzen.

**Directory.** Eine normale Datei namens `DIRECTORY`. Einträge: `[Länge | 0x80 bei Programmen][Name][Wort: Zeigerblock]`,
abgeschlossen mit 0xFF. Der erste Eintrag ist das Directory selbst.

**Allokationsmap** (LSN 1253/1254). 24 Byte Disk-ID, danach 154 Wörter ab 0x18, eines je Spur: Bit n = Block n der
Spur ist belegt (13 Blöcke, Bits 13..15 sind als Füllung auf 1 gesetzt). Belegte Sektoren (u32 bei 0x177), Disktyp
(Byte 0x17B), freie Sektoren (u32 bei 0x17C). Belegte + freie Sektoren = Gesamtzahl der Sektoren, passend zur Bitmap.

**Dateien außerhalb des Directorys.** Deskriptoren, die nicht im Directory stehen sind Reste gelöschter Dateien. `-IncludeOrphans` rettet sie.

## Offene Punkte

* Die Bedeutung der Deskriptorfelder 0x00, 0x02 und der Wörter bei 0x82 / 0x84 ist unbekannt.
* Unterverzeichnisse wurden in den untersuchten Images nicht gefunden; ausgewertet wird nur das Root-`DIRECTORY`.
* Images mit anderer Größe oder Geometrie werden nicht unterstützt (bei anderer Größe erscheint eine Warnung).
