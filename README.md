# PowerShell-Skripte — Übersicht / Overview

Dieses Verzeichnis enthält PowerShell-Skripte zur Konvertierung und Extraktion
alter Diskettenformate und Dokumentformate (WordStar, CopyQM, UDOS/NDOS)
Jedes Skript ist in einer eigenen README-Datei auf Deutsch
und Englisch dokumentiert.

*This directory contains PowerShell scripts for converting and extracting
legacy disk and document formats (WordStar, CopyQM, UDOS/NDOS)
Each script is documented in its own README file, in
German and English.*

---

## Skripte / Scripts

| Skript / Script | Beschreibung (DE) | Description (EN) | README (DE) | README (EN) |
|---|---|---|---|---|
| `Convert-WordStarToRtf.ps1` | Konvertiert WordStar-3.x-Dokumente (`.WS`) in RTF-Dateien, inkl. Umlauten, Fett/Unterstrichen, Kopf-/Fußzeilen und Seitenumbrüchen. | Converts WordStar 3.x documents (`.WS`) to RTF, including umlauts, bold/underline, headers/footers, and page breaks. | [README_WStoRTF_de.md](./PowerShell/README_WStoRTF_de.md) | [README_WStoRTF_en.md](./PowerShell/README_WStoRTF_en.md) |
| `Convert-CqmImage.ps1` | Konvertiert Diskettenabbilder zwischen dem CopyQM-Format (`.cqm`) und unkomprimierten RAW-Sektorabbildern (`.img`/`.dsk`), in beide Richtungen. | Converts floppy disk images between CopyQM format (`.cqm`) and uncompressed RAW sector images (`.img`/`.dsk`), in both directions. | [README_Convert_CqmImage_de.md](./PowerShell/README_Convert_CqmImage_de.md) | [README_Convert_CqmImage_en.md](./PowerShell/README_Convert_CqmImage_en.md) |
| `Extract-UDOS.ps1` + `Sektor-Explorer.ps1` | Extrahiert Dateien aus UDOS/NDOS-Diskettenabbildern (Robotron P8000) und bietet ein Werkzeug zur manuellen Sektor-Inspektion. | Extracts files from UDOS/NDOS disk images (Robotron P8000) and provides a tool for manual sector inspection. | [README_UDOS_Extract_de.md](./PowerShell/README_UDOS_Extract_de.md) | [README_UDOS_Extract_en.md](./PowerShell/README_UDOS_Extract_en.md) |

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
    └── README_UDOS_Extract_en.md
```
