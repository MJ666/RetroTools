# Convert-WordStarToRtf.ps1 — Documentation

Converts WordStar 3.x documents (`.WS`) to RTF files that open in Word or
LibreOffice. The script reads the raw bytes of the original file,
interprets WordStar-specific formatting codes, and produces an RTF file
that is as faithful to the original as possible — including umlauts,
bold/underline formatting, headers/footers, page margins, and page breaks.

## Quick start

```powershell
# Single file
.\Convert-WordStarToRtf.ps1 -Path "C:\Old Documents\LETTER.WS"

# Whole folder, including subfolders, custom output directory
.\Convert-WordStarToRtf.ps1 -Path "C:\Old Documents" -OutputPath "C:\RTF" -Recurse
```

## Parameters

| Parameter | Description |
|---|---|
| `-Path` | Path to a `.ws` file or a folder (required) |
| `-OutputPath` | Destination folder for the `.rtf` files. Default: same folder as the source |
| `-Filter` | File pattern when given a folder. Default: `*.ws;*.wsd` |
| `-Recurse` | Include subfolders |
| `-KeepDotCommands` | Keep WordStar dot commands (`.pl`, `.mt`, etc.) as visible text instead of stripping them |
| `-DiagnoseEncoding` | Instead of converting: print every unusual byte found in the file, with context (see below) |
| `-PaperSize` | `A4` (default) or `Letter` |
| `-LinesPerPage` | Lines of body text per page for automatic page breaks. `0` (default) = compute automatically from the file's page settings |

## What the script detects and handles automatically

- **Umlauts** (ä, ö, ü, ß, Ä, Ö, Ü): the tested source files use the old
  German 7-bit ASCII variant (DIN 66003), where the characters
  `[ \ ] { | } ~` are repurposed as umlauts. The script recognizes this
  automatically, including when an umlaut byte additionally carries
  WordStar's word-wrap marker (high bit set).
- **Bold/underline** (Ctrl-B / Ctrl-S), including word-wrap-marked variants
  of the toggle codes.
- **Hyphenation**: WordStar's hyphenation marker is rendered as a visible
  hyphen.
- **Page layout commands**: `.pl` (page length), `.mt`/`.mb` (top/bottom
  margin), `.po` (left margin), `.hm`/`.fm` (header/footer distance),
  `.he`/`.fo` (header/footer text, including `#` as a page-number
  placeholder mapped to an RTF page-number field), `.pa` (explicit page
  break), `.cp` (conditional page break: "if fewer than N lines remain").
- **Automatic page breaks**: lines-per-page is computed from each file's own
  page settings (see formula below) rather than a fixed constant, since
  different documents can use different margins.
- **Line-wrap fidelity**: the right margin is computed dynamically so the
  longest line present in the original is guaranteed to fit within the
  page width — otherwise Word would wrap lines a second time that WordStar
  had already wrapped.

## Calibrated formulas

These values were determined empirically against several test documents (by
matching computed chapter page numbers against the actual page numbers in
each original document's table of contents):

- **Character width:** 12 characters/inch (elite pitch)
- **Line height:** page height ÷ `.pl` value (this automatically yields the
  correct line height for the test documents, without having to guess how
  many lines per inch the original printer used)
- **Lines per page:** `.pl − .mt − .mb + 1 − (1 if header) − (1 if footer)`

## Diagnostic mode

If the umlaut/character table doesn't match a new file (e.g. because it
uses a different code page or umlaut scheme), this helps:

```powershell
.\Convert-WordStarToRtf.ps1 -Path "FILE.WS" -DiagnoseEncoding
```

This lists every unusual byte together with where it occurs in the text, so
the correct mapping (e.g. "0x84 should be ö") can be determined from the
actual file instead of guessing.

## Known limitations

- **Page-break accuracy:** the automatic page counting is an approximation
  of WordStar's internal pagination algorithm. For the test documents this
  reproduced all, or nearly all, chapter page numbers exactly — but
  diagram-heavy or unusually formatted sections can still shift by one
  page.
- **Hand-drawn diagrams:** WordStar could not do graphics. Flowcharts and
  similar diagrams in the source text often consist only of labels with no
  lines/boxes — these were likely added by hand on the original printout
  and cannot be reconstructed from the text file.
- **Special characters beyond standard German umlauts:** only ä, ö, ü, ß,
  Ä, Ö, Ü are mapped. Other accented characters (é, ñ, …) are not
  recognized and would need to be added if required.
- **No live PowerShell test run by the script's author:** all fixes were
  verified by simulating the script's logic byte-for-byte against the test
  documents (not with actual PowerShell/Word). A test run with real Word
  rendering is recommended.

## Companion file

`README.de.md` — the same documentation in German.
