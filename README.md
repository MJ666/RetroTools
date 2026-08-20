# UDOS_Extract
Tool to extract Robotron UDOS floppy image files

# UDOS/NDOS Diskettenformat & Extraktionsskript

Kurzdokumentation zu `Extract-UDOS.ps1` und dem zugrunde liegenden
Dateisystem des Robotron P8000 (Betriebssystem UDOS, Dateiverwaltung NDOS).
Quelle: *UDOS-Systemhandbuch*, EAW, Ausgabe 12/86, Abschnitt 5–5.2.4.

## 1. Diskettengeometrie

| Parameter | Wert |
|---|---|
| Sektorgröße | 256 Byte |
| Sektoren/Spur | 32 (doppelseitiges 80-Spur-Format) |
| Spuren | 80 (0–79) |
| Bytes/Spur | 8192 |
| Gesamtgröße | 655.360 Byte |

**Adressberechnung:**
```
Offset(Record, Spur) = Spur × 8192 + Record × 256
```
`Record` läuft 0–31, `Spur` 0–79. Eine „Adresse" auf der Diskette ist
immer dieses Byte-Paar `(Record, Spur)`.

## 2. Dreistufiger Aufbau einer Datei

```
Directory-Eintrag  →  Deskriptor  →  Zeigersektor(-Kette)  →  Datenrekords
   (Name+Zeiger)      (Metadaten)      (Adressliste)           (Inhalt)
```

Der Directory-Eintrag zeigt **nicht** direkt auf die Daten, sondern auf
den Deskriptor. Der Deskriptor wiederum verweist auf den ersten
Zeigersektor, der die tatsächliche (ggf. nicht-sequentielle) Liste aller
Datenrekord-Adressen enthält. Das erlaubt fragmentierte Dateien.

### 2.1 Directory (Abschn. 5.2.2)

Pro Datei ein Eintrag, Sektoren mit `0xFF` terminiert:

| Feld | Größe | Inhalt |
|---|---|---|
| Längenbyte | 1 | Bit 0–6 = Namenslänge (1–32), Bit 7 = Secret-Flag |
| Name | 1–32 Byte | ASCII |
| Zeiger | 2 Byte | Adresse `(Record, Spur)` des **Deskriptors** |

### 2.2 Deskriptor (Abschn. 5.2.3, immer 256 Byte)

| Offset | Feld |
|---|---|
| 06/07 | Rückzeiger zum Directory-Sektor |
| 08/09 | Zeiger zum ersten Datenrekord |
| 0A/0B | Zeiger zum letzten Datenrekord |
| 0C | Typ/Subtyp (Bit4=B, Bit5=A, Bit6=D, Bit7=P; Bit0–3=Subtyp) |
| 0D/0E | Anzahl Datenrekords (16-Bit LE) |
| 0F/10 | Rekordlänge (meist 256) |
| 11/12 | Blocklänge |
| 13 | Eigenschaften (Bit7=W, 6=E, 5=L, 4=S, 3=R, 2=F) |
| 14/15 | Entry Point (nur Typ P) |
| 16/17 | Byteanzahl im letzten Rekord |
| 18–1F | Erstellungsdatum (ASCII JJMMTT + 2 Byte) |
| 20–27 | Datum letzte Änderung |
| 28–67 | bis zu 16 Segmente (nur Typ P; je 4 Byte: Start+Länge) |
| 7A/7B | Low Address (nur Typ P) |
| 7C/7D | High Address (nur Typ P) |
| 7E/7F | Stack-Größe (nur Typ P) |
| 80/81 | Zeiger zum **ersten Zeigersektor** |

Ein Segment gilt als unbelegt, sobald Start **und** Länge beide `0x0000`
oder beide `0xFFFF` sind.

### 2.3 Zeigersektor (Abschn. 5.2.4, immer 256 Byte)

| Offset | Feld |
|---|---|
| 00/01 | Rückwärtszeiger (zum vorherigen Block bzw. zum Deskriptor beim ersten Block) |
| 02–F9 | bis zu 124 Adressen `(Record, Spur)` der Datenrekords, in echter Reihenfolge |
| FA/FB | ADRCTR – Byte-Offset des letzten gültigen Eintrags |
| FC/FD | BCKZGR – Adresse des vorherigen Zeigersektors |
| FE/FF | FORZGR – Adresse des nächsten Zeigersektors, `0xFFFF` = Ende |

Dateigröße = `(Datenrekord-Anzahl − 1) × Rekordlänge + Byteanzahl im letzten Rekord`.

## 3. Extract-UDOS.ps1 – Nutzung

```powershell
# Nur anzeigen + JSON schreiben, keine Dateien extrahieren:
.\Extract-UDOS.ps1 -Path .\Image.img -DryRun

# Extrahieren + JSON-Metadaten:
.\Extract-UDOS.ps1 -Path .\Image.img -OutputDir .\extrahiert
```

Parameter:
- `-Path` (Pflicht): Pfad zum `.img`
- `-OutputDir`: Zielordner (Default `.\extrahiert`)
- `-JsonPath`: abweichender Pfad für `metadata.json`
- `-DryRun`: nur Analyse, kein Dateischreiben

## 4. JSON-Struktur (`metadata.json`)

Pro Datei ein Objekt mit drei Bereichen:

- **`descriptor`** – alle Felder aus 2.2, flach (inkl. `segments`,
  `low_address`, `high_address`, `stack_size` bei Typ P)
- **`pointer_records`** – Liste aller Zeigersektoren der Kette, je mit
  allen Feldern aus 2.3 (`addresses`, `adrctr`, `bckzgr_*`, `forzgr_*`)
- **abgeleitete Werte** – `size_bytes`, `effective_record_count`,
  `count_mismatch`, `fragmented`, `corrupt`

`count_mismatch = true` bedeutet: die Zeigersektor-Kette liefert weniger
Adressen als der Deskriptor (`record_count`) angibt – eine reale, seltene
Inkonsistenz auf der Original-Diskette, kein Skriptfehler. In diesem Fall
wird die tatsächlich gefundene Anzahl (`effective_record_count`)
verwendet.

`corrupt = true` bedeutet: der Deskriptor selbst enthält unplausible Werte
(`record_count` größer als auf der Diskette überhaupt möglich, oder eine
unplausible Rekordlänge) – typischerweise ein gelöschter/beschädigter
Directory-Eintrag, dessen Zeiger ins Leere bzw. auf `0xFF`-gefüllte
Bereiche zeigt. Solche Dateien werden nicht extrahiert (keine falschen/
leeren Dateien), sondern übersprungen; die rohen Deskriptor-Werte bleiben
im JSON erhalten.

## 5. Sektor-Explorer.ps1 – Nutzung

Werkzeug zum manuellen Nachschauen im Image – z.B. um einen von
`Extract-UDOS.ps1` als `corrupt` gemeldeten Eintrag zu prüfen, oder um
neue/unbekannte Disketten-Layouts zu erkunden.

```powershell
# Rohen Sektor anzeigen:
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22

# Denselben Sektor als Deskriptor decodieren (Klartext aller Felder aus 2.2):
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22 -DecodeDescriptor

# Einen Zeigersektor decodieren (Klartext aller Felder aus 2.3):
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 2 -Track 22 -DecodePointerBlock

# Byte-Offset statt (Record,Spur):
.\Sektor-Explorer.ps1 -Path .\Image.img -Offset 0x2c000

# Hex-Muster / Text suchen:
.\Sektor-Explorer.ps1 -Path .\Image.img -FindPattern "0F16"
.\Sektor-Explorer.ps1 -Path .\Image.img -FindText "DELETE"

# Leere/gelöschte Bereiche auflisten (0xE5- oder 0xFF-gefüllt):
.\Sektor-Explorer.ps1 -Path .\Image.img -ShowEmptyRanges
```

`-DecodeDescriptor` zeigt zusätzlich eine **Plausibilitätsprüfung**
(dieselbe Logik wie das `corrupt`-Flag in `Extract-UDOS.ps1`) – so lässt
sich direkt nachvollziehen, warum eine Datei als beschädigt eingestuft
wurde.

## 6. Bekannte Einschränkungen

- Format wurde am realen Datenträger verifiziert, aber nicht gegen jede
  denkbare NDOS-Variante getestet.
- `count_mismatch`-Fälle betreffen meist die `DIRECTORY`-Datei selbst
  oder sehr große Dateien.
- Rekordlängen ≠ 256 Byte (80H, 200H, 400H, 800H, 1000H laut Handbuch)
  wurden nicht an einem echten Beispiel verifiziert.
- Die `corrupt`-Erkennung ist heuristisch (Plausibilitätsschwellen), kein
  Abgleich mit einer echten Prüfsumme – in seltenen Grenzfällen könnte
  eine stark fragmentierte, aber echte Datei fälschlich als beschädigt
  markiert werden. Im Zweifel mit `Sektor-Explorer.ps1 -DecodeDescriptor`
  manuell nachprüfen.
