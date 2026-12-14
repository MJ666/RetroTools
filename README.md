# PowerShell-Skripte — Übersicht / Overview

Dieses Verzeichnis enthält PowerShell-Skripte zur Konvertierung und Extraktion
alter Diskettenformate und Dokumentformate (WordStar, CopyQM, UDOS/NDOS, MCZ/RIO, MCZ2/RIO 4.x).
Jedes Skript ist in einer eigenen README-Datei auf Deutsch
und Englisch dokumentiert.

*This directory contains PowerShell scripts for converting and extracting
legacy disk and document formats (WordStar, CopyQM, UDOS/NDOS, MCZ/RIO, MCZ2/RIO 4.x).
Each script is documented in its own README file, in
German and English.*

---

## Skripte / Scripts

| Skript / Script | Beschreibung (DE) | Description (EN) | README |
|---|---|---|---|
| `Convert-WordStarToRtf.ps1` | Konvertiert WordStar-3.x-Dokumente (`.WS`) in RTF-Dateien, inkl. Umlauten, Fett/Unterstrichen, Kopf-/Fußzeilen und Seitenumbrüchen. | Converts WordStar 3.x documents (`.WS`) to RTF, including umlauts, bold/underline, headers/footers, and page breaks. | [DE](./PowerShell/README_WStoRTF_de.md) · [EN](./PowerShell/README_WStoRTF_en.md) |
| `Convert-CqmImage.ps1` | Konvertiert Diskettenabbilder zwischen dem CopyQM-Format (`.cqm`) und unkomprimierten RAW-Sektorabbildern (`.img`/`.dsk`), in beide Richtungen. | Converts floppy disk images between CopyQM format (`.cqm`) and uncompressed RAW sector images (`.img`/`.dsk`), in both directions. | [DE](./PowerShell/README_Convert_CqmImage_de.md) · [EN](./PowerShell/README_Convert_CqmImage_en.md) |
| `Extract-UDOS.ps1` + `Sektor-Explorer.ps1` | Extrahiert Dateien aus UDOS/NDOS-Diskettenabbildern (Robotron P8000) und bietet ein Werkzeug zur manuellen Sektor-Inspektion. | Extracts files from UDOS/NDOS disk images (Robotron P8000) and provides a tool for manual sector inspection. | [DE](./PowerShell/README_UDOS_Extract_de.md) · [EN](./PowerShell/README_UDOS_Extract_en.md) |
| `Extract-MczImage.ps1` + `MCZ-SectorExplorer.ps1` + `Update-MczCrc.ps1` | Extrahiert Dateien samt Metadaten (`manifest.csv`, `.fileinfo`, Zeitstempel) aus Zilog-MCZ-Diskettenabbildern (RIO/ZDOS, 77 × 32 × 136 Bytes, CRC-Prüfung, Allocation-Map-Test, Rettung beschädigter Sektoren) und bietet einen Explorer für Sektoren, Zeiger, CRC, Allocation Map und Deskriptoren; `Update-MczCrc.ps1` berechnet fehlende Sektor-CRCs (CRC 0000) und speichert ein neues Image. | Extracts files with their metadata (`manifest.csv`, `.fileinfo`, timestamps) from Zilog MCZ disk images (RIO/ZDOS, 77 × 32 × 136 bytes, CRC check, allocation map test, salvage of damaged sectors) and provides an explorer for sectors, pointers, CRC, allocation map and descriptors; `Update-MczCrc.ps1` calculates missing sector CRCs (CRC 0000) and saves a new image. | [DE](./PowerShell/README_MCZ_Extract_de.md) · [EN](./PowerShell/README_MCZ_Extract_en.md) |
| `Extract-Mcz2Image.ps1` + `MCZ2-SectorExplorer.ps1` + `Mcz2Common.ps1` | Extrahiert alle Dateien samt Metadaten (`_manifest.json`, optional `.fileinfo`) aus RAW-Abbildern des Zilog-MCZ/RIO-4.x-Dateisystems (aus IMD konvertiert, 77 Zylinder, 2 Seiten, 26 Sektoren pro Spur), rettet auf Wunsch gelöschte Dateien und bietet einen interaktiven Sektor-Explorer für Verwaltungsrecords, Directory und Allocation Map; `Mcz2Common.ps1` enthält die gemeinsamen Funktionen. | Extracts all files with their metadata (`_manifest.json`, optionally `.fileinfo`) from raw images of the Zilog MCZ/RIO 4.x file system (converted from IMD, 77 cylinders, 2 sides, 26 sectors per track), optionally recovers deleted files, and provides an interactive sector explorer for management records, directory and allocation map; `Mcz2Common.ps1` holds the shared functions. | [DE](./PowerShell/README_MCZ2_Extract_de.md) · [EN](./PowerShell/README_MCZ2_Extract_en.md) |

---

## Verzeichnisstruktur / Directory structure

```
./
├── README.md                          ← diese Datei / this file
└── PowerShell/
    ├── Convert-WordStarToRtf.ps1
    ├── README_WStoRTF_de.md
    ├── README_WStoRTF_en.md
    ├── Convert-CqmImage.ps1
    ├── README_Convert_CqmImage_de.md
    ├── README_Convert_CqmImage_en.md
    ├── Extract-UDOS.ps1
    ├── Sektor-Explorer.ps1
    ├── Sektor-Explorer_Simple.ps1
    ├── README_UDOS_Extract_de.md
    ├── README_UDOS_Extract_en.md
    ├── Extract-MczImage.ps1
    ├── MCZ-SectorExplorer.ps1
    ├── Update-MczCrc.ps1
    ├── README_MCZ_Extract_de.md
    ├── README_MCZ_Extract_en.md
    ├── Extract-Mcz2Image.ps1
    ├── MCZ2-SectorExplorer.ps1
    ├── Mcz2Common.ps1
    ├── README_MCZ2_Extract_de.md
    └── README_MCZ2_Extract_en.md
```
