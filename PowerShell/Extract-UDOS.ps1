<#
.SYNOPSIS
    Extrahiert Dateien aus einem Robotron UDOS/NDOS Diskettenimage (P8000), prueft den
    Diskettenbelegungsplan und exportiert alle Metadaten als JSON (optional zusaetzlich
    eine .fileinfo-Datei je extrahierter Datei).

.BESCHREIBUNG
    Grundlage: UDOS-Systemhandbuch (EAW, 12/86, Abschn. 5 - 5.2.4) und UDOS.TEXT
    (Abschn. Diskettenaufbau, Diskettenbelegungsplan, Directory, Deskriptor,
    Zeigersektoren).

    DISKETTENGEOMETRIE (80 Spuren x 32 Sektoren x 256 Byte = 655.360 Byte):
        Offset(Record, Spur) = Spur * 8192 + Record * 256      (Record 0-31, Spur 0-79)
        Eine Diskettenadresse sind immer zwei Byte: (Record/Sektor, Spur).

    FESTE LAGE (laut UDOS.TEXT, bei jeder formatierten Diskette):
        Spur 22 (16H), Sektor 0   Deskriptor des DIRECTORY
        Spur 23 (17H), Sektor 0-1 Diskettenbelegungsplan (180H Byte)

    ABLAUF:
      1. Directory: Deskriptor bei (0,22) -> Zeigersektor-Kette -> Directory-Records.
         Jeder Record enthaelt Eintraege [Laengenbyte (Bit0-6 Namenslaenge, Bit7 = secret)]
         [Name][2 Byte Adresse des Datei-Deskriptors], beendet durch 0xFF. Es werden nur
         Records gelesen, die wirklich zur Directory-Datei gehoeren (keine Heuristik mehr).
      2. Je Datei: Deskriptor -> Zeigersektor-Kette -> Datenrekords (auch fragmentiert).
         Zeigersektor: 125 Adress-Slots (00H-F9H); im ersten Block belegt Slot 0 die
         Deskriptor-Adresse (124 Datenadressen), in Folgebloecken sind es 125.
      3. Belegungsplan pruefen (siehe unten).
      4. Metadaten als JSON, Dateien extrahieren, optional je Datei eine .fileinfo.

    BELEGUNGSPLAN (Spur 23, Sektor 0-1):
        000-017  Diskettenname (24 Byte, mit 0Dh aufgefuellt)
        018-157  je Spur 4 Byte, 1 Bit je Sektor (1 = belegt). Bit 7 des ersten Bytes ist
                 Sektor 0, Bit 0 des vierten Bytes ist Sektor 31.
        177/178  Anzahl belegter Sektoren (16 Bit, little endian)
        17C/17D  Anzahl freier Sektoren
    Geprueft werden (wie das UDOS-Kommando STATUS, plus Abgleich mit den Dateien):
        - Summe belegt + frei ist ein Vielfaches von 32 und hoechstens 2560
          ("DISK STATISTICS ARE INCONSISTENT")
        - gespeicherte Zaehler = gezaehlte Bits im Plan ueber die erfassten Spuren
          ("ALLOCATION IS INCONSISTENT")
        - jeder von Deskriptor/Zeigersektor/Datenrekord/Directory referenzierte Sektor ist
          im Plan als belegt markiert
        - kein Sektor gehoert zwei verschiedenen Dateien (Cross-Link)
        - belegte Sektoren ohne Besitzer (Systembereich/defekte/verlorene Sektoren)
    P8000-Disketten: Die Zaehler erfassen 77 Spuren (2464 Sektoren); die Spuren 77-79
    gehoeren nicht zur Statistik. Die Felder 17A/17B enthalten dort keine Geometrie
    (UDOS.TEXT: 20H/50H) und werden nur als Rohwert ausgegeben.

    DATEIGROESSE = (Rekordanzahl - 1) * Rekordlaenge + Byteanzahl im letzten Rekord.
    Ist die Byteanzahl 0 (oder groesser als die Rekordlaenge), gilt der letzte Rekord als
    voll.

.NOTES
    Version 2.0

.PARAMETER Path
    Pfad zur .img-Datei.

.PARAMETER OutputDir
    Zielordner fuer extrahierte Dateien (Default .\extrahiert).

.PARAMETER JsonPath
    Pfad der Metadaten-JSON (Default <OutputDir>\metadata.json).

.PARAMETER DryRun
    Nur analysieren und JSON schreiben, keine Dateien extrahieren.

.PARAMETER FileInfo
    Schreibt zu jeder extrahierten Datei eine Textdatei "<Dateiname>.fileinfo" im Format des
    k1520DiskTool (Kopfkommentar plus Zeilen "schluessel=wert": fs, name, typ, eig, start, satz,
    block, rest, segment, mem, zusatz, erst, geaend). Das DiskTool liest sie beim Einfuegen
    (put) wieder ein; ohne sie wuerde aus einem Programm eine nicht lauffaehige Binaerdatei.

.PARAMETER UnderscoreDots
    Ersetzt Punkte im Namen der extrahierten Datei durch Unterstriche (PROG.OBJ wird zu
    PROG_OBJ, die Angaben stehen dann in PROG_OBJ.fileinfo). Der echte UDOS-Name bleibt in
    der .fileinfo (name=) erhalten.

.PARAMETER TrimAtEof
    Schneidet ASCII-Dateien (Typ A) beim ersten Byte FFH (END OF FILE laut Handbuch) ab.
    Ohne diesen Schalter wird der gesamte belegte Bereich extrahiert; dahinter koennen
    Reste frueherer Dateiinhalte stehen (z.B. bei Satzlaenge 4096 durch den Editor).
    Die .fileinfo-Angaben bleiben unveraendert (Originalwerte des Deskriptors).

.PARAMETER ExtractSystem
    Schreibt zusaetzlich die Systembereiche einer Systemdiskette als Rohdaten (ganze Sektoren):
      UDOS_BOOTLOADER.bin  4 Sektoren: Spur 0 Sektor 0 (Urlader, 80H Byte) und
                           Spur 16H (22) Sektoren 7, 8, 9 (zweiter Lader, 300H Byte)
      UDOS_GETSAVE.bin     34 Sektoren GET/SAVE-Programmpaket: Spur 21 Sektoren 0-15,
                           Spur 22 Sektoren 12-15, Spur 23 Sektoren 2-15 (aufsteigend)
    Ein Bereich gilt als vorhanden, wenn alle seine Sektoren im Belegungsplan belegt und keiner
    Datei zugeordnet sind. Die Erkennung steht auch ohne diesen Schalter in der Konsole und in
    der JSON-Datei (system_area).

.PARAMETER LegacyDirectoryScan
    Directory nicht ueber die Zeigerkette lesen, sondern per Heuristik das ganze Image
    nach Directory-artigen Sektoren absuchen (nur fuer Images mit defektem Directory;
    kann veraltete Geister-Eintraege liefern).

.PARAMETER NoAllocationCheck
    Belegungsplan nicht lesen/pruefen.

.BEISPIELE
    .\Extract-UDOS.ps1 -Path .\Image.img -DryRun
    .\Extract-UDOS.ps1 -Path .\Image.img -OutputDir .\extrahiert -FileInfo
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [string]$OutputDir = ".\extrahiert",

    [string]$JsonPath,

    [switch]$DryRun,

    [switch]$FileInfo,

    [switch]$UnderscoreDots,

    [switch]$TrimAtEof,

    [switch]$ExtractSystem,

    [switch]$LegacyDirectoryScan,

    [switch]$NoAllocationCheck
)

$ScriptVersion = '2.0'

# ---- Diskettengeometrie und feste Adressen (UDOS-Systemhandbuch / UDOS.TEXT) ----
$SectorSize        = 256
$SectorsPerTrack   = 32
$Tracks            = 80
$TrackBytes        = $SectorsPerTrack * $SectorSize   # 8192
$TotalSectors      = $SectorsPerTrack * $Tracks       # 2560
$MaxTrack          = $Tracks - 1                      # 79
$MaxRecord         = $SectorsPerTrack                 # Record 0-31
$DirDescRecord     = 0
$DirDescTrack      = 22                               # 16H
$MapRecord         = 0
$MapTrack          = 23                               # 17H
$MapLength         = 0x180
$BitMasks          = @(0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01)
# -----------------------------------------------------------------------------

if (-not (Test-Path -LiteralPath $Path)) {
    Write-Error "Datei nicht gefunden: $Path"
    return
}

# .NET-Methoden verwenden Environment.CurrentDirectory, das vom PowerShell-Arbeits-
# verzeichnis abweichen kann (relative Pfade landen sonst z.B. in C:\WINDOWS\system32).
[System.IO.Directory]::SetCurrentDirectory($PWD.ProviderPath)

$ResolvedPath = (Resolve-Path -LiteralPath $Path).ProviderPath
$bytes = [System.IO.File]::ReadAllBytes($ResolvedPath)
Write-Host "Image: $ResolvedPath ($($bytes.Length) Byte)" -ForegroundColor Cyan
if ($bytes.Length -ne ($TotalSectors * $SectorSize)) {
    Write-Warning ("Unerwartete Image-Groesse: erwartet {0} Byte (80 Spuren x 32 Sektoren x 256 Byte)." -f ($TotalSectors * $SectorSize))
}

function Get-Offset {
    param([int]$Record, [int]$Track)
    return ($Track * $TrackBytes) + ($Record * $SectorSize)
}

# 6 Ziffern JJMMTT -> ISO-Datum (Jahr >= 70 = 19xx, sonst 20xx); $null wenn ungueltig
function ConvertTo-IsoDate {
    param([string]$Yymmdd)
    if ($Yymmdd -notmatch '^[0-9]{6}$') { return $null }
    $yy = [int]$Yymmdd.Substring(0, 2)
    $mm = [int]$Yymmdd.Substring(2, 2)
    $dd = [int]$Yymmdd.Substring(4, 2)
    if ($mm -lt 1 -or $mm -gt 12 -or $dd -lt 1 -or $dd -gt 31) { return $null }
    $year = 2000 + $yy
    if ($yy -ge 70) { $year = 1900 + $yy }
    return ('{0:d4}-{1:d2}-{2:d2}' -f $year, $mm, $dd)
}

# ---- Deskriptor lesen (Abschn. 5.2.3) ----
function Read-Descriptor {
    param([byte[]]$Bytes, [int]$Record, [int]$Track)

    $o = Get-Offset -Record $Record -Track $Track
    if ($o + 256 -gt $Bytes.Length) { return $null }

    $d = New-Object byte[] 256
    [Array]::Copy($Bytes, $o, $d, 0, 256)

    $typeSub = [int]$d[0x0C]
    $type = '?'
    if     ($typeSub -band 0x80) { $type = 'P' }
    elseif ($typeSub -band 0x40) { $type = 'D' }
    elseif ($typeSub -band 0x20) { $type = 'A' }
    elseif ($typeSub -band 0x10) { $type = 'B' }

    $props = [int]$d[0x13]
    $propList = @()
    if ($props -band 0x80) { $propList += 'W' }
    if ($props -band 0x40) { $propList += 'E' }
    if ($props -band 0x20) { $propList += 'L' }
    if ($props -band 0x10) { $propList += 'S' }
    if ($props -band 0x08) { $propList += 'R' }
    if ($props -band 0x04) { $propList += 'F' }

    $creationDate = -join ($d[0x18..0x1D] | ForEach-Object { [char][int]$_ })
    $modDate      = -join ($d[0x20..0x25] | ForEach-Object { [char][int]$_ })

    # Segmente (nur Typ P): 4 Byte je Segment (Start, Laenge) ab 28H, die Liste endet mit
    # 00 00 00 00 (UDOS.TEXT) und darf hoechstens bis vor 7AH (Low Address) reichen.
    # Zusaetzlich wird 0xFFFF/0xFFFF als Fuellmuster erkannt.
    $segments = New-Object System.Collections.Generic.List[object]
    for ($si = 0; $si -lt 20; $si++) {
        $segOff = 0x28 + ($si * 4)
        $segStart = [int]$d[$segOff]   + ([int]$d[$segOff + 1] * 256)
        $segLen   = [int]$d[$segOff + 2] + ([int]$d[$segOff + 3] * 256)
        if (($segStart -eq 0 -and $segLen -eq 0) -or ($segStart -eq 0xFFFF -and $segLen -eq 0xFFFF)) { break }
        $segments.Add([PSCustomObject]@{ Index = $si; Start = $segStart; Length = $segLen })
    }
    $lowAddress  = [int]$d[0x7A] + ([int]$d[0x7B] * 256)
    $highAddress = [int]$d[0x7C] + ([int]$d[0x7D] * 256)
    $stackSize   = [int]$d[0x7E] + ([int]$d[0x7F] * 256)

    # Plausibilitaetspruefung: RecordCount groesser als die Diskette fassen kann oder
    # unplausible Rekordlaenge -> Deskriptor beschaedigt / kein Deskriptor.
    $recCountRaw = [int]$d[0x0D] + ([int]$d[0x0E] * 256)
    $recLenRaw   = [int]$d[0x0F] + ([int]$d[0x10] * 256)
    $isCorrupt = $false
    if ($recCountRaw -gt $TotalSectors) { $isCorrupt = $true }
    if ($recLenRaw -eq 0 -or $recLenRaw -gt 4096) { $isCorrupt = $true }

    $byteCountRaw = [int]$d[0x16] + ([int]$d[0x17] * 256)
    # 0 (oder > Rekordlaenge) wird als "letzter Rekord voll" gewertet.
    $byteCountEff = $byteCountRaw
    if ($byteCountRaw -eq 0 -or $byteCountRaw -gt $recLenRaw) { $byteCountEff = $recLenRaw }

    [PSCustomObject]@{
        Offset              = $o
        BackwardDir         = @($d[0x06], $d[0x07])
        FirstRecord         = @($d[0x08], $d[0x09])
        LastRecord          = @($d[0x0A], $d[0x0B])
        Type                = $type
        Subtype             = ($typeSub -band 0x0F)
        RecordCount         = $recCountRaw
        RecordLength        = $recLenRaw
        BlockLength         = [int]$d[0x11] + ([int]$d[0x12] * 256)
        Properties          = $propList -join ''
        EntryPoint          = [int]$d[0x14] + ([int]$d[0x15] * 256)
        ByteCountLast       = $byteCountRaw
        EffectiveByteCountLast = $byteCountEff
        CreationDate        = $creationDate
        ModDate             = $modDate
        CreationDateIso     = (ConvertTo-IsoDate -Yymmdd $creationDate)
        ModDateIso          = (ConvertTo-IsoDate -Yymmdd $modDate)
        FirstPointerSec     = @($d[0x80], $d[0x81])
        Segments            = $segments
        Seg0Start           = [int]$d[0x28] + ([int]$d[0x29] * 256)
        Seg0Length          = [int]$d[0x2A] + ([int]$d[0x2B] * 256)
        Seg1Start           = [int]$d[0x2C] + ([int]$d[0x2D] * 256)
        Seg1Length          = [int]$d[0x2E] + ([int]$d[0x2F] * 256)
        LowAddress          = $lowAddress
        HighAddress         = $highAddress
        StackSize           = $stackSize
        Corrupt             = $isCorrupt
    }
}

# ---- Zeigersektor-Kette lesen (Abschn. 5.2.4) ----
# Liefert JEDEN Zeigersektor-Block der Kette mit allen dokumentierten Feldern.
# Aufbau laut UDOS.TEXT (3.2.3): 00H-F9H sind 125 Adress-Slots (je 2 Byte). Im ERSTEN
# Zeigersektor einer Datei steht in Slot 0 (Byte 00/01) die Adresse des Deskriptors, die
# Datenadressen beginnen dort bei 02H (max. 124). In allen FOLGEBLOECKEN beginnen die
# Datenadressen bereits bei 00H (max. 125) - Byte 00/01 ist dort KEIN Rueckwaertszeiger.
#   FA/FB ADRCTR (Byte-Offset der letzten Eintragung), FC/FD BCKZGR (vorheriger Block),
#   FE/FF FORZGR (naechster Block, 0xFFFF = Ende der Kette)
function Read-PointerChain {
    param([byte[]]$Bytes, [int]$Record, [int]$Track, [int]$MaxRecords)

    $blocks = New-Object System.Collections.Generic.List[object]
    $curRecord = $Record
    $curTrack = $Track
    $visited = New-Object System.Collections.Generic.HashSet[string]
    $totalAddrCount = 0
    $isFirstBlock = $true

    while ($true) {
        $key = "$curRecord,$curTrack"
        if ($visited.Contains($key)) { break }
        [void]$visited.Add($key)

        $o = Get-Offset -Record $curRecord -Track $curTrack
        if ($o + 256 -gt $Bytes.Length) { break }

        $adrctr      = [int]$Bytes[$o + 0xFA] + ([int]$Bytes[$o + 0xFB] * 256)
        $bckzgr      = @([int]$Bytes[$o + 0xFC], [int]$Bytes[$o + 0xFD])
        $forzgr      = @([int]$Bytes[$o + 0xFE], [int]$Bytes[$o + 0xFF])

        # Slot 0 = Deskriptor-Adresse nur im ersten Block; sonst beginnen die Daten bei 00H.
        $descPointer = $null
        $entriesStart = 0x00
        if ($isFirstBlock) {
            $descPointer = @([int]$Bytes[$o + 0x00], [int]$Bytes[$o + 0x01])
            $entriesStart = 0x02
        }

        $blockAddrs = New-Object System.Collections.Generic.List[object]
        $i = $entriesStart
        while ($i -le $adrctr -and $i -lt 0xFA) {
            $r = [int]$Bytes[$o + $i]
            $t = [int]$Bytes[$o + $i + 1]
            # Nur gueltige Adressen (Record 0-31, Spur 0-79) uebernehmen.
            if ($r -lt $MaxRecord -and $t -le $MaxTrack) {
                $blockAddrs.Add(@($r, $t))
            }
            $i += 2
        }

        $blocks.Add([PSCustomObject]@{
            Record          = $curRecord
            Track           = $curTrack
            Offset          = $o
            IsFirst         = $isFirstBlock
            EntriesStart    = $entriesStart
            DescriptorPointer = $descPointer
            Addresses       = $blockAddrs
            Adrctr          = $adrctr
            Bckzgr          = $bckzgr
            Forzgr          = $forzgr
        })

        $totalAddrCount += $blockAddrs.Count
        $isLast = ($forzgr[0] -eq 0xFF -and $forzgr[1] -eq 0xFF)
        $forzgrValid = ($forzgr[0] -lt $MaxRecord -and $forzgr[1] -le $MaxTrack)
        if ($isLast -or (-not $forzgrValid) -or $totalAddrCount -ge $MaxRecords) { break }
        $curRecord = $forzgr[0]
        $curTrack = $forzgr[1]
        $isFirstBlock = $false
    }
    # Komma-Operator ist zwingend: sonst entrollt PowerShell eine Liste mit genau einem
    # Element beim Return zu diesem einen Element.
    return ,$blocks
}

# ---- Directory ueber Deskriptor und Zeigerkette lesen (Abschn. 5.2.2) ----
function Read-Directory {
    param([byte[]]$Bytes)

    $entries      = New-Object System.Collections.Generic.List[object]
    $names        = New-Object System.Collections.Generic.HashSet[string]
    $dupes        = New-Object System.Collections.Generic.List[string]
    $recAddrs     = New-Object System.Collections.Generic.List[object]
    $formatErrors = 0

    $info = [PSCustomObject]@{
        Ok                    = $false
        Source                = 'pointer-chain'
        Message               = ''
        Entries               = $entries
        Duplicates            = $dupes
        RecordAddresses       = $recAddrs
        Blocks                = $null
        Descriptor            = $null
        DescriptorRecordCount = 0
        ChainRecordCount      = 0
        FormatErrors          = 0
    }

    $desc = Read-Descriptor -Bytes $Bytes -Record $DirDescRecord -Track $DirDescTrack
    if ($null -eq $desc) {
        $info.Message = 'Directory-Deskriptor liegt ausserhalb des Images.'
        return $info
    }
    $info.Descriptor = $desc
    $info.DescriptorRecordCount = $desc.RecordCount
    if ($desc.Corrupt -or $desc.Type -ne 'D') {
        $info.Message = 'Deskriptor bei Record 0, Spur 22 ist kein plausibler Directory-Deskriptor.'
        return $info
    }

    $blocks = Read-PointerChain -Bytes $Bytes -Record $desc.FirstPointerSec[0] -Track $desc.FirstPointerSec[1] -MaxRecords $TotalSectors
    $info.Blocks = $blocks
    foreach ($blk in $blocks) {
        foreach ($a in $blk.Addresses) { $recAddrs.Add($a) }
    }
    $info.ChainRecordCount = $recAddrs.Count

    foreach ($a in $recAddrs) {
        $ro = Get-Offset -Record $a[0] -Track $a[1]
        if ($ro + $SectorSize -gt $Bytes.Length) { continue }
        $i = 0
        while ($i -lt $SectorSize) {
            $lb = [int]$Bytes[$ro + $i]
            if ($lb -eq 0xFF -or $lb -eq 0x00) { break }
            $nameLen = $lb -band 0x7F
            $secret  = (($lb -band 0x80) -ne 0)
            if ($nameLen -eq 0 -or ($i + 1 + $nameLen + 2) -gt $SectorSize) { $formatErrors++; break }

            $sb = New-Object System.Text.StringBuilder
            $printable = $true
            for ($k = 0; $k -lt $nameLen; $k++) {
                $c = [int]$Bytes[$ro + $i + 1 + $k]
                if ($c -lt 32 -or $c -gt 126) { $printable = $false; break }
                [void]$sb.Append([char]$c)
            }
            if (-not $printable) { $formatErrors++; break }

            $rec = [int]$Bytes[$ro + $i + 1 + $nameLen]
            $trk = [int]$Bytes[$ro + $i + 2 + $nameLen]
            if ($rec -ge $MaxRecord -or $trk -gt $MaxTrack) { $formatErrors++; break }

            $name = $sb.ToString()
            if ($names.Add($name)) {
                $entries.Add([PSCustomObject]@{ Name = $name; Secret = $secret; Record = $rec; Track = $trk })
            } else {
                $dupes.Add($name)
            }
            $i += 1 + $nameLen + 2
        }
    }
    $info.FormatErrors = $formatErrors
    if ($entries.Count -gt 0) { $info.Ok = $true } else { $info.Message = 'Directory enthaelt keine Eintraege.' }
    return $info
}

# ---- Heuristischer Scan (nur mit -LegacyDirectoryScan): komplett parsebare Sektoren ----
function Read-DirectoryLegacy {
    param([byte[]]$Bytes)

    $entries = New-Object System.Collections.Generic.List[object]
    $names   = New-Object System.Collections.Generic.HashSet[string]
    $sectorCount = 0
    $totalSec = [int][math]::Floor($Bytes.Length / $SectorSize)

    for ($s = 0; $s -lt $totalSec; $s++) {
        $st = $s * $SectorSize
        $list = New-Object System.Collections.Generic.List[object]
        $ok = $false
        $i = 0
        while ($i -lt $SectorSize) {
            $lb = [int]$Bytes[$st + $i]
            if ($lb -eq 0xFF) {
                $ok = $true
                for ($k = $i + 1; $k -lt $SectorSize; $k++) {
                    if ($Bytes[$st + $k] -ne 0x00) { $ok = $false; break }
                }
                break
            }
            if ($lb -eq 0x00) { break }
            $nameLen = $lb -band 0x7F
            if ($nameLen -eq 0 -or ($i + 1 + $nameLen + 2) -gt $SectorSize) { break }
            $sb = New-Object System.Text.StringBuilder
            $printable = $true
            for ($k = 0; $k -lt $nameLen; $k++) {
                $c = [int]$Bytes[$st + $i + 1 + $k]
                if ($c -lt 32 -or $c -gt 126) { $printable = $false; break }
                [void]$sb.Append([char]$c)
            }
            if (-not $printable) { break }
            $rec = [int]$Bytes[$st + $i + 1 + $nameLen]
            $trk = [int]$Bytes[$st + $i + 2 + $nameLen]
            if ($rec -ge $MaxRecord -or $trk -gt $MaxTrack) { break }
            $list.Add([PSCustomObject]@{ Name = $sb.ToString(); Secret = (($lb -band 0x80) -ne 0); Record = $rec; Track = $trk })
            $i += 1 + $nameLen + 2
        }
        if ($ok -and $list.Count -ge 2) {
            $sectorCount++
            foreach ($e in $list) {
                if ($names.Add($e.Name)) { $entries.Add($e) }
            }
        }
    }

    [PSCustomObject]@{
        Ok                    = ($entries.Count -gt 0)
        Source                = 'legacy-scan'
        Message               = ''
        Entries               = $entries
        Duplicates            = (New-Object System.Collections.Generic.List[string])
        RecordAddresses       = (New-Object System.Collections.Generic.List[object])
        Blocks                = $null
        Descriptor            = $null
        DescriptorRecordCount = 0
        ChainRecordCount      = $sectorCount
        FormatErrors          = 0
    }
}

# ---- Diskettenbelegungsplan lesen (Spur 23, Sektor 0-1, 180H Byte) ----
function Read-AllocationMap {
    param([byte[]]$Bytes)

    $o = Get-Offset -Record $MapRecord -Track $MapTrack
    if ($o + $MapLength -gt $Bytes.Length) { return $null }

    $m = New-Object byte[] $MapLength
    [Array]::Copy($Bytes, $o, $m, 0, $MapLength)

    # Diskettenname: 24 Byte, mit 0Dh aufgefuellt
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt 0x18; $i++) {
        $c = [int]$m[$i]
        if ($c -eq 0x0D -or $c -eq 0x00) { break }
        if ($c -ge 32 -and $c -le 126) { [void]$sb.Append([char]$c) } else { [void]$sb.Append('.') }
    }
    $diskName = $sb.ToString().TrimEnd()

    # Belegungsbits: je Spur 4 Byte, Bit 7 des ersten Bytes = Sektor 0
    $used = New-Object bool[] $TotalSectors
    $trackStrings = New-Object System.Collections.Generic.List[string]
    for ($t = 0; $t -lt $Tracks; $t++) {
        $tsb = New-Object System.Text.StringBuilder
        for ($k = 0; $k -lt 4; $k++) {
            $b = [int]$m[0x18 + ($t * 4) + $k]
            for ($bit = 0; $bit -lt 8; $bit++) {
                $ch = '0'
                if (($b -band $BitMasks[$bit]) -ne 0) {
                    $used[($t * $SectorsPerTrack) + (8 * $k) + $bit] = $true
                    $ch = '1'
                }
                [void]$tsb.Append($ch)
            }
        }
        $trackStrings.Add($tsb.ToString())
    }

    $trailerHex = (($m[0x179..0x17F] | ForEach-Object { '{0:X2}' -f $_ }) -join ' ')

    [PSCustomObject]@{
        Offset       = $o
        DiskName     = $diskName
        Used         = $used
        TrackStrings = $trackStrings
        StoredUsed   = [int]$m[0x177] + ([int]$m[0x178] * 256)
        StoredFree   = [int]$m[0x17C] + ([int]$m[0x17D] * 256)
        TrailerHex   = $trailerHex
        FillByte     = [int]$m[0x16A]
    }
}

# ---- Sektor-Referenzen sammeln (fuer den Abgleich mit dem Belegungsplan) ----
$ownerOf          = New-Object string[] $TotalSectors
$allocUnallocated = New-Object System.Collections.Generic.List[object]
$allocCrossLinks  = New-Object System.Collections.Generic.List[object]
$allocInvalidRefs = New-Object System.Collections.Generic.List[object]
$allocMap         = $null

# Registriert einen von $Owner belegten Sektor; liefert $false, wenn er nicht als belegt
# im Plan markiert ist oder bereits einer anderen Datei gehoert.
function Add-SectorRef {
    param([int]$Record, [int]$Track, [string]$Owner, [string]$Role)

    if ($Record -lt 0 -or $Record -ge $SectorsPerTrack -or $Track -lt 0 -or $Track -gt $MaxTrack) {
        $script:allocInvalidRefs.Add([PSCustomObject]@{ Owner = $Owner; Role = $Role; Record = $Record; Track = $Track })
        return $false
    }
    $idx = ($Track * $SectorsPerTrack) + $Record
    $ok = $true
    if ($null -ne $script:allocMap) {
        if (-not $script:allocMap.Used[$idx]) {
            $script:allocUnallocated.Add([PSCustomObject]@{ Owner = $Owner; Role = $Role; Record = $Record; Track = $Track })
            $ok = $false
        }
    }
    $prev = $script:ownerOf[$idx]
    if ((-not [string]::IsNullOrEmpty($prev)) -and $prev -ne $Owner) {
        $script:allocCrossLinks.Add([PSCustomObject]@{ Record = $Record; Track = $Track; Owner = $Owner; PreviousOwner = $prev; Role = $Role })
        $ok = $false
    } else {
        $script:ownerOf[$idx] = $Owner
    }
    return $ok
}

# =============================================================================
# Hauptablauf
# =============================================================================

# ---- 1. Belegungsplan lesen ----
if (-not $NoAllocationCheck) {
    $allocMap = Read-AllocationMap -Bytes $bytes
    if ($null -eq $allocMap) {
        Write-Warning "Belegungsplan liegt ausserhalb des Images - Pruefung uebersprungen."
    }
}

# Herkunft der Diskette laut k1520DiskTool-Handbuch an der Fuellung hinter dem Belegungsplan
# (Spur 17H, Sektor 0, Bytes 158H-176H): 00 = PC 1715, 77 = P8000, FF = A5120 (UDOS 5.0).
$fsProfile = 'udos'
if ($null -ne $allocMap) {
    if     ($allocMap.FillByte -eq 0x00) { $fsProfile = 'udos1715_ds80_16x256' }
    elseif ($allocMap.FillByte -eq 0x77) { $fsProfile = 'udos_p8000_ds80_16x256' }
    elseif ($allocMap.FillByte -eq 0xFF) { $fsProfile = 'udos50_ds80_16x256' }
}

# ---- 2. Directory lesen ----
$dir = $null
if (-not $LegacyDirectoryScan) {
    $dir = Read-Directory -Bytes $bytes
    if (-not $dir.Ok) {
        Write-Warning ("Directory ueber Zeigerkette nicht lesbar: {0} Fallback auf heuristischen Scan." -f $dir.Message)
        $dir = $null
    }
}
if ($null -eq $dir) {
    $dir = Read-DirectoryLegacy -Bytes $bytes
}
$dirList = $dir.Entries

if ($dir.Source -eq 'pointer-chain') {
    Write-Host ("Directory: {0} Dateien in {1} Directory-Records (Deskriptor nennt {2} Records)" -f $dirList.Count, $dir.ChainRecordCount, $dir.DescriptorRecordCount) -ForegroundColor Cyan
    if ($dir.DescriptorRecordCount -ne $dir.ChainRecordCount) {
        Write-Host "  Hinweis: Rekordanzahl im Deskriptor und Zeigerkette weichen ab (bekannte Eigenheit, siehe count_mismatch)." -ForegroundColor DarkYellow
    }
    if ($dir.FormatErrors -gt 0) {
        Write-Host ("  WARNUNG: {0} Directory-Format-Fehler (Warnung 81 DIRECTORY FORMAT ERROR) - betroffene Records nur teilweise gelesen." -f $dir.FormatErrors) -ForegroundColor Yellow
    }
    if ($dir.Duplicates.Count -gt 0) {
        Write-Host ("  WARNUNG: doppelte Namen im Directory (jeweils erster Eintrag verwendet): {0}" -f ($dir.Duplicates -join ', ')) -ForegroundColor Yellow
    }
} else {
    Write-Host ("Directory (heuristischer Scan): {0} Dateien in {1} Directory-Sektoren" -f $dirList.Count, $dir.ChainRecordCount) -ForegroundColor Yellow
}
Write-Host ""

if ($dirList.Count -eq 0) {
    Write-Warning "Keine Directory-Eintraege gefunden."
    return
}

# ---- 3. Feste Strukturen referenzieren: Belegungsplan-Sektoren und Directory ----
[void](Add-SectorRef -Record $MapRecord -Track $MapTrack -Owner '<Belegungsplan>' -Role 'map')
[void](Add-SectorRef -Record ($MapRecord + 1) -Track $MapTrack -Owner '<Belegungsplan>' -Role 'map')
if ($dir.Source -eq 'pointer-chain') {
    [void](Add-SectorRef -Record $DirDescRecord -Track $DirDescTrack -Owner 'DIRECTORY' -Role 'descriptor')
    foreach ($blk in $dir.Blocks) {
        [void](Add-SectorRef -Record $blk.Record -Track $blk.Track -Owner 'DIRECTORY' -Role 'pointer')
    }
    foreach ($a in $dir.RecordAddresses) {
        [void](Add-SectorRef -Record $a[0] -Track $a[1] -Owner 'DIRECTORY' -Role 'data')
    }
}

# ---- 4. Alle Dateien verarbeiten ----
$fileResults = New-Object System.Collections.Generic.List[object]

foreach ($entry in $dirList) {
    $name = $entry.Name
    $desc = Read-Descriptor -Bytes $bytes -Record $entry.Record -Track $entry.Track
    if ($null -eq $desc) {
        Write-Warning "Deskriptor fuer '$name' liegt ausserhalb des Images - uebersprungen."
        continue
    }

    $u0 = $allocUnallocated.Count
    $c0 = $allocCrossLinks.Count
    $sectorsUsed = 0
    $allocOk = $true
    if (-not (Add-SectorRef -Record $entry.Record -Track $entry.Track -Owner $name -Role 'descriptor')) { $allocOk = $false }
    $sectorsUsed++

    $pointerBlocks = @()
    if ($desc.RecordCount -gt 0 -and -not $desc.Corrupt) {
        # Bewusst ohne zusaetzliches @(): Read-PointerChain liefert dank ",$blocks" genau die
        # Liste als ein Objekt; ein weiteres @() wuerde sie doppelt verschachteln.
        $pointerBlocks = Read-PointerChain -Bytes $bytes -Record $desc.FirstPointerSec[0] -Track $desc.FirstPointerSec[1] -MaxRecords $desc.RecordCount
    }

    # Flache Adressliste ueber alle Bloecke, auf RecordCount begrenzt.
    $dataAddrs = New-Object System.Collections.Generic.List[object]
    foreach ($blk in $pointerBlocks) {
        foreach ($a in $blk.Addresses) {
            if ($dataAddrs.Count -ge $desc.RecordCount) { break }
            $dataAddrs.Add($a)
        }
    }

    # Belegungsabgleich: Zeigersektoren und Datenrekords (ein Rekord belegt
    # Rekordlaenge/256 aufeinanderfolgende Sektoren, mindestens einen).
    if (-not $desc.Corrupt) {
        foreach ($blk in $pointerBlocks) {
            if (-not (Add-SectorRef -Record $blk.Record -Track $blk.Track -Owner $name -Role 'pointer')) { $allocOk = $false }
            $sectorsUsed++
        }
        $secPerRec = [int][math]::Max(1, [math]::Floor($desc.RecordLength / $SectorSize))
        foreach ($a in $dataAddrs) {
            $base = ($a[1] * $SectorsPerTrack) + $a[0]
            for ($k = 0; $k -lt $secPerRec; $k++) {
                $lin = $base + $k
                $r2 = $lin % $SectorsPerTrack
                $t2 = [int][math]::Floor($lin / $SectorsPerTrack)
                if (-not (Add-SectorRef -Record $r2 -Track $t2 -Owner $name -Role 'data')) { $allocOk = $false }
                $sectorsUsed++
            }
        }
    }

    # Bekannter Randfall: die Zeigerkette liefert manchmal weniger Adressen als RecordCount
    # (reale Inkonsistenz auf der Diskette). Dann zaehlt die gefundene Anzahl.
    $countMismatch = ($dataAddrs.Count -ne $desc.RecordCount)
    $effectiveRecordCount = $dataAddrs.Count

    $totalSize = 0
    if ($effectiveRecordCount -gt 0) {
        $totalSize = (($effectiveRecordCount - 1) * $desc.RecordLength) + $desc.EffectiveByteCountLast
    }

    # Fragmentiert = Datenrekords liegen nicht lueckenlos hintereinander.
    $isFrag = $false
    if ($dataAddrs.Count -gt 1) {
        $secPerRecF = [int][math]::Max(1, [math]::Floor($desc.RecordLength / $SectorSize))
        for ($k = 1; $k -lt $dataAddrs.Count; $k++) {
            $prevLin = ($dataAddrs[$k - 1][1] * $SectorsPerTrack) + $dataAddrs[$k - 1][0]
            $curLin  = ($dataAddrs[$k][1] * $SectorsPerTrack) + $dataAddrs[$k][0]
            if ($curLin -ne ($prevLin + $secPerRecF)) { $isFrag = $true; break }
        }
    }

    $fileResults.Add([PSCustomObject]@{
        Name            = $name
        Secret          = $entry.Secret
        DescriptorRecord= $entry.Record
        DescriptorTrack = $entry.Track
        DescriptorOffset= $desc.Offset
        BackwardDir     = $desc.BackwardDir
        FirstRecordPtr  = $desc.FirstRecord
        LastRecordPtr   = $desc.LastRecord
        FirstPointerSec = $desc.FirstPointerSec
        Type            = $desc.Type
        Subtype         = $desc.Subtype
        Properties      = $desc.Properties
        RecordCount     = $desc.RecordCount
        EffectiveRecordCount = $effectiveRecordCount
        CountMismatch   = $countMismatch
        RecordLength    = $desc.RecordLength
        BlockLength     = $desc.BlockLength
        ByteCountLast   = $desc.ByteCountLast
        EffectiveByteCountLast = $desc.EffectiveByteCountLast
        Size            = $totalSize
        CreationDate    = $desc.CreationDate
        ModDate         = $desc.ModDate
        CreationDateIso = $desc.CreationDateIso
        ModDateIso      = $desc.ModDateIso
        EntryPoint      = $desc.EntryPoint
        Segments        = $desc.Segments
        Seg0Start       = $desc.Seg0Start
        Seg0Length      = $desc.Seg0Length
        Seg1Start       = $desc.Seg1Start
        Seg1Length      = $desc.Seg1Length
        LowAddress      = $desc.LowAddress
        HighAddress     = $desc.HighAddress
        StackSize       = $desc.StackSize
        DataAddresses   = $dataAddrs
        PointerBlocks   = $pointerBlocks
        Corrupt         = $desc.Corrupt
        Fragmented      = $isFrag
        AllocationOk    = $allocOk
        SectorsUsed     = $sectorsUsed
        UnallocatedCount= ($allocUnallocated.Count - $u0)
        CrossLinkCount  = ($allocCrossLinks.Count - $c0)
        OutputName      = ''
    })
}

$fileResults = @($fileResults | Sort-Object Name)

# ---- 5. Ausgabedateinamen (Windows-tauglich, ohne Kollisionen) ----
# UDOS unterscheidet Gross-/Kleinschreibung, Windows nicht; manche Namen sind unter
# Windows reserviert oder enden auf Punkt/Leerzeichen.
$usedOutNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($f in $fileResults) {
    $safe = ($f.Name -replace '[\\/:*?"<>|]', '_')
    if ($UnderscoreDots) { $safe = ($safe -replace '\.', '_') }
    $safe = ($safe -replace '[. ]+$', '_')
    if ($safe -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\..*)?$') { $safe = '_' + $safe }
    $candidate = $safe
    $n = 1
    while (-not $usedOutNames.Add($candidate)) {
        $n++
        $candidate = ('{0}~{1}' -f $safe, $n)
    }
    $f.OutputName = $candidate
}

# ---- 6. Belegungsplan auswerten ----
$allocReport = $null
if ($null -ne $allocMap) {
    $statsSum = $allocMap.StoredUsed + $allocMap.StoredFree
    $statsPlausible = (($statsSum % $SectorsPerTrack) -eq 0 -and $statsSum -gt 0 -and $statsSum -le $TotalSectors)
    $coveredTracks = $Tracks
    if ($statsPlausible) { $coveredTracks = [int][math]::Floor($statsSum / $SectorsPerTrack) }
    $coveredSectors = $coveredTracks * $SectorsPerTrack

    $bitmapUsed = 0
    $bitmapUsedAll = 0
    for ($i = 0; $i -lt $TotalSectors; $i++) {
        if ($allocMap.Used[$i]) {
            $bitmapUsedAll++
            if ($i -lt $coveredSectors) { $bitmapUsed++ }
        }
    }
    $bitmapFree = $coveredSectors - $bitmapUsed
    $allocConsistent = ($bitmapUsed -eq $allocMap.StoredUsed -and $bitmapFree -eq $allocMap.StoredFree)

    $referenced = 0
    $orphans = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $TotalSectors; $i++) {
        $hasOwner = (-not [string]::IsNullOrEmpty($ownerOf[$i]))
        if ($hasOwner) { $referenced++ }
        if ($allocMap.Used[$i] -and (-not $hasOwner) -and $i -lt $coveredSectors) {
            $orphans.Add([PSCustomObject]@{ Record = ($i % $SectorsPerTrack); Track = [int][math]::Floor($i / $SectorsPerTrack) })
        }
    }

    $issues = New-Object System.Collections.Generic.List[object]
    if (-not $statsPlausible) {
        $issues.Add([PSCustomObject]@{ Severity = 'WARNING'; Code = 'STATS_SUM'; Message = ("Belegt ({0}) + frei ({1}) = {2} ist kein Vielfaches von 32 oder groesser als {3}: DISK STATISTICS ARE INCONSISTENT." -f $allocMap.StoredUsed, $allocMap.StoredFree, $statsSum, $TotalSectors) })
    } elseif ($coveredTracks -lt $Tracks) {
        $issues.Add([PSCustomObject]@{ Severity = 'INFO'; Code = 'STATS_COVERAGE'; Message = ("Die Statistik erfasst {0} von {1} Spuren ({2} Sektoren); Spuren {3}-{4} gehoeren nicht dazu." -f $coveredTracks, $Tracks, $statsSum, $coveredTracks, $MaxTrack) })
    }
    if (-not $allocConsistent) {
        $issues.Add([PSCustomObject]@{ Severity = 'WARNING'; Code = 'STATS_ALLOC'; Message = ("Gespeichert {0} belegt / {1} frei, im Plan gezaehlt {2} belegt / {3} frei: ALLOCATION IS INCONSISTENT." -f $allocMap.StoredUsed, $allocMap.StoredFree, $bitmapUsed, $bitmapFree) })
    }
    if ($allocUnallocated.Count -gt 0) {
        $issues.Add([PSCustomObject]@{ Severity = 'ERROR'; Code = 'UNALLOCATED_REF'; Message = ("{0} referenzierte Sektoren sind im Plan als frei markiert (Daten koennen ueberschrieben werden)." -f $allocUnallocated.Count) })
    }
    if ($allocCrossLinks.Count -gt 0) {
        $issues.Add([PSCustomObject]@{ Severity = 'ERROR'; Code = 'CROSS_LINK'; Message = ("{0} Sektoren werden von mehr als einer Datei benutzt (Cross-Link)." -f $allocCrossLinks.Count) })
    }
    if ($allocInvalidRefs.Count -gt 0) {
        $issues.Add([PSCustomObject]@{ Severity = 'ERROR'; Code = 'INVALID_REF'; Message = ("{0} Adressen liegen ausserhalb der Diskette." -f $allocInvalidRefs.Count) })
    }
    if ($orphans.Count -gt 0) {
        $issues.Add([PSCustomObject]@{ Severity = 'INFO'; Code = 'ORPHAN'; Message = ("{0} Sektoren sind als belegt markiert, gehoeren aber zu keiner Datei (Systembereich, beim Formatieren als defekt markiert oder verloren)." -f $orphans.Count) })
    }

    $allocReport = [PSCustomObject]@{
        CoveredTracks   = $coveredTracks
        StatsPlausible  = $statsPlausible
        BitmapUsed      = $bitmapUsed
        BitmapFree      = $bitmapFree
        BitmapUsedAll   = $bitmapUsedAll
        AllocConsistent = $allocConsistent
        Referenced      = $referenced
        Orphans         = $orphans
        Issues          = $issues
    }
}

# ---- 7. Anzeige ----
$fileResults | Format-Table -AutoSize @(
    @{Label='Name'; Expression={$_.Name}},
    @{Label='Typ'; Expression={$_.Type}},
    @{Label='Sec'; Expression={if($_.Secret){'*'}else{''}}},
    @{Label='Frag'; Expression={if($_.Fragmented){'*'}else{''}}},
    @{Label='Mism'; Expression={if($_.CountMismatch){'!'}else{''}}},
    @{Label='Corr'; Expression={if($_.Corrupt){'X'}else{''}}},
    @{Label='Alloc'; Expression={if($_.AllocationOk){''}else{'!'}}},
    @{Label='Recs'; Expression={$_.RecordCount}},
    @{Label='Groesse'; Expression={$_.Size}},
    @{Label='Erstellt'; Expression={$_.CreationDate}},
    @{Label='Geaendert'; Expression={$_.ModDate}}
)

if ($null -ne $allocReport) {
    Write-Host ""
    Write-Host ("=== Belegungsplan (Spur {0}, Sektor 0-1) ===" -f $MapTrack) -ForegroundColor Cyan
    Write-Host ("Diskettenname     : {0}" -f $allocMap.DiskName)
    Write-Host ("Statistik (Plan)  : {0} belegt, {1} frei = {2} Sektoren ({3} Spuren)" -f $allocMap.StoredUsed, $allocMap.StoredFree, ($allocMap.StoredUsed + $allocMap.StoredFree), $allocReport.CoveredTracks)
    $cmpColor = 'Green'
    $cmpText = 'OK'
    if (-not $allocReport.AllocConsistent) { $cmpColor = 'Yellow'; $cmpText = 'ABWEICHUNG' }
    Write-Host ("Bits im Plan      : {0} belegt, {1} frei (ueber {2} Spuren) -> {3}" -f $allocReport.BitmapUsed, $allocReport.BitmapFree, $allocReport.CoveredTracks, $cmpText) -ForegroundColor $cmpColor
    Write-Host ("Von Dateien belegt: {0} Sektoren referenziert" -f $allocReport.Referenced)
    $errColor = 'Green'
    if ($allocUnallocated.Count -gt 0 -or $allocCrossLinks.Count -gt 0 -or $allocInvalidRefs.Count -gt 0) { $errColor = 'Red' }
    Write-Host ("Nicht als belegt markiert: {0} | Cross-Links: {1} | Ungueltige Adressen: {2}" -f $allocUnallocated.Count, $allocCrossLinks.Count, $allocInvalidRefs.Count) -ForegroundColor $errColor
    if ($allocReport.Orphans.Count -gt 0) {
        $orphanByTrack = [ordered]@{}
        foreach ($oph in $allocReport.Orphans) {
            # String-Schluessel: bei [ordered] wuerde ein int-Index als Position gelesen.
            $trackKey = [string]$oph.Track
            if ($orphanByTrack.Contains($trackKey)) { $orphanByTrack[$trackKey] = $orphanByTrack[$trackKey] + 1 } else { $orphanByTrack[$trackKey] = 1 }
        }
        $orphanText = (($orphanByTrack.Keys | ForEach-Object { 'Spur {0}: {1}' -f $_, $orphanByTrack[$_] }) -join ', ')
        Write-Host ("Belegt ohne Datei : {0} Sektoren ({1})" -f $allocReport.Orphans.Count, $orphanText) -ForegroundColor DarkYellow
        Write-Host "  (Systemdisketten belegen laut Handbuch zusaetzlich 38 Sektoren fuer Urlader und GET/SAVE-Paket;" -ForegroundColor DarkGray
        Write-Host "   einzelne weitere Sektoren sind meist beim Formatieren als defekt markiert oder verloren.)" -ForegroundColor DarkGray
    }
    foreach ($iss in $allocReport.Issues) {
        if ($iss.Severity -eq 'ERROR') { Write-Host ("  [FEHLER] {0}" -f $iss.Message) -ForegroundColor Red }
        elseif ($iss.Severity -eq 'WARNING') { Write-Host ("  [WARNUNG] {0}" -f $iss.Message) -ForegroundColor Yellow }
    }
}

# ---- Diagnose: sehr viele Dateien mit 0 Datenrekords deuten auf ein Adressproblem hin ----
$zeroCount = @($fileResults | Where-Object { $_.EffectiveRecordCount -eq 0 }).Count
if ($fileResults.Count -gt 0 -and $zeroCount -gt ($fileResults.Count * 0.5)) {
    Write-Host ""
    Write-Host "WARNUNG: $zeroCount von $($fileResults.Count) Dateien haben 0 Datenrekords." -ForegroundColor Red
    Write-Host "Das deutet auf ein Problem bei der Adressberechnung hin (Sollwert: Directory-Deskriptor bei Offset 0x02C000)." -ForegroundColor Red
    Write-Host ""
}

# ---- 8. JSON-Export ----
if (-not $JsonPath) {
    if (-not (Test-Path -LiteralPath $OutputDir)) {
        New-Item -ItemType Directory -Path $OutputDir | Out-Null
    }
    $OutputDirResolvedForJson = (Resolve-Path -LiteralPath $OutputDir).ProviderPath
    $JsonPath = Join-Path $OutputDirResolvedForJson "metadata.json"
} else {
    $jsonDir = Split-Path -Parent $JsonPath
    if ($jsonDir -and -not (Test-Path -LiteralPath $jsonDir)) {
        New-Item -ItemType Directory -Path $jsonDir | Out-Null
    }
}

$jsonFiles = $fileResults | ForEach-Object {
    $f = $_
    [PSCustomObject]@{
        name        = $f.Name
        secret      = $f.Secret
        output_name = $f.OutputName

        # ---- Deskriptor: flach, alle dokumentierten Felder (Abschn. 5.2.3) ----
        descriptor = [ordered]@{
            record                    = $f.DescriptorRecord
            track                     = $f.DescriptorTrack
            offset                    = $f.DescriptorOffset
            backward_directory_record = $f.BackwardDir[0]
            backward_directory_track  = $f.BackwardDir[1]
            first_data_record_record  = $f.FirstRecordPtr[0]
            first_data_record_track   = $f.FirstRecordPtr[1]
            last_data_record_record   = $f.LastRecordPtr[0]
            last_data_record_track    = $f.LastRecordPtr[1]
            type                      = $f.Type
            subtype                   = $f.Subtype
            properties                = $f.Properties
            record_count              = $f.RecordCount
            record_length             = $f.RecordLength
            block_length              = $f.BlockLength
            entry_point               = $f.EntryPoint
            byte_count_last_record    = $f.ByteCountLast
            effective_byte_count_last_record = $f.EffectiveByteCountLast
            creation_date             = $f.CreationDate
            creation_date_iso         = $f.CreationDateIso
            modification_date         = $f.ModDate
            modification_date_iso     = $f.ModDateIso
            first_pointer_sector_record = $f.FirstPointerSec[0]
            first_pointer_sector_track  = $f.FirstPointerSec[1]
            # Nur bei Typ P (Procedure) belegt:
            segments                  = @($f.Segments | ForEach-Object { [ordered]@{ index = $_.Index; start = $_.Start; length = $_.Length } })
            low_address               = $f.LowAddress
            high_address              = $f.HighAddress
            stack_size                = $f.StackSize
        }

        # ---- Zeigersektoren: jeder Block der Kette mit allen Feldern (Abschn. 5.2.4) ----
        pointer_records = @($f.PointerBlocks | ForEach-Object {
            [ordered]@{
                record                  = $_.Record
                track                   = $_.Track
                offset                  = $_.Offset
                first_block             = $_.IsFirst
                entries_start_offset    = $_.EntriesStart
                descriptor_pointer_record = $(if ($_.IsFirst) { $_.DescriptorPointer[0] } else { $null })
                descriptor_pointer_track  = $(if ($_.IsFirst) { $_.DescriptorPointer[1] } else { $null })
                addresses               = @($_.Addresses | ForEach-Object { [ordered]@{ record = $_[0]; track = $_[1] } })
                adrctr                  = $_.Adrctr
                bckzgr_record           = $_.Bckzgr[0]
                bckzgr_track            = $_.Bckzgr[1]
                forzgr_record           = $_.Forzgr[0]
                forzgr_track            = $_.Forzgr[1]
            }
        })

        # ---- abgeleitete Werte ----
        size_bytes             = $f.Size
        effective_record_count = $f.EffectiveRecordCount
        count_mismatch         = $f.CountMismatch
        fragmented             = $f.Fragmented
        corrupt                = $f.Corrupt
        allocation = [ordered]@{
            ok                  = $f.AllocationOk
            sectors_used        = $f.SectorsUsed
            unallocated_sectors = $f.UnallocatedCount
            cross_linked_sectors= $f.CrossLinkCount
        }
    }
}

$allocJson = $null
if ($null -ne $allocReport) {
    $allocJson = [ordered]@{
        location = [ordered]@{ record = $MapRecord; track = $MapTrack; length_bytes = $MapLength }
        disk_name = $allocMap.DiskName
        stored_statistics = [ordered]@{
            used           = $allocMap.StoredUsed
            free           = $allocMap.StoredFree
            total          = ($allocMap.StoredUsed + $allocMap.StoredFree)
            covered_tracks = $allocReport.CoveredTracks
            plausible      = $allocReport.StatsPlausible
        }
        bitmap_counts = [ordered]@{
            used_in_covered_tracks = $allocReport.BitmapUsed
            free_in_covered_tracks = $allocReport.BitmapFree
            used_all_tracks        = $allocReport.BitmapUsedAll
        }
        allocation_consistent = $allocReport.AllocConsistent
        referenced_sectors    = $allocReport.Referenced
        trailer_bytes_0x179_0x17F = $allocMap.TrailerHex
        unallocated_references = @($allocUnallocated | ForEach-Object { [ordered]@{ owner = $_.Owner; role = $_.Role; record = $_.Record; track = $_.Track } })
        cross_links = @($allocCrossLinks | ForEach-Object { [ordered]@{ owner = $_.Owner; previous_owner = $_.PreviousOwner; role = $_.Role; record = $_.Record; track = $_.Track } })
        invalid_references = @($allocInvalidRefs | ForEach-Object { [ordered]@{ owner = $_.Owner; role = $_.Role; record = $_.Record; track = $_.Track } })
        orphan_sectors = @($allocReport.Orphans | ForEach-Object { [ordered]@{ record = $_.Record; track = $_.Track } })
        issues = @($allocReport.Issues | ForEach-Object { [ordered]@{ severity = $_.Severity; code = $_.Code; message = $_.Message } })
        # je Spur 32 Zeichen, Zeichen n = Sektor n (1 = belegt)
        tracks = @($allocMap.TrackStrings)
    }
}

$dirJson = [ordered]@{
    source                  = $dir.Source
    entry_count             = $dirList.Count
    record_count_descriptor = $dir.DescriptorRecordCount
    record_count_chain      = $dir.ChainRecordCount
    format_errors           = $dir.FormatErrors
    duplicate_names         = @($dir.Duplicates)
    record_addresses        = @($dir.RecordAddresses | ForEach-Object { [ordered]@{ record = $_[0]; track = $_[1] } })
}

# ---- Systembereiche (Urlader, GET/SAVE-Paket) erkennen ----
$systemAreas = New-Object System.Collections.Generic.List[object]
$bootSectors = @(@(0, 0), @(7, 22), @(8, 22), @(9, 22))
$getSaveSectors = New-Object System.Collections.Generic.List[object]
for ($r = 0; $r -le 15; $r++) { $getSaveSectors.Add(@($r, 21)) }
for ($r = 12; $r -le 15; $r++) { $getSaveSectors.Add(@($r, 22)) }
for ($r = 2; $r -le 15; $r++) { $getSaveSectors.Add(@($r, 23)) }
foreach ($def in @(
        @{ Key = 'bootloader'; FileName = 'UDOS_BOOTLOADER.bin'; Label = 'Urlader (4 Sektoren)'; Sectors = $bootSectors },
        @{ Key = 'get_save';   FileName = 'UDOS_GETSAVE.bin';    Label = 'GET/SAVE-Paket (34 Sektoren)'; Sectors = $getSaveSectors.ToArray() })) {
    $present = ($null -ne $allocMap)
    foreach ($sc in $def.Sectors) {
        $sidx = ($sc[1] * $SectorsPerTrack) + $sc[0]
        if ($null -eq $allocMap -or -not $allocMap.Used[$sidx] -or -not [string]::IsNullOrEmpty($ownerOf[$sidx])) { $present = $false; break }
    }
    $systemAreas.Add([PSCustomObject]@{
        Key = $def.Key; FileName = $def.FileName; Label = $def.Label
        Sectors = $def.Sectors; Present = $present
    })
}
Write-Host ""
foreach ($sa in $systemAreas) {
    $txt = if ($sa.Present) { 'vorhanden' } else { 'nicht vorhanden' }
    Write-Host ("Systembereich     : {0}: {1}" -f $sa.Label, $txt)
}

$jsonRoot = [ordered]@{
    generator = "Extract-UDOS.ps1 $ScriptVersion"
    image     = [ordered]@{
        file              = (Split-Path -Leaf $ResolvedPath)
        size_bytes        = $bytes.Length
        tracks            = $Tracks
        sectors_per_track = $SectorsPerTrack
        sector_size       = $SectorSize
        disk_name         = $(if ($null -ne $allocMap) { $allocMap.DiskName } else { $null })
        filesystem_profile= $fsProfile
    }
    directory      = $dirJson
    allocation_map = $allocJson
    system_area    = @($systemAreas | ForEach-Object {
            [ordered]@{
                name    = $_.Key
                present = $_.Present
                file    = $_.FileName
                sectors = @($_.Sectors | ForEach-Object { [ordered]@{ record = $_[0]; track = $_[1] } })
            }
        })
    files          = @($jsonFiles)
}

try {
    $jsonRoot | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $JsonPath -Encoding UTF8 -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $JsonPath)) {
        throw "Set-Content lief ohne Fehler, aber die Datei existiert danach nicht unter '$JsonPath'."
    }
    $jsonInfo = Get-Item -LiteralPath $JsonPath
    Write-Host ""
    Write-Host "JSON-Metadaten geschrieben: $($jsonInfo.FullName) ($($jsonInfo.Length) Byte)" -ForegroundColor Green
} catch {
    Write-Host ""
    Write-Error "JSON-Metadaten konnten NICHT geschrieben werden nach '$JsonPath': $_"
}

if ($DryRun) {
    Write-Host "DryRun aktiv - es wurden keine Dateien extrahiert." -ForegroundColor Yellow
    return
}

# ---- .fileinfo je Datei (Option -FileInfo), Format des k1520DiskTool ----
# Aufbau nach echten DiskTool-Beispieldateien: Kopfkommentar, dann Zeilen "schluessel=wert".
#   fs       Dateisystem (udos)
#   name     UDOS-Dateiname (der Name der Wirtsdatei darf davon abweichen)
#   typ      A, B, D oder P
#   eig      Eigenschaften (W E L S R F), "-" wenn keine
#   start    Einsprungadresse (Deskriptor 14H/15H), hexadezimal
#   satz     Rekordlaenge, dezimal
#   block    Blocklaenge (Deskriptor 11H/12H), dezimal
#   rest     Byteanzahl im letzten Rekord (Deskriptor 16H/17H, roh), dezimal
#   segment  erster Segmentslot (Deskriptor 28H-2BH) START:LAENGE (Start hex, Laenge dezimal)
#   mem      LOW:HIGH:STACK (Deskriptor 7AH-7FH), hexadezimal
#   zusatz   Deskriptor 2CH-2FH (zweiter Segmentslot) als 32-Bit-Hexzahl, 0 wenn leer
#   segs     nur bei Programmen (Typ P) mit mehr als einem Segment: alle Segmente
#            START+LAENGE (hex), Komma-getrennt
#   erst / geaend  Erstellungs- und Aenderungsdatum JJMMTT
function Format-FileInfo {
    param($FileObj)

    $props = $FileObj.Properties
    if ([string]::IsNullOrEmpty($props)) { $props = '-' }

    # Segmentangaben (Deskriptor ab 28H, je 4 Byte Start+Laenge). Alle drei Felder kommen aus
    # den ROHEN Bytes, unabhaengig vom Dateityp (auch Textdateien tragen dort Werte):
    #   segment=  erster Slot (28H-2BH): Start hex : Laenge dezimal
    #   zusatz=   zweiter Slot (2CH-2FH) als 32-Bit-Zahl (Byte 0 = niederwertig) in Hex ohne
    #             fuehrende Nullen, "0" wenn alle vier Bytes 0 sind
    #   segs=     NUR bei Programmen (Typ P) mit mehr als einem Segment: alle Segmente der
    #             abgeschlossenen Liste als START+LAENGE (hex), durch Komma getrennt
    $firstSeg = ('{0:X4}:{1}' -f $FileObj.Seg0Start, $FileObj.Seg0Length)
    $zusatzValue = [long]$FileObj.Seg1Start + ([long]$FileObj.Seg1Length * 65536)
    $zusatz = ('{0:X}' -f $zusatzValue)
    $segsText = ''
    if ($FileObj.Type -eq 'P' -and $FileObj.Segments.Count -gt 1) {
        $segsList = New-Object System.Collections.Generic.List[string]
        foreach ($sg in $FileObj.Segments) {
            $segsList.Add(('{0:X4}+{1:X4}' -f $sg.Start, $sg.Length))
        }
        $segsText = ($segsList -join ',')
    }

    $created = '000000'
    if ($FileObj.CreationDate -match '^[0-9]{6}$') { $created = $FileObj.CreationDate }
    $modified = '000000'
    if ($FileObj.ModDate -match '^[0-9]{6}$') { $modified = $FileObj.ModDate }

    $L = New-Object System.Collections.Generic.List[string]
    $L.Add(("# k1520DiskTool - Angaben zu '{0}'." -f $FileObj.Name))
    $L.Add('# Sie stehen NICHT in der Datei selbst.  Beim Einfuegen (`put`) werden sie')
    $L.Add('# wieder uebernommen.')
    $L.Add('# Ohne sie kann das Werkzeug nicht wissen, was fuer eine Datei das ist -')
    $L.Add('# aus einem Programm wuerde eine Binaerdatei, die nicht laeuft.')
    $L.Add('# Loeschen schadet nur dieser einen Datei; die Zeilenform ist dieselbe wie in')
    $L.Add('# udos-dateiangaben.txt bzw. cpm-dateiangaben.txt.')
    $L.Add('fs=udos')
    $L.Add(('name={0}' -f $FileObj.Name))
    # Subtype (Deskriptor 0CH, Bits 3..0) wird als Dezimalzahl angehaengt, z.B. P1; Subtype 0 ohne Zusatz.
    $typText = [string]$FileObj.Type
    if ([int]$FileObj.Subtype -ne 0) { $typText += [string][int]$FileObj.Subtype }
    $L.Add(('typ={0}' -f $typText))
    $L.Add(('eig={0}' -f $props))
    $L.Add(('start={0:X4}' -f $FileObj.EntryPoint))
    $L.Add(('satz={0}' -f $FileObj.RecordLength))
    $L.Add(('block={0}' -f $FileObj.BlockLength))
    $L.Add(('rest={0}' -f $FileObj.ByteCountLast))
    $L.Add(('segment={0}' -f $firstSeg))
    $L.Add(('mem={0:X4}:{1:X4}:{2:X4}' -f $FileObj.LowAddress, $FileObj.HighAddress, $FileObj.StackSize))
    $L.Add(('zusatz={0}' -f $zusatz))
    if ($segsText.Length -gt 0) { $L.Add(('segs={0}' -f $segsText)) }
    $L.Add(('erst={0}' -f $created))
    $L.Add(('geaend={0}' -f $modified))
    return (($L -join "`n") + "`n")
}

# ---- 9. Dateien schreiben ----
if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir | Out-Null
}
$OutputDirResolved = (Resolve-Path -LiteralPath $OutputDir).ProviderPath

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$writeErrors = 0
$skippedCorrupt = 0
$written = 0
foreach ($f in $fileResults) {
    if ($f.Corrupt) {
        $skippedCorrupt++
        continue
    }
    $destPath = Join-Path $OutputDirResolved $f.OutputName
    try {
        $parts = New-Object System.Collections.Generic.List[byte[]]
        for ($i = 0; $i -lt $f.DataAddresses.Count; $i++) {
            $addr = $f.DataAddresses[$i]
            $o = Get-Offset -Record $addr[0] -Track $addr[1]
            $len = $f.RecordLength
            if ($i -eq $f.DataAddresses.Count - 1) { $len = $f.EffectiveByteCountLast }
            if ($len -le 0) { $len = $f.RecordLength }
            # Bounds: $o selbst muss im Image liegen, sonst wirft Array.Copy auch bei Laenge 0.
            if ($o -lt 0 -or $o -ge $bytes.Length) { $len = 0 }
            elseif ($o + $len -gt $bytes.Length) { $len = [math]::Max(0, $bytes.Length - $o) }
            $slice = New-Object byte[] $len
            if ($len -gt 0) { [Array]::Copy($bytes, $o, $slice, 0, $len) }
            $parts.Add($slice)
        }
        $totalLen = 0
        foreach ($p in $parts) { $totalLen += $p.Length }
        $combined = New-Object byte[] $totalLen
        $pos = 0
        foreach ($p in $parts) {
            [Array]::Copy($p, 0, $combined, $pos, $p.Length)
            $pos += $p.Length
        }
        if ($TrimAtEof -and $f.Type -eq 'A') {
            $eofPos = [Array]::IndexOf($combined, [byte]255)
            if ($eofPos -ge 0) {
                $trimmed = New-Object byte[] $eofPos
                if ($eofPos -gt 0) { [Array]::Copy($combined, 0, $trimmed, 0, $eofPos) }
                $combined = $trimmed
            }
        }
        [System.IO.File]::WriteAllBytes($destPath, $combined)
        $written++

        if ($FileInfo) {
            $infoPath = $destPath + '.fileinfo'
            [System.IO.File]::WriteAllText($infoPath, (Format-FileInfo -FileObj $f), $utf8NoBom)
        }
    } catch {
        Write-Warning "Fehler bei '$($f.Name)': $_"
        $writeErrors++
    }
}

if ($ExtractSystem) {
    foreach ($sa in $systemAreas) {
        if (-not $sa.Present) {
            Write-Host ("Systembereich '{0}' nicht vorhanden - nicht extrahiert." -f $sa.Label) -ForegroundColor DarkYellow
            continue
        }
        try {
            $buf = New-Object byte[] ($sa.Sectors.Count * $SectorSize)
            $bpos = 0
            foreach ($sc in $sa.Sectors) {
                [Array]::Copy($bytes, (Get-Offset -Record $sc[0] -Track $sc[1]), $buf, $bpos, $SectorSize)
                $bpos += $SectorSize
            }
            [System.IO.File]::WriteAllBytes((Join-Path $OutputDirResolved $sa.FileName), $buf)
            Write-Host ("Systembereich geschrieben: {0} ({1} Byte)" -f $sa.FileName, $buf.Length) -ForegroundColor Green
        } catch {
            Write-Warning "Fehler bei Systembereich '$($sa.FileName)': $_"
            $writeErrors++
        }
    }
}

if ($skippedCorrupt -gt 0) {
    Write-Host ""
    Write-Host "$skippedCorrupt Datei(en) mit unplausiblem Deskriptor uebersprungen - siehe 'corrupt: true' in der JSON-Datei." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Fertig: $written von $($fileResults.Count) Dateien nach '$OutputDirResolved' geschrieben." -ForegroundColor Green
if ($FileInfo) {
    Write-Host "Zu jeder extrahierten Datei wurde eine .fileinfo-Datei geschrieben." -ForegroundColor Green
}
if ($writeErrors -gt 0) {
    Write-Host "$writeErrors Datei(en) mit Fehler." -ForegroundColor Red
}
$fragCount = @($fileResults | Where-Object { $_.Fragmented }).Count
Write-Host "$fragCount Datei(en) waren fragmentiert und wurden ueber die Zeigersektor-Kette zusammengesetzt." -ForegroundColor DarkCyan
