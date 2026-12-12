# MCZ-Image-Werkzeuge

Drei PowerShell-Skripte für Diskettenimages des Zilog MCZ (Dateisystem RIO/ZDOS):

| Skript | Zweck |
|---|---|
| `Extract-MczImage.ps1` | Extrahiert alle Dateien mit Metadaten (`manifest.csv`, `.fileinfo`, Zeitstempel). |
| `MCZ-SectorExplorer.ps1` | Erkundet ein Image: Allocation Map, Sektoren, Zeiger, CRC, Dateien. Nur lesend. |
| `Update-MczCrc.ps1` | Berechnet fehlende Sektor-CRCs (gespeicherte CRC `0000`) und speichert das Ergebnis als neues Image. |

Sprache aller Skripte (Kommentare, Meldungen): Englisch.

## 1. Image-Format

- 77 Spuren x 32 Sektoren x 136 Bytes = 335104 Bytes, in Spur-/Sektor-Reihenfolge. Manche Images haben eine 78. Spur (Spur 77, 339456 Bytes); die Skripte erkennen das an der Image-Größe. Die Statistik der Allocation Map (belegte/freie Sektoren) umfasst immer die Spuren 0-76.
- Sektor (136 Bytes): Sektornummer (`0x80 | Sektor`), Spurnummer, 128 Datenbytes, Rückwärtszeiger (2), Vorwärtszeiger (2), CRC (2).
- Zeiger sind (Sektor, Spur); `FFFF` bedeutet Kettenende.
- CRC: CRC-16, Polynom `0x8005`, Startwert 0, MSB zuerst, Big Endian gespeichert. Sie deckt die 134 Bytes davor ab (Kopf, Daten, beide Zeiger). Eine gespeicherte CRC `0000` bedeutet „keine CRC aufgezeichnet“ (Utility-Disketten); so ein Sektor gilt als korrekt und wird getrennt gezählt.
- Dateien sind doppelt verkettete Ketten aus Records. Ein Record besteht aus 1 bis 8 physisch aufeinanderfolgenden Sektoren; nur der erste Sektor eines Records trägt sinnvolle Zeiger.
- Die Datei `DIRECTORY` enthält die Einträge `[Länge+S-Bit][Name][Sektor][Spur]`, abgeschlossen mit `FF`. Jede Datei hat einen Deskriptor (ein Sektor).

### Deskriptor (Offsets in den 128 Datenbytes, Little Endian)

| Offset | Bedeutung |
|---|---|
| 0x04-0x05 | Datei-ID (file ID) |
| 0x06-0x07 | Directory-Sektor, der den Eintrag enthält |
| 0x08-0x09 / 0x0A-0x0B | erster / letzter Record |
| 0x0C | Typ: Bit 7 P, Bit 6 D, Bit 5 A, Bit 4 B, Bits 0-3 Subtyp |
| 0x0D-0x0E | Anzahl Records |
| 0x0F-0x10 | Recordlänge in Bytes |
| 0x11-0x12 | Blocklänge |
| 0x13 | Eigenschaften: Bit 7 W schreibgeschützt, 6 E löschgeschützt, 5 L Merkmale geschützt, 4 S geheim, 3 R wahlfreier Zugriff, 2 F Force-Laden, 1-0 reserviert |
| 0x14-0x15 | Startadresse (Entry Point) |
| 0x16-0x17 | Bytes im letzten Record |
| 0x18-0x1D | Erstellungsdatum, ASCII `YYMMDD` |
| 0x20-0x25 | Datum der letzten Änderung, ASCII `YYMMDD` |
| 0x28... | bis zu 16 Speichersegmente (Start, Länge); unbenutzt = `FFFF` |
| 0x7A / 0x7C / 0x7E | LOW / HIGH / STACK |

Die Bitbelegung von Typ und Eigenschaften folgt dem Z80-RIO-Handbuch (OPEN-Request). 

Directory-Eintrag: 1 Byte (Bit 0-6 Länge des Dateinamens, maximal 32; Bit 7 Dateieigenschaft S), der Name, 2 Bytes Diskettenadresse des Deskriptors (Sektor, Spur). Im Manifest steht `NameFlags` auf `0x80`, wenn Bit 7 gesetzt ist.

### Allocation Map

Spur 23, Sektoren 0-2; die 3 x 128 Datenbytes werden als ein Block von 384 Bytes gelesen.

| Offset | Bedeutung |
|---|---|
| 0x000-0x017 | DSKID: Diskettenname (24 Bytes) |
| 0x018-0x14F | SECMAP: Belegungsbitmap, 4 Bytes je Spur (78 x 4 = 312 Bytes, Spur 77 existiert nicht); gesetztes Bit = Sektor belegt |
| 0x150-0x176 | TRKMAP: 39 Bytes (78 / 2), ein Nibble je Spur (High-Nibble = gerade Spur, Low-Nibble = ungerade Spur); Werte siehe unten |
| 0x177-0x178 | Anzahl belegter Sektoren (Little Endian) |
| 0x179-0x17A | quarter tracks used (Little Endian) |
| 0x17B | unallocated tracks (Little Endian) |
| 0x17C-0x17D | Anzahl freier Sektoren (Little Endian) |

TRKMAP-Werte (ein Nibble je Spur):

| Wert | Bedeutung |
|---|---|
| `F` | DIRECTORY TRACK UNAVAILABLE: für den nicht verfügbaren Directory-Track (Spur 22) |
| `8` | SYSTEM TRACKS UNAVAILABLE: für die beiden bei einer Systemdiskette zusätzlich belegten Spuren (beim Beispiel-Image Spur 21 und 23) |
| `7` | UNALLOCATED SINGLE SECTOR TRACKS |
| `3` | Initialwert für die ersten 22 Spuren; seine genaue Bedeutung kommentiert der Quelltext nicht |

Bitreihenfolge: Sektor `s` einer Spur ist Byte `s / 8`, Bit `7 - (s mod 8)` (byteweise, höchstwertiges Bit zuerst). Mit dieser Reihenfolge ist in den Beispiel-Images jeder Sektor, der zu einer Datei gehört, als belegt markiert. Bei allen drei Beispiel-Images ergibt belegt + frei = 2464, und beide Zahlen stimmen mit der Bitmap überein.

## 2. Extract-MczImage.ps1

```powershell
.\Extract-MczImage.ps1 -Image .\disk.MCZ -OutDir .\out
.\Extract-MczImage.ps1 .\disk.MCZ -LogDetail -DotsToUnderscore
```

Für jeden Directory-Eintrag schreibt das Skript die Datei, eine `<Datei>.fileinfo` und eine Zeile in `manifest.csv`.

| Parameter | Bedeutung |
|---|---|
| `-Image` | Image-Datei (Pflicht, Position 0). |
| `-OutDir` | Zielordner (Standard: `<Imagename>_extract` neben dem Image). |
| `-ListOnly` | Nur Directory lesen und `manifest.csv` schreiben; keine Dateien extrahieren. |
| `-TextCrLf` | CR in Textdateien (Typ A) in CR+LF umwandeln. |
| `-NoTimestamps` | Dateizeiten nicht aus den Deskriptor-Daten setzen. Sonst gilt: Erstellungszeit = erstes Datum, Schreibzeit = zweites Datum; das Ergebnis steht in der Manifest-Spalte `TimestampStatus`. |
| `-NoFileInfo` | Keine `.fileinfo`-Dateien schreiben. |
| `-Log` | Die gesamte Ausgabe zusätzlich nach `<OutDir>\extract.log` schreiben. |
| `-LogDetail` | Schließt `-Log` ein; protokolliert zusätzlich jeden Sektor (Kopf, Zeiger, gespeicherte/berechnete CRC, Ergebnis) und die Record-Kette jeder Datei. |
| `-NoCrcCheck` | Nur den Sektorkopf prüfen, nicht die CRC. |
| `-NoSalvage` | Ein beschädigter Sektor beendet die Datei. Standardmäßig wird er mit 0x00 gefüllt und die Kette über den Rückwärtszeiger des nächsten Records fortgesetzt; die Datei bekommt den Status `Partial ...`. |
| `-RecoverOrphans` | Deskriptoren ohne Directory-Eintrag zusätzlich als `ORPHAN_<Sektor>_<Spur>` extrahieren (der Name ist verloren; auch Deskriptoren gelöschter Dateien können auftauchen). |
| `-NoMapCheck` | Allocation-Map-Prüfung überspringen (siehe unten). |
| `-DotsToUnderscore` | `FORLIB.OBJ` wird zu `FORLIB_OBJ` (wie in den k1520DiskTool-Beispielen). Der Originalname bleibt in `name=`. |
| `-Tracks`, `-SectorsPerTrack` | Geometrie. `-Tracks` wird standardmäßig aus der Image-Größe erkannt (335104 Bytes = 77 Spuren, 339456 Bytes = 78 Spuren); `-SectorsPerTrack` ist 32. |

### Ausgabe

- **`manifest.csv`** (Trennzeichen `;`, UTF-8): Name, NameFlags, Type, TypeLetter, Subtype, Properties, PropertyLetters, EntryPoint, Low, High, Stack, Segments, RecordLength, Records, Size, Created, Modified, CreatedDate, ModifiedDate, TimestampStatus, DescriptorAddress, FirstRecord, LastRecord, Status, OutputFile, DescriptorHex, UserAreaHex.
- **`.fileinfo`** im Key=Value-Format des k1520DiskTool: `fs, name, typ, eig, start, satz, block, rest, segment, mem, zusatz, erst, geaend`. Die Schlüssel sind absichtlich deutsch. `eig` ist `-`, wenn kein Eigenschaftsbit gesetzt ist; `segment` ist leer und `mem` ist `0000:0000:0000`, wenn der Deskriptor keine Angaben enthält. Ungültige Daten werden als `000000` mit Kommentar geschrieben.
- **Statuswerte:** `OK`, `Partial: damaged records (filled with 0x00): ...`, `Pointer error at record ...`, `Directory file (not extracted)`, `Damaged descriptor sector ...`.

### Allocation-Map-Prüfung

Ohne `-NoMapCheck` dekodiert das Skript die Allocation Map (Spur 23, Sektoren 0-2) und meldet in Konsole und Log: Diskettenname, belegte/freie Sektoren laut Statistik und ob sie mit der Bitmap übereinstimmen. Danach vergleicht es die Bitmap mit den Sektoren aller gefundenen Dateien (Deskriptoren, Record-Ketten, Directory, die Map selbst): Sektoren von Dateien, die als *frei* markiert sind, ergeben eine Warnung; als *belegt* markierte Sektoren ohne Besitzer werden nur gezählt (gelöschte Dateien, reservierter/System-Bereich, wegen Beschädigung unerreichbare Ketten). Mit `-LogDetail` listet das Log sie je Spur auf (`[MAP]`-Zeilen).

### Beschädigte Images

Manche Dumps haben beschädigte Sektoren (typisch Sektor 0 vieler Spuren: falscher Kopf, falsche CRC). Das Skript

1. findet `DIRECTORY` nur über intakte Sektoren;
2. scannt bei unbrauchbarer Directory-Datei alle Sektoren nach Directory-Einträgen;
3. ersetzt beschädigte Sektoren durch 0x00 und findet den nächsten Record über den Rückwärtszeiger-Index (Salvage);
4. meldet alles als Warnung und im Manifest-Status.

### Zeitstempel

Die Deskriptor-Daten haben zweistellige Jahre (in den Beispiel-Images 1977-1980). Windows-Dateisysteme, die das Datum nicht speichern können (zum Beispiel FAT/exFAT vor 1980), ändern oder verweigern es; das Skript liest die Zeiten zurück und meldet Abweichungen in `TimestampStatus`. Einige Dateien haben ein ungültiges Erstellungsdatum (`FF00FF00FF00`); für diesen Wert wird keine Zeit gesetzt.

## 3. MCZ-SectorExplorer.ps1

```powershell
.\MCZ-SectorExplorer.ps1 .\disk.MCZ                          # Kommando-Prompt "mcz:" (Standard)
.\MCZ-SectorExplorer.ps1 .\disk.MCZ -Command "info; check"   # Kommandos ausführen und beenden
.\MCZ-SectorExplorer.ps1 .\disk.MCZ -Command "sector 0 22" -Interactive
```

| Parameter | Bedeutung |
|---|---|
| `-Image` | Image-Datei (Pflicht, Position 0). |
| `-Command` | Kommandos, getrennt durch `;`. Danach beendet sich das Skript, außer `-Interactive` ist angegeben. |
| `-Interactive`, `-i` | Kommando-Prompt öffnen. Das ist ohne `-Command` der Standard; nur zusammen mit `-Command` nötig. |
| `-MapTrack` | Optional. Spur der Allocation Map (Standard 23). `-MapTrack` allein und `-MapTrack 23` sind beide zulässig; normalerweise weglassen. |
| `-NoColor` | Ausgabe ohne Farben. |
| `-Tracks`, `-SectorsPerTrack` | Geometrie. `-Tracks` wird standardmäßig aus der Image-Größe erkannt (335104 Bytes = 77 Spuren, 339456 Bytes = 78 Spuren); `-SectorsPerTrack` ist 32. |

### Kommandos

Sektoradressen sind `<s> <t>` oder `<s>/<t>` (Sektor, Spur, dezimal; `0x..` geht ebenfalls).

| Kommando | Bedeutung |
|---|---|
| `info` | Diskettenname, Statistik gegen Bitmap, TRKMAP, Zustand der Map-Sektoren, Zustand des Directory. |
| `map [alloc\|owner]` | Raster aller Sektoren. `alloc`: `#` belegt, `.` frei, `x` beschädigt (Sektor-/Spur-Kopf falsch, oder gespeicherte CRC falsch und ungleich `0000`). `owner`: `d` Deskriptor, `f` Dateidaten, `R` Directory, `A` Allocation Map, `#` belegt ohne Besitzer, `!` besitzt, aber als frei markiert, `x` beschädigt. |
| `track <t>` | Alle Sektoren einer Spur: Kopf, Zeiger, CRC, Bitmap-Bit, Besitzer. |
| `sector <s> <t> [n]` | `n` aufeinanderfolgende Sektoren ab `<s>/<t>` (Standard 1): Kopf, Zeiger, CRC, Bitmap, Besitzer, Hexdump, Interpretation (Deskriptor oder Directory-Einträge). |
| `next` / `prev` | Vorwärts- / Rückwärtszeiger des aktuellen Sektors folgen. |
| `ls` | Directory-Liste (Typ, Eigenschaften, Records, Größe, Daten, Deskriptor, Kettenzustand). |
| `desc <s> <t>` oder `desc <Name>` | Einen Deskriptor-Record Feld für Feld dekodieren: Offset, Rohbytes, Wert (Typ- und Eigenschaftsbits im Klartext, Daten, Segmente, LOW/HIGH/STACK), Hexdump des Benutzerbereichs und Plausibilitätsprüfungen (Typbit, Zeiger, Rückwärtszeiger des ersten Records, Directory-Eintrag, Daten, Record-Kette). Auch nützlich, um zu prüfen, ob ein Sektor überhaupt ein Deskriptor ist. |
| `file <Name>` | Deskriptor und Sektorkette einer Datei (Platzhalter `*` `?`). |
| `owner <s> <t>` | Zu welcher Datei ein Sektor gehört. |
| `find <Text>` | ASCII-Text in allen Sektoren suchen; `find hex 1A2B3C` sucht Bytes. Treffer über zwei Sektoren hinweg werden nicht gefunden. |
| `check` | Gegenprüfung: Statistik gegen Bitmap, Bitmap gegen Dateien, beschädigte Sektoren, Record-Ketten. |
| `help`, `quit` | |

### `check`-Ergebnis lesen

- *Belegt/frei weicht von der Bitmap ab*: Statistikfelder und Bitmap stimmen nicht überein.
- *Gehört zu einer Datei, ist aber als frei markiert*: dürfte auf einer konsistenten Diskette nicht vorkommen.
- *Als belegt markiert, aber ohne Besitzer*: an sich kein Fehler; gelöschte Dateien, reservierte oder System-Bereiche (zum Beispiel Spur 21 und der Rest der Spuren 22 und 23 beim RIO-2.2-Image) oder durch Beschädigung unerreichbare Ketten.
- *Beschädigte Sektoren*: Kopf oder CRC falsch; die betroffenen Dateien werden aufgelistet.

Ist der `DIRECTORY`-Deskriptor beschädigt, nutzt der Explorer denselben Sektor-Scan wie das Extract-Skript und sagt das in `info`.

## 4. Update-MczCrc.ps1

Manche Images (zum Beispiel Utility-Disketten) haben in den Sektoren die CRC `0000`. Das Skript berechnet die fehlenden CRCs und speichert das Ergebnis als **neues** Image; das Quell-Image wird nie verändert.

```powershell
.\Update-MczCrc.ps1 .\utility.MCZ                          # schreibt utility_crc.MCZ
.\Update-MczCrc.ps1 .\utility.MCZ .\fixed.MCZ -ListOnly   # nur Bericht
```

| Parameter | Bedeutung |
|---|---|
| `-Image` | Quell-Image (Pflicht, Position 0). |
| `-OutImage` | Neues Image (Position 1). Standard: `<Name>_crc<Endung>` neben der Quelle. Muss sich vom Quell-Image unterscheiden. |
| `-IncludeBadHeaders` | Auch die CRC von Sektoren mit CRC `0000` berechnen, deren Sektor-/Spur-Kopf falsch ist. |
| `-ListOnly` | Nur berichten; keine Datei schreiben. |
| `-Force` | Ein vorhandenes `-OutImage` überschreiben. |
| `-Tracks`, `-SectorsPerTrack` | Geometrie. `-Tracks` wird standardmäßig aus der Image-Größe erkannt (335104 Bytes = 77 Spuren, 339456 Bytes = 78 Spuren); `-SectorsPerTrack` ist 32. |

Regeln: Gespeicherte CRC `0000` und korrekter Kopf: CRC wird berechnet und gespeichert. Gespeicherte CRC `0000` und falscher Kopf: unverändert (außer mit `-IncludeBadHeaders`). Gespeicherte CRC ungleich `0000`: unverändert; falsche werden als Warnung gemeldet. Das Skript liest das neue Image zurück und meldet, wie viele Sektoren noch keine oder eine falsche CRC haben.

## 5. Ergebnisse der Beispiel-Images

| Image | Diskettenname | Belegt / frei | Dateien |
|---|---|---|---|
| `13-3001-03_MCZ-PDS_RIO_2-2` | `13-3001-03 MCZ RIO 2.2` | 1904 / 560 | 69 Einträge |
| `13-3208-02_RIO_COMMANDS_SOURCE_1_OF_2` | `13-3208-02 RIO CMD S1` | 2220 / 244 | 26 Einträge |
| `13-3222-02_RIO_EDIT_SOURCES_REL_2_2` | `13-3222-02 RIO EDIT SRCS` | 773 / 1691 | 21 Einträge (DIRECTORY-Deskriptor beschädigt) |

## 6. Bekannte Grenzen

- Die Bedeutung des TRKMAP-Wertes `3` ist im Quelltext nicht kommentiert.
- Beschädigte Sektoren lassen sich nicht rekonstruieren; ihr Inhalt ist verloren (beim Extrahieren mit 0x00 gefüllt).
- Ob das k1520DiskTool `.fileinfo`-Dateien für A- und B-Dateien mit leerem `segment=` akzeptiert, ist nicht verifiziert.
