# Convert-WordStarToRtf.ps1 — Dokumentation

Konvertiert WordStar-3.x-Dokumente (`.WS`) in RTF-Dateien, die sich mit Word
oder LibreOffice öffnen lassen. Das Skript liest die Rohbytes der
Original-Datei, interpretiert die WordStar-spezifischen Formatierungscodes
und erzeugt daraus eine möglichst originalgetreue RTF-Datei — inklusive
Umlauten, Fett-/Unterstrichen-Formatierung, Kopf-/Fußzeilen, Seitenrändern
und Seitenumbrüchen.

## Schnellstart

```powershell
# Einzelne Datei
.\Convert-WordStarToRtf.ps1 -Path "C:\Alte Dokumente\BRIEF.WS"

# Ganzer Ordner, inklusive Unterordner, eigenes Zielverzeichnis
.\Convert-WordStarToRtf.ps1 -Path "C:\Alte Dokumente" -OutputPath "C:\RTF" -Recurse
```

## Parameter

| Parameter | Beschreibung |
|---|---|
| `-Path` | Pfad zu einer `.ws`-Datei oder einem Ordner (Pflichtparameter) |
| `-OutputPath` | Zielordner für die `.rtf`-Dateien. Standard: gleicher Ordner wie die Quelle |
| `-Filter` | Dateimuster bei Ordner-Eingabe. Standard: `*.ws;*.wsd` |
| `-Recurse` | Unterordner mit einbeziehen |
| `-KeepDotCommands` | WordStar-Punktbefehle (`.pl`, `.mt` usw.) als sichtbaren Text belassen statt sie zu entfernen |
| `-DiagnoseEncoding` | Statt zu konvertieren: zeigt alle ungewöhnlichen Bytes in der Datei mit Kontext an (siehe unten) |
| `-PaperSize` | `A4` (Standard) oder `Letter` |
| `-LinesPerPage` | Zeilen Fließtext pro Seite für automatische Seitenumbrüche. `0` (Standard) = automatisch aus den Seiteneinstellungen der Datei berechnen |

## Was das Skript automatisch erkennt und umsetzt

- **Umlaute** (ä, ö, ü, ß, Ä, Ö, Ü): Die getesteten Dateien nutzen die alte
  deutsche 7-Bit-ASCII-Variante (DIN 66003) — dabei sind die Zeichen
  `[ \ ] { | } ~` auf Umlaute umgewidmet. Das Skript erkennt das automatisch,
  auch wenn ein Umlaut zusätzlich mit WordStars Wortumbruch-Markierung
  (High-Bit) versehen ist.
- **Fett/Unterstrichen** (Ctrl-B / Ctrl-S), inklusive wortumbruch-markierter
  Varianten der Umschalt-Codes.
- **Silbentrennung**: WordStars Trennungsmarker wird als sichtbarer
  Bindestrich ausgegeben.
- **Seitenformat-Befehle**: `.pl` (Seitenlänge), `.mt`/`.mb` (Ränder oben/
  unten), `.po` (linker Rand), `.hm`/`.fm` (Kopf-/Fußzeilenabstand), `.he`/
  `.fo` (Kopf-/Fußzeilentext inkl. `#` als Seitenzahl-Platzhalter → RTF-
  Seitenzahlenfeld), `.pa` (expliziter Seitenumbruch), `.cp` (bedingter
  Seitenumbruch, "wenn weniger als N Zeilen übrig sind").
- **Automatische Seitenumbrüche**: Die Zeilen pro Seite werden aus den
  Seiteneinstellungen der jeweiligen Datei berechnet (siehe Formel unten) —
  nicht aus einem festen Wert, da unterschiedliche Dokumente unterschiedliche
  Randeinstellungen haben können.
- **Zeilenumbruch-Fidelity**: Der rechte Seitenrand wird dynamisch so
  berechnet, dass die längste im Original vorkommende Zeile garantiert in
  die Seitenbreite passt — sonst würde Word bereits von WordStar umgebrochene
  Zeilen ein zweites Mal umbrechen.

## Kalibrierte Formeln

Diese Werte wurden empirisch anhand mehrerer Testdokumente ermittelt (durch
Abgleich der berechneten Kapitel-Seitenzahlen mit den tatsächlichen
Seitenzahlen im Inhaltsverzeichnis der Originaldokumente):

- **Zeichenbreite:** 12 Zeichen/Zoll (Elite-Pitch)
- **Zeilenhöhe:** Seitenhöhe ÷ `.pl`-Wert (ergibt bei den Testdokumenten
  automatisch die richtige Zeilenhöhe, ohne dass angenommen werden muss, wie
  viele Zeilen pro Zoll der Original-Drucker nutzte)
- **Zeilen pro Seite:** `.pl − .mt − .mb + 1 − (1 falls Kopfzeile) − (1 falls
  Fußzeile)`

## Diagnose-Modus

Wenn die Umlaut- oder Zeichentabelle bei einer neuen Datei nicht passt (z. B.
weil eine andere Codepage oder ein anderes Umlaut-Schema verwendet wurde),
hilft:

```powershell
.\Convert-WordStarToRtf.ps1 -Path "DATEI.WS" -DiagnoseEncoding
```

Das listet jedes ungewöhnliche Byte mit Fundstellen im Text auf, sodass sich
die Zuordnung (z. B. "0x84 sollte ö sein") anhand der eigenen Datei
bestimmen lässt, statt zu raten.

## Bekannte Grenzen

- **Seitenumbruch-Genauigkeit:** Die automatische Seitenzählung ist eine
  Annäherung an WordStars internen Paginierungs-Algorithmus. Bei den
  Testdokumenten stimmten damit alle bzw. fast alle Kapitel-Seitenzahlen
  exakt mit dem Original überein — bei sehr diagrammlastigen oder
  ungewöhnlich formatierten Abschnitten kann es trotzdem zu einer
  Verschiebung um eine Seite kommen.
- **Handgezeichnete Diagramme:** WordStar konnte keine Grafiken. Flussdiagramme
  o. Ä. bestehen im Originaltext oft nur aus Beschriftungen ohne Linien/
  Kästen — diese wurden auf dem Original-Ausdruck vermutlich von Hand
  ergänzt und lassen sich aus der Textdatei nicht rekonstruieren.
- **Sonderzeichen außerhalb der deutschen Standard-Umlaute:** Nur ä, ö, ü,
  ß, Ä, Ö, Ü sind hinterlegt. Andere Akzentzeichen (é, ñ, …) werden nicht
  erkannt und müssten bei Bedarf ergänzt werden.
- **Kein PowerShell-Testlauf durch den Entwickler dieses Skripts möglich:**
  Alle Fixes wurden anhand von Byte-für-Byte-Simulation der Skriptlogik
  (nicht mit echtem PowerShell/Word) gegen die Testdokumente verifiziert.
  Ein Testlauf mit echtem Word-Rendering wird empfohlen.

## Mitgeltende Datei

`README.en.md` — dieselbe Dokumentation auf Englisch.
