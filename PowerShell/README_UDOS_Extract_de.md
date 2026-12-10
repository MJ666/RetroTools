# UDOS/NDOS Diskettenformat und Werkzeuge

Dokumentation zu `Extract-UDOS.ps1` (Version 2.0) und `Sektor-Explorer.ps1` und zum zugrunde
liegenden Dateisystem des Robotron P8000 (Betriebssystem UDOS, Dateiverwaltung NDOS).

Quellen: *UDOS-Systemhandbuch* (EAW, Ausgabe 12/86, Abschn. 5), das Dokument `UDOS.TEXT`
(Diskettenaufbau, Belegungsplan, Directory, Deskriptor, Zeigersektoren) und das Handbuch des
k1520DiskTool (Projekt k1520emu).

## 1. Diskettengeometrie

| Parameter | Wert |
|---|---|
| Sektorgröße | 256 Byte |
| Sektoren/Spur | 32 (doppelseitig; Sektor 0–15 Kopf 0, 16–31 Kopf 1) |
| Spuren | 80 (0–79) |
| Bytes/Spur | 8192 |
| Imagegröße | 655.360 Byte |

```
Offset(Record, Spur) = Spur × 8192 + Record × 256        Record 0–31, Spur 0–79
```

Eine **Diskettenadresse** besteht immer aus zwei Byte: `(Record/Sektor, Spur)`. Spur- und
Sektornummern stehen in den Dokumenten hexadezimal (Spur `16H` = 22, `17H` = 23).

## 2. Feste Lage auf jeder formatierten Diskette

| Adresse (Record, Spur) | Offset | Inhalt |
|---|---|---|
| (0, 22) | `0x2C000` | Deskriptor des DIRECTORY |
| (2, 22) | `0x2C200` | erster Zeigersektor des DIRECTORY |
| (0, 23) und (1, 23) | `0x2E000` | Diskettenbelegungsplan (180H Byte) |

## 3. Dateiaufbau: vier Stufen

```
Directory-Eintrag → Deskriptor → Zeigersektor(en) → Datenrekords
 (Name + Zeiger)    (Metadaten)   (Adressliste)       (Inhalt)
```

Der Directory-Eintrag zeigt **nicht** auf die Daten, sondern auf den Deskriptor. Dieser verweist
auf den ersten Zeigersektor, der die (ggf. nicht zusammenhängende) Liste aller Datenrekords enthält.

### 3.1 Directory

Das Directory ist selbst eine Datei (Typ D). Man liest es über seinen Deskriptor bei (0, 22) und
dessen Zeigersektor-Kette; jeder Datenrekord (256 Byte) enthält Einträge, beendet durch `0xFF`:

| Feld | Größe | Inhalt |
|---|---|---|
| Längenbyte | 1 | Bit 0–6 Namenslänge (1–32), Bit 7 = Secret-Flag |
| Name | 1–32 Byte | ASCII |
| Zeiger | 2 Byte | Adresse `(Record, Spur)` des **Deskriptors** |

Ein Eintrag passt nie über zwei Rekords hinweg; ein Rekord mit `0xFF` als erstem Byte ist leer.

### 3.2 Deskriptor (immer 256 Byte)

| Offset | Feld |
|---|---|
| 06/07 | Rückzeiger zum Directory-Rekord |
| 08/09 | Zeiger zum ersten Datenrekord (`FF FF` = keiner) |
| 0A/0B | Zeiger zum letzten Datenrekord |
| 0C | Typ/Subtyp (Bit 4 = B, 5 = A, 6 = D, 7 = P; Bit 0–3 = Subtyp) |
| 0D/0E | Anzahl Datenrekords (16 Bit, little endian) |
| 0F/10 | Rekordlänge (80H … 1000H, meist 100H) |
| 11/12 | Blocklänge |
| 13 | Eigenschaften (Bit 7 = W, 6 = E, 5 = L, 4 = S, 3 = R, 2 = F) |
| 14/15 | Entry Point (nur Typ P) |
| 16/17 | Byteanzahl im letzten Rekord |
| 18–1F | Erstellungsdatum (ASCII `JJMMTT` + 2 Byte) |
| 20–27 | Datum der letzten Änderung |
| 28–77 | Segmentliste (nur Typ P): je 4 Byte Start + Länge, abgeschlossen mit `00 00 00 00` |
| 7A/7B | Low Address (nur Typ P) |
| 7C/7D | High Address (nur Typ P) |
| 7E/7F | Stackgröße (nur Typ P) |
| 80/81 | Zeiger auf den **ersten Zeigersektor** |

Hinweise:
- **Byteanzahl im letzten Rekord = 0** (oder größer als die Rekordlänge) wertet das Skript als
  „letzter Rekord voll" (`effective_byte_count_last_record`).
- Datum: Jahr ≥ 70 wird als 19xx, sonst als 20xx gelesen (`*_iso`-Felder im JSON).
- Plausibilitätsprüfung (`corrupt`): Rekordanzahl größer als die Sektoranzahl der Diskette oder
  Rekordlänge 0 bzw. > 4096.

### 3.3 Zeigersektor (immer 256 Byte)

Die Bytes `00H`–`F9H` bilden **125 Adress-Slots** zu je 2 Byte:

| Offset | Inhalt |
|---|---|
| 00H–F9H | Adressen `(Record, Spur)` der Datenrekords in echter Reihenfolge |
| FA/FB | ADRCTR – Byte-Offset der letzten Eintragung |
| FC/FD | BCKZGR – Adresse des vorherigen Zeigersektors (bzw. des Deskriptors) |
| FE/FF | FORZGR – Adresse des nächsten Zeigersektors, `FFFF` = Ende der Kette |

- Im **ersten** Zeigersektor belegt Slot 0 (Byte 00/01) die **Adresse des Deskriptors**; die
  Datenadressen beginnen bei `02H` (max. 124).
- In allen **Folgeblöcken** beginnen die Datenadressen schon bei `00H` (max. 125). Byte 00/01 ist
  dort *kein* Rückwärtszeiger.

Ein Datenrekord belegt `Rekordlänge / 256` aufeinanderfolgende Sektoren (mindestens einen).

Dateigröße = `(Rekordanzahl − 1) × Rekordlänge + Byteanzahl im letzten Rekord`.

## 4. Diskettenbelegungsplan (Spur 23, Sektor 0–1)

| Offset | Inhalt |
|---|---|
| 000–017 | Diskettenname (24 Byte, mit `0D` aufgefüllt) |
| 018–157 | je Spur 4 Byte, je Sektor 1 Bit (1 = belegt); Bit 7 des ersten Bytes = Sektor 0 |
| 158–176 | Füllbytes (siehe 4.2) |
| 177/178 | Anzahl belegter Sektoren (little endian) |
| 179 | unbenutzt (00H) |
| 17A | Sektoren pro Spur (20H oder 10H) |
| 17B | Anzahl formatierter Spuren (50H oder 28H) |
| 17C/17D | Anzahl freier Sektoren |

### 4.1 Prüfungen von Extract-UDOS.ps1

Das Skript wiederholt die beiden Prüfungen des UDOS-Kommandos `STATUS` und gleicht den Plan
zusätzlich mit allen Dateien ab:

| Code | Schwere | Bedeutung |
|---|---|---|
| `STATS_SUM` | Warnung | belegt + frei ist kein Vielfaches von 32 oder größer als 2560 (*DISK STATISTICS ARE INCONSISTENT*) |
| `STATS_ALLOC` | Warnung | gespeicherte Zähler ≠ gezählte Bits im Plan (*ALLOCATION IS INCONSISTENT*) |
| `UNALLOCATED_REF` | Fehler | ein von Deskriptor, Zeigersektor, Datenrekord oder Directory benutzter Sektor ist im Plan als **frei** markiert – Daten können überschrieben werden |
| `CROSS_LINK` | Fehler | ein Sektor wird von mehr als einer Datei benutzt |
| `INVALID_REF` | Fehler | Adresse außerhalb der Diskette |
| `STATS_COVERAGE` | Info | die Statistik erfasst weniger als 80 Spuren |
| `ORPHAN` | Info | als belegt markiert, aber von keiner Datei benutzt |

### 4.2 Besonderheiten von P8000-Disketten

- Die Zähler erfassen **77 Spuren (2464 Sektoren)**, nicht 2560. Die Spuren 77–79 gehören nicht zur
  Statistik; die Spuren 78 und 79 tragen ein Füllmuster (je 16 von 32 Sektoren als belegt markiert).
- Die Felder 17A/17B enthalten `00` und `4A`/`4B` statt Sektoren/Spur (`20H`/`50H`) wie in
  UDOS.TEXT; sie werden nur als Rohwert (`trailer_bytes_0x179_0x17F`) ausgegeben.
- Die Herkunft einer Diskette lässt sich laut k1520DiskTool-Handbuch an den Füllbytes 158H–176H
  erkennen: `00` = PC 1715, `77` = P8000, `FF` = A5120 (UDOS 5.0). Das Skript gibt daraus das Profil
  `udos1715_ds80_16x256`, `udos_p8000_ds80_16x256` bzw. `udos50_ds80_16x256` als
  `image.filesystem_profile` aus.
- Eine Systemdiskette belegt laut Handbuch zusätzlich 38 Sektoren (4 Sektoren Urlader, 34 Sektoren
  GET/SAVE-Paket); diese erscheinen als `ORPHAN`. Weitere einzelne Sektoren ohne Datei sind meist
  beim Formatieren als defekt markiert oder verloren.

### 4.3 Systembereiche einer Systemdiskette

Auf einer Systemdiskette sind zusätzlich 38 Sektoren belegt (laut Handbuch 4 für den Urlader und 34 für das
GET/SAVE-Programmpaket). Sie gehören zu keiner Datei:

| Bereich | Sektoren | Inhalt |
|---|---|---|
| Urlader | Spur 0 Sektor 0; Spur 16H (22) Sektoren 7, 8, 9 | 80H Byte Urlader, 300H Byte zweiter Lader |
| GET/SAVE-Paket | Spur 21 Sektoren 0–15; Spur 22 Sektoren 12–15; Spur 23 Sektoren 2–15 | 34 Sektoren |

Das Handbuch nennt "Spur 16" für den zweiten Lader; die Spurnummer ist hexadezimal (16H = 22). Die Zuordnung der
GET/SAVE-Sektoren ergibt sich aus den belegten, keiner Datei zugeordneten Sektoren auf Systemdisketten.
Ein Bereich gilt als vorhanden, wenn alle seine Sektoren im Belegungsplan belegt und keiner Datei zugeordnet sind.

## 5. Extract-UDOS.ps1

```powershell
# Analysieren, JSON schreiben, nichts extrahieren:
.\Extract-UDOS.ps1 -Path .\Image.img -DryRun

# Extrahieren, JSON schreiben, je Datei eine .fileinfo:
.\Extract-UDOS.ps1 -Path .\Image.img -OutputDir .\extrahiert -FileInfo
```

| Parameter | Bedeutung |
|---|---|
| `-Path` (Pflicht) | Pfad zum `.img` |
| `-OutputDir` | Zielordner (Default `.\extrahiert`) |
| `-JsonPath` | abweichender Pfad für `metadata.json` |
| `-DryRun` | nur Analyse und JSON, keine Dateien |
| `-FileInfo` | zu jeder extrahierten Datei `<Name>.fileinfo` schreiben |
| `-UnderscoreDots` | Punkte im Namen der Wirtsdatei durch `_` ersetzen |
| `-ExtractSystem` | Systembereiche als `UDOS_BOOTLOADER.bin` (1024 Byte) und `UDOS_GETSAVE.bin` (8704 Byte) schreiben, falls vorhanden (Abschnitt 4.3) |
| `-TrimAtEof` | ASCII-Dateien (Typ A) beim ersten Byte FFH (END OF FILE) abschneiden; Reste dahinter entfallen |
| `-LegacyDirectoryScan` | Directory per Heuristik aus dem ganzen Image rekonstruieren (nur bei defektem Directory) |
| `-NoAllocationCheck` | Belegungsplan nicht prüfen |

**Directory:** Es wird deterministisch über den Deskriptor bei (0, 22) und die Zeigerkette gelesen.
Der Heuristik-Scan (`-LegacyDirectoryScan`) kann Dateien übersehen oder veraltete Einträge aus
freigegebenen Directory-Sektoren liefern.

**Tabellenspalten:** `Sec` = secret, `Frag` = fragmentiert, `Mism` = Rekordanzahl im Deskriptor ≠
gefundene Adressen, `Corr` = Deskriptor unplausibel (wird nicht extrahiert), `Alloc` = Problem mit dem
Belegungsplan (nicht als belegt markiert oder Cross-Link).

**Ausgabenamen:** Windows unterscheidet Groß-/Kleinschreibung nicht, UDOS schon; bei Kollision wird
`~2`, `~3` … angehängt. Reservierte Namen (`CON`, `NUL` …) erhalten ein `_` davor, Namen mit Punkt
oder Leerzeichen am Ende ein `_` am Ende. Der tatsächliche Name steht in `output_name`.

### 5.1 .fileinfo (k1520DiskTool-Format)

Mit `-FileInfo` entsteht neben jeder extrahierten Datei eine Textdatei `<Name>.fileinfo` im Format
des k1520DiskTool (ASCII, Zeilenende LF). Das DiskTool liest sie beim Einfügen (`put`) wieder ein;
ohne sie würde aus einem Programm eine nicht lauffähige Binärdatei. Beispiel (Werte frei gewählt):

```
# k1520DiskTool - Angaben zu 'PROGRAM'.
# Sie stehen NICHT in der Datei selbst.  Beim Einfuegen (`put`) werden sie
# wieder uebernommen.
# Ohne sie kann das Werkzeug nicht wissen, was fuer eine Datei das ist -
# aus einem Programm wuerde eine Binaerdatei, die nicht laeuft.
# Loeschen schadet nur dieser einen Datei; die Zeilenform ist dieselbe wie in
# udos-dateiangaben.txt bzw. cpm-dateiangaben.txt.
fs=udos
name=PROGRAM
typ=P
eig=-
start=4000
satz=256
block=0
rest=256
segment=4000:1024
mem=4000:43FF:0080
zusatz=0
erst=860101
geaend=860315
```

| Schlüssel | Inhalt | Quelle im Deskriptor |
|---|---|---|
| `fs` | Dateisystem, immer `udos` | – |
| `name` | UDOS-Dateiname (der Name der Wirtsdatei darf abweichen) | Directory |
| `typ` | `A`, `B`, `D` oder `P`; bei Subtype ungleich 0 mit dezimalem Subtype, z.B. `P1` | 0C |
| `eig` | Eigenschaften (`W E L S R F`), `-` wenn keine | 13 |
| `start` | Einsprungadresse, hexadezimal | 14/15 |
| `satz` | Rekordlänge, dezimal | 0F/10 |
| `block` | Blocklänge, dezimal | 11/12 |
| `rest` | Byteanzahl im letzten Rekord, **roh** (auch 0) | 16/17 |
| `segment` | **erster Segmentslot** `START:LÄNGE` (Start hex, Länge dezimal), roh | 28–2B |
| `mem` | `LOW:HIGH:STACK`, hexadezimal | 7A–7F |
| `zusatz` | **zweiter Segmentslot** (4 Bytes) als 32-Bit-Zahl in Hex, ohne führende Nullen, `0` wenn leer; roh, bei allen Dateitypen | 2C–2F |
| `segs` | alle Segmente `START+LÄNGE` (beides hex), durch Komma getrennt; **nur bei Programmen (Typ P) mit mehr als einem Segment** (steht nach `zusatz`); ab dem dritten Segment stehen sie nur hier | ab 28 |
| `erst`, `geaend` | Datum `JJMMTT` | 18–1D, 20–25 |

Alle Werte sind die rohen Deskriptorwerte, damit das DiskTool die Datei beim Zurückschreiben exakt
wiederherstellen kann. Deshalb stehen `start`, `segment`, `zusatz` und `mem` auch bei Textdateien
da, mit den Werten, die UDOS dort im Deskriptor hinterlassen hat; `segs` gibt es nur bei Typ P.

Beispiel für ein Programm mit zwei Segmenten (`4000+0400` und `5000+0080`):

```
segment=4000:1024
zusatz=805000
segs=4000+0400,5000+0080
```

`zusatz` ist die Zahl aus den Bytes `00 50 80 00` des zweiten Slots (`0x00805000`), geschrieben ohne
führende Nullen. Bei drei oder mehr Segmenten steht das dritte und jedes weitere nur in `segs`.

**Dateinamen:** Standardmäßig heißt die Wirtsdatei wie die UDOS-Datei (`PROG.S` und
`PROG.S.fileinfo`). Mit `-UnderscoreDots` werden Punkte zu Unterstrichen (`PROG.OBJ` → `PROG_OBJ`
und `PROG_OBJ.fileinfo`); der echte Name bleibt in `name=`.

**Hinweis:** Die Reihenfolge der Buchstaben in `eig=` bei mehreren Eigenschaften ist nicht
dokumentiert; das Skript schreibt `W E L S R F` in dieser Reihenfolge.

### 5.2 metadata.json

```
{
  "generator": "Extract-UDOS.ps1 2.0",
  "image":          { file, size_bytes, tracks, sectors_per_track, sector_size, disk_name, filesystem_profile },
  "directory":      { source, entry_count, record_count_descriptor, record_count_chain,
                      format_errors, duplicate_names, record_addresses },
  "allocation_map": { location, disk_name, stored_statistics, bitmap_counts,
                      allocation_consistent, referenced_sectors, trailer_bytes_0x179_0x17F,
                      unallocated_references, cross_links, invalid_references,
                      orphan_sectors, issues, tracks },
  "system_area":    [ { name, present, file, sectors: [ { record, track } ] } ],
  "files": [ … ]
}
```

Je Datei in `files`:

- `name`, `secret`, `output_name`
- **`descriptor`** – alle Felder aus 3.2 flach (`record`, `track`, `offset`, Zeiger, `type`,
  `subtype`, `properties`, `record_count`, `record_length`, `block_length`, `entry_point`,
  `byte_count_last_record`, `effective_byte_count_last_record`, Datumsfelder inkl. `*_iso`,
  `first_pointer_sector_*`, `segments`, `low_address`, `high_address`, `stack_size`)
- **`pointer_records`** – jeder Zeigersektor der Kette: `record`, `track`, `offset`, `first_block`,
  `entries_start_offset`, `descriptor_pointer_*` (nur im ersten Block), `addresses`, `adrctr`,
  `bckzgr_*`, `forzgr_*`
- abgeleitete Werte: `size_bytes`, `effective_record_count`, `count_mismatch`, `fragmented`,
  `corrupt`
- `allocation`: `ok`, `sectors_used`, `unallocated_sectors`, `cross_linked_sectors`

`count_mismatch = true` bedeutet: die Zeigerkette liefert weniger Adressen, als der Deskriptor
(`record_count`) angibt; es zählt die gefundene Anzahl (`effective_record_count`).
`corrupt = true` bedeutet: der Deskriptor ist unplausibel (siehe 3.2); solche Dateien werden nicht
extrahiert. `allocation_map.tracks` enthält je Spur 32 Zeichen (Zeichen *n* = Sektor *n*, `1` = belegt).

## 6. Sektor-Explorer.ps1

Werkzeug zum manuellen Nachschauen, z. B. um einen als `corrupt` gemeldeten Eintrag zu prüfen.

```powershell
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22                      # roher Sektor
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22 -DecodeDescriptor    # als Deskriptor
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 2 -Track 22 -DecodePointerBlock  # als Zeigersektor
.\Sektor-Explorer.ps1 -Path .\Image.img -DecodeAllocationMap                     # Belegungsplan
.\Sektor-Explorer.ps1 -Path .\Image.img -Offset 0x2c000                          # Byte-Offset
.\Sektor-Explorer.ps1 -Path .\Image.img -FindPattern "4A5B"                      # Hex-Muster
.\Sektor-Explorer.ps1 -Path .\Image.img -FindText "DELETE"                       # Text
.\Sektor-Explorer.ps1 -Path .\Image.img -ShowEmptyRanges                         # leere Bereiche
```

- `-DecodeDescriptor` zeigt zusätzlich die Plausibilitätsprüfung (wie `corrupt`).
- `-DecodePointerBlock` erkennt selbst, ob es sich um einen ersten Zeigersektor (Byte 00/01 =
  BCKZGR) oder einen Folgeblock handelt, und liest die Adressen entsprechend ab `02H` bzw. `00H`.
- `-DecodeAllocationMap` zeigt Diskettenname, gespeicherte Zähler, die Felder 179H–17BH (mit Gültigkeitsprüfung),
  die Rohbytes 17EH/17FH und die Belegung je Spur.

## 7. Hinweise und Einschränkungen

- Der Deskriptor des DIRECTORY kann einen Rekordzähler nennen, der um 1 größer ist als die
  Zeigerkette; erster und letzter Zeiger stimmen dann trotzdem überein. Das wird als
  `count_mismatch` gemeldet.
- Eine Datei kann einen Rekordzähler > 0 bei leerem Zeigersektor haben (erster Zeiger `FF FF`); sie
  wird als leere Datei mit `count_mismatch` ausgegeben.
- Rekordlängen > 256 Byte werden auf `Rekordlänge / 256` aufeinanderfolgende Sektoren abgebildet;
  das ist mit dem Belegungsplan konsistent.
- Die `corrupt`-Erkennung ist eine Plausibilitätsprüfung, keine Prüfsumme.
- Das Directory wird fest bei (0, 22) erwartet; bei Images mit anderem Layout hilft
  `-LegacyDirectoryScan`.
