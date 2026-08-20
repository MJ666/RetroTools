<#
.SYNOPSIS
    Extrahiert Dateien aus einem Robotron UDOS/NDOS Diskettenimage (P8000) korrekt,
    inklusive fragmentierter Dateien, und exportiert Metadaten als JSON.

.BESCHREIBUNG
    Implementiert den in Abschnitt 5 - 5.2.4 des UDOS-Systemhandbuchs (EAW,
    Ausgabe 12/86) dokumentierten Aufbau des Dateiverwaltungssystems NDOS:

    DISKETTENGEOMETRIE:
        80 Spuren x 32 Sektoren x 256 Byte (doppelseitiges 80-Spur-Format).
        Adresse(Record,Spur) = Spur * (32*256) + Record * 256
        Record 0-31, Spur 0-79. (Bestaetigt: 79*8192+31*256+256 = 655360 Byte,
        exakt die Groesse aller bisher gesehenen Images.)

    1) DIRECTORY (Abschn. 5.2.2):
       Pro Eintrag: [1 Byte Laenge (Bit0-6) + Secret-Flag (Bit7)]
                    [Name als ASCII, 1-32 Byte]
                    [2 Byte: Diskettenadresse des DESKRIPTORS der Datei]
       Ein Eintrag 0xFF beendet einen Directory-Sektor.

    2) DESKRIPTOR (Abschn. 5.2.3, immer 256 Byte, referenziert vom Directory):
       06/07  Rueckzeiger zum Directory-Sektor
       08/09  Zeiger zum ersten Datenrekord
       0A/0B  Zeiger zum letzten Datenrekord
       0C     Dateityp/Subtyp (Bit4=B, Bit5=A, Bit6=D, Bit7=P; Bit0-3=Subtyp)
       0D/0E  Anzahl der Datenrekords (16-Bit little-endian)
       0F/10  Rekordlaenge (16-Bit little-endian, meist 256)
       11/12  Blocklaenge
       13     Dateieigenschaften (Bit7=W,6=E,5=L,4=S,3=R,2=F)
       14/15  Programmstartadresse (nur Typ P)
       16/17  Byteanzahl im letzten Rekord
       18-1F  Erstellungsdatum (JJMMTT als ASCII + 2 Byte)
       20-27  Datum letzte Aenderung
       80/81  Zeiger zum ERSTEN ZEIGERSEKTOR der Datei

    3) ZEIGERSEKTOR (Abschn. 5.2.4, immer 256 Byte):
       00/01     Rueckwaertszeiger (zum vorherigen Zeigersektor bzw. beim
                 ersten Zeigersektor zum Deskriptor)
       02-F9     bis zu 124 Adressen (je 2 Byte: Record,Spur) der tatsaechlichen
                 Datenrekords der Datei, IN DER ECHTEN REIHENFOLGE (kann von
                 der physischen Spur-/Recordnummer abweichen -> Fragmentierung!)
       FA/FB     ADRCTR: relative Adresse (Byte-Offset im Sektor) des letzten
                 gueltigen Eintrags
       FC/FD     BCKZGR: Rueckwaertszeiger (Diskettenadresse des vorherigen
                 Zeigersektors)
       FE/FF     FORZGR: Vorwaertszeiger zum naechsten Zeigersektor, oder
                 0xFFFF wenn letzter Zeigersektor der Datei

    DATEIGROESSE = (Anzahl Datenrekords - 1) * Rekordlaenge + Byteanzahl im
    letzten Rekord (exakte Angabe aus dem Deskriptor, keine Heuristik mehr!).

    Dieser Algorithmus wurde gegen das UDOS-Systemhandbuch UND gegen echte
    Diskettenimages verifiziert (u.a. FORMAT.S, ZGA.S, KON.S, MT.S liefern
    jetzt durchgehend lesbaren Z80-Assembler-Quelltext statt kaputter/leerer
    Daten wie bei der fruehen Heuristik-Version dieses Skripts).

.PARAMETER Path
    Pfad zur .img-Datei.

.PARAMETER OutputDir
    Zielordner fuer die extrahierten Dateien.

.PARAMETER JsonPath
    Pfad fuer den JSON-Metadaten-Export (Default: <OutputDir>\metadata.json).

.PARAMETER DryRun
    Nur Directory/Metadaten anzeigen und JSON schreiben, keine Dateien extrahieren.

.BEISPIELE
    .\Extract-UDOS.ps1 -Path .\TestImage.img -DryRun
    .\Extract-UDOS.ps1 -Path .\TestImage.img -OutputDir .\extrahiert
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [string]$OutputDir = ".\extrahiert",

    [string]$JsonPath,

    [switch]$DryRun
)

# ---- Diskettengeometrie (UDOS-Systemhandbuch, doppelseitiges 80-Spur-Format) ----
$SectorSize        = 256
$SectorsPerTrack   = 32
$TrackBytes        = $SectorsPerTrack * $SectorSize   # 8192
$MaxTrack          = 79
$MaxRecord         = $SectorsPerTrack                 # 0-31
# -----------------------------------------------------------------------------

if (-not (Test-Path -LiteralPath $Path)) {
    Write-Error "Datei nicht gefunden: $Path"
    return
}

# Wichtig: .NET-Methoden (z.B. [System.IO.File]::ReadAllBytes, New-Item mit relativen
# Pfaden) verwenden intern Environment.CurrentDirectory, was vom PowerShell-eigenen
# Arbeitsverzeichnis ($PWD) abweichen kann. Das fuehrt dazu, dass relative Pfade (wie
# der Default ".\extrahiert") an einem unerwarteten Ort landen (z.B. C:\WINDOWS\system32),
# ohne Fehlermeldung - die Datei "fehlt" dann scheinbar. Deshalb hier beide synchronisieren:
[System.IO.Directory]::SetCurrentDirectory($PWD.ProviderPath)

$ResolvedPath = (Resolve-Path -LiteralPath $Path).ProviderPath
$bytes = [System.IO.File]::ReadAllBytes($ResolvedPath)
Write-Host "Image: $ResolvedPath ($($bytes.Length) Byte)" -ForegroundColor Cyan

function Get-Offset {
    param([int]$Record, [int]$Track)
    return ($Track * $TrackBytes) + ($Record * $SectorSize)
}

# ---- Directory-Sektoren finden (strenger Test: komplett parsebar, endet mit 0xFF + Nullpadding) ----
function Try-ParseDirSector {
    param([byte[]]$Bytes, [int]$SectorStart)

    $entries = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $SectorSize) {
        $lb = $Bytes[$SectorStart + $i]
        if ($lb -eq 0xFF) {
            $restOk = $true
            for ($k = $i + 1; $k -lt $SectorSize; $k++) {
                if ($Bytes[$SectorStart + $k] -ne 0x00) { $restOk = $false; break }
            }
            return @{ Ok = $restOk; Entries = $entries }
        }
        if ($lb -eq 0x00) { return @{ Ok = $false; Entries = $entries } }

        $nameLen = $lb -band 0x7F
        $secret  = [bool]($lb -band 0x80)
        if ($nameLen -eq 0 -or ($i + 1 + $nameLen + 2) -gt $SectorSize) {
            return @{ Ok = $false; Entries = $entries }
        }
        $isPrintable = $true
        for ($k = 0; $k -lt $nameLen; $k++) {
            $c = $Bytes[$SectorStart + $i + 1 + $k]
            if ($c -lt 32 -or $c -gt 126) { $isPrintable = $false; break }
        }
        if (-not $isPrintable) { return @{ Ok = $false; Entries = $entries } }

        $record = $Bytes[$SectorStart + $i + 1 + $nameLen]
        $track  = $Bytes[$SectorStart + $i + 1 + $nameLen + 1]
        if ($record -ge $MaxRecord -or $track -gt $MaxTrack) {
            return @{ Ok = $false; Entries = $entries }
        }

        $nameBytes = $Bytes[($SectorStart + $i + 1)..($SectorStart + $i + $nameLen)]
        $name = -join ($nameBytes | ForEach-Object { [char]$_ })

        $entries.Add([PSCustomObject]@{ Name = $name; Secret = $secret; Record = $record; Track = $track })
        $i += 1 + $nameLen + 2
    }
    return @{ Ok = $false; Entries = $entries }
}

$totalSectors = [math]::Floor($bytes.Length / $SectorSize)
$dirEntries = @{}
$dirSectorCount = 0
for ($s = 0; $s -lt $totalSectors; $s++) {
    $result = Try-ParseDirSector -Bytes $bytes -SectorStart ($s * $SectorSize)
    if ($result.Ok -and $result.Entries.Count -ge 2) {
        $dirSectorCount++
        foreach ($e in $result.Entries) {
            $dirEntries[$e.Name] = $e
        }
    }
}
Write-Host "Directory-Sektoren gefunden: $dirSectorCount, eindeutige Dateien: $($dirEntries.Count)" -ForegroundColor Cyan
Write-Host ""

if ($dirEntries.Count -eq 0) {
    Write-Warning "Keine Directory-Eintraege gefunden."
    return
}

# ---- Deskriptor lesen ----
function Read-Descriptor {
    param([byte[]]$Bytes, [int]$Record, [int]$Track)

    $o = Get-Offset -Record $Record -Track $Track
    if ($o + 256 -gt $Bytes.Length) { return $null }

    # Bewusst per [Array]::Copy statt Bereichsoperator ($Bytes[$o..($o+255)]) - garantiert
    # ein echtes byte[] fester Laenge 256, ohne Sonderfaelle bei Array-Indizierung.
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

    # Nur bei Typ P (Procedure) belegte Felder (Abschn. 5.2.3): bis zu 16 Segmente
    # (Startadresse+Laenge, je 4 Byte ab 0x28), Low/High Address und Stackgroesse
    # (0x7A-0x7F). Ein Segment gilt als "belegt", solange Start UND Laenge nicht
    # beide 0x0000 oder beide 0xFFFF sind (beide Muster wurden im Handbuchbeispiel
    # als Fuellwerte hinter dem letzten echten Segment beobachtet).
    $segments = New-Object System.Collections.Generic.List[object]
    for ($si = 0; $si -lt 16; $si++) {
        $segOff = 0x28 + ($si * 4)
        $segStart = [int]$d[$segOff]     + ([int]$d[$segOff+1] * 256)
        $segLen   = [int]$d[$segOff+2]   + ([int]$d[$segOff+3] * 256)
        if (($segStart -eq 0 -and $segLen -eq 0) -or ($segStart -eq 0xFFFF -and $segLen -eq 0xFFFF)) {
            break
        }
        $segments.Add([PSCustomObject]@{ Index = $si; Start = $segStart; Length = $segLen })
    }
    $lowAddress  = [int]$d[0x7A] + ([int]$d[0x7B] * 256)
    $highAddress = [int]$d[0x7C] + ([int]$d[0x7D] * 256)
    $stackSize   = [int]$d[0x7E] + ([int]$d[0x7F] * 256)

    # 16-Bit-Werte bewusst als reine Arithmetik statt -bor/-shl (Low-Byte + High-Byte*256) -
    # eindeutig und ohne jede Unklarheit bei Operatorrangfolge oder Typumwandlung.
    [PSCustomObject]@{
        Offset          = $o
        BackwardDir     = @($d[0x06], $d[0x07])
        FirstRecord     = @($d[0x08], $d[0x09])
        LastRecord      = @($d[0x0A], $d[0x0B])
        Type            = $type
        Subtype         = ($typeSub -band 0x0F)
        RecordCount     = [int]$d[0x0D] + ([int]$d[0x0E] * 256)
        RecordLength    = [int]$d[0x0F] + ([int]$d[0x10] * 256)
        BlockLength     = [int]$d[0x11] + ([int]$d[0x12] * 256)
        Properties      = $propList -join ''
        EntryPoint      = [int]$d[0x14] + ([int]$d[0x15] * 256)
        ByteCountLast   = [int]$d[0x16] + ([int]$d[0x17] * 256)
        CreationDate    = $creationDate
        ModDate         = $modDate
        FirstPointerSec = @($d[0x80], $d[0x81])
        Segments        = $segments
        LowAddress      = $lowAddress
        HighAddress     = $highAddress
        StackSize       = $stackSize
    }
}

# ---- Zeigersektor-Kette lesen ----
# Liefert JEDEN Zeigersektor-Block der Kette mit allen im Handbuch (Abschn. 5.2.4)
# dokumentierten Feldern:
#   00/01  Rueckwaertszeiger (zum vorherigen Block bzw. beim ersten Block zum Deskriptor)
#   02-F9  bis zu 124 Adressen (Record,Spur) der Datenrekords
#   FA/FB  ADRCTR - Byte-Offset des letzten gueltigen Eintrags
#   FC/FD  BCKZGR - Diskettenadresse des vorherigen Zeigersektors
#   FE/FF  FORZGR - Diskettenadresse des naechsten Zeigersektors (0xFFFF = Ende)
function Read-PointerChain {
    param([byte[]]$Bytes, [int]$Record, [int]$Track, [int]$MaxRecords)

    $blocks = New-Object System.Collections.Generic.List[object]
    $curRecord = $Record
    $curTrack = $Track
    $visited = New-Object System.Collections.Generic.HashSet[string]
    $totalAddrCount = 0

    while ($true) {
        $key = "$curRecord,$curTrack"
        if ($visited.Contains($key)) { break }
        [void]$visited.Add($key)

        $o = Get-Offset -Record $curRecord -Track $curTrack
        if ($o + 256 -gt $Bytes.Length) { break }

        $backPointer = @([int]$Bytes[$o + 0x00], [int]$Bytes[$o + 0x01])
        $adrctr      = [int]$Bytes[$o + 0xFA] + ([int]$Bytes[$o + 0xFB] * 256)
        $bckzgr      = @([int]$Bytes[$o + 0xFC], [int]$Bytes[$o + 0xFD])
        $forzgr      = @([int]$Bytes[$o + 0xFE], [int]$Bytes[$o + 0xFF])

        $blockAddrs = New-Object System.Collections.Generic.List[object]
        $i = 0x02
        while ($i -le $adrctr -and $i -lt 0xFA) {
            $blockAddrs.Add(@([int]$Bytes[$o + $i], [int]$Bytes[$o + $i + 1]))
            $i += 2
        }

        $blocks.Add([PSCustomObject]@{
            Record          = $curRecord
            Track           = $curTrack
            Offset          = $o
            BackwardPointer = $backPointer
            Addresses       = $blockAddrs
            Adrctr          = $adrctr
            Bckzgr          = $bckzgr
            Forzgr          = $forzgr
        })

        $totalAddrCount += $blockAddrs.Count
        $isLast = ($forzgr[0] -eq 0xFF -and $forzgr[1] -eq 0xFF)
        if ($isLast -or $totalAddrCount -ge $MaxRecords) { break }
        $curRecord = $forzgr[0]
        $curTrack = $forzgr[1]
    }
    # Komma-Operator ist hier zwingend: ohne ihn "entpackt" PowerShell beim Return eine
    # Liste mit genau einem Element automatisch zu diesem einen Element (statt einer
    # 1-elementigen Liste).
    return ,$blocks
}

# ---- Alle Dateien verarbeiten ----
$fileResults = New-Object System.Collections.Generic.List[object]

foreach ($name in $dirEntries.Keys) {
    $entry = $dirEntries[$name]
    $desc = Read-Descriptor -Bytes $bytes -Record $entry.Record -Track $entry.Track
    if ($null -eq $desc) {
        Write-Warning "Deskriptor fuer '$name' liegt ausserhalb des Images - uebersprungen."
        continue
    }

    $pointerBlocks = @()
    if ($desc.RecordCount -gt 0) {
        # WICHTIG: Hier bewusst OHNE zusaetzliches @() - Read-PointerChain gibt dank des
        # Komma-Operators (",$blocks") bereits garantiert genau die Liste als EIN
        # Pipeline-Objekt zurueck. Ein zusaetzliches @() hier wuerde diese eine Liste
        # nochmal in ein 1-elementiges Array packen (die Liste selbst als einziges
        # Element) statt die einzelnen Zeigersektor-Bloecke zu erhalten.
        $pointerBlocks = Read-PointerChain -Bytes $bytes -Record $desc.FirstPointerSec[0] -Track $desc.FirstPointerSec[1] -MaxRecords $desc.RecordCount
    }

    # Flache Adressliste ueber alle Bloecke hinweg (fuer Extraktion / Fragmentierungs-
    # Check), auf RecordCount begrenzt - dieselbe Reihenfolge wie beim Zusammensetzen
    # der Datei.
    $dataAddrs = New-Object System.Collections.Generic.List[object]
    foreach ($blk in $pointerBlocks) {
        foreach ($a in $blk.Addresses) {
            if ($dataAddrs.Count -ge $desc.RecordCount) { break }
            $dataAddrs.Add($a)
        }
    }

    # Bekannter Randfall: bei einzelnen Dateien (u.a. oft "DIRECTORY" selbst, oder sehr
    # grosse Dateien) liefert die Zeigersektor-Kette (ADRCTR) weniger Adressen als der
    # Deskriptor-Feld RecordCount angibt. Das ist eine reale Inkonsistenz auf der
    # Diskette, kein Parserfehler. In diesem Fall wird die tatsaechlich gefundene
    # Adressanzahl verwendet (konservativ) und die Diskrepanz im JSON vermerkt.
    $countMismatch = ($dataAddrs.Count -ne $desc.RecordCount)
    $effectiveRecordCount = $dataAddrs.Count

    $totalSize = 0
    if ($effectiveRecordCount -gt 0) {
        $totalSize = (($effectiveRecordCount - 1) * $desc.RecordLength) + $desc.ByteCountLast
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
        Size            = $totalSize
        CreationDate    = $desc.CreationDate
        ModDate         = $desc.ModDate
        EntryPoint      = $desc.EntryPoint
        Segments        = $desc.Segments
        LowAddress      = $desc.LowAddress
        HighAddress     = $desc.HighAddress
        StackSize       = $desc.StackSize
        DataAddresses   = $dataAddrs
        PointerBlocks   = $pointerBlocks
        Fragmented      = $(
            $isFrag = $false
            for ($k = 1; $k -lt $dataAddrs.Count; $k++) {
                $prev = $dataAddrs[$k-1]
                $cur  = $dataAddrs[$k]
                $expectedNext = $prev[0] + 1
                if (-not ($cur[1] -eq $prev[1] -and $cur[0] -eq $expectedNext)) { $isFrag = $true; break }
            }
            $isFrag
        )
    })
}

$fileResults = $fileResults | Sort-Object Name

# ---- Diagnose: Falls die meisten Dateien 0 Records haben, stimmt vermutlich die
#      Geometrie oder Adressberechnung nicht - hier zeigen wir Rohdaten zum bekannten
#      "DIRECTORY"-Eintrag (dessen korrekte Werte gemeinsam mit dem Nutzer verifiziert
#      wurden), damit sich das gezielt vergleichen laesst. ----
$zeroCount = ($fileResults | Where-Object { $_.EffectiveRecordCount -eq 0 }).Count
if ($fileResults.Count -gt 0 -and $zeroCount -gt ($fileResults.Count * 0.5)) {
    Write-Host ""
    Write-Host "WARNUNG: $zeroCount von $($fileResults.Count) Dateien haben 0 Datenrekords." -ForegroundColor Red
    Write-Host "Das deutet auf ein Problem bei der Adressberechnung hin. Diagnosedaten zum" -ForegroundColor Red
    Write-Host "DIRECTORY-Eintrag (Sollwerte: Deskriptor bei Record=0,Spur=22 -> Offset 0x02c000;" -ForegroundColor Red
    Write-Host "Zeigersektor bei Record=2,Spur=22 -> Offset 0x02c200):" -ForegroundColor Red
    $dirCheck = $fileResults | Where-Object { $_.Name -eq 'DIRECTORY' } | Select-Object -First 1
    if ($dirCheck) {
        $descOff = Get-Offset -Record $dirCheck.DescriptorRecord -Track $dirCheck.DescriptorTrack
        Write-Host ("  DIRECTORY Deskriptor: Record={0} Spur={1} -> berechneter Offset=0x{2:x6}" -f `
            $dirCheck.DescriptorRecord, $dirCheck.DescriptorTrack, $descOff) -ForegroundColor Yellow
        Write-Host ("  RecordCount={0} RecordLength={1} ByteCountLast={2} EffectiveRecordCount={3}" -f `
            $dirCheck.RecordCount, $dirCheck.RecordLength, $dirCheck.ByteCountLast, $dirCheck.EffectiveRecordCount) -ForegroundColor Yellow
        Write-Host ("  Erwartet: Offset=0x02c000, RecordCount=7, RecordLength=256") -ForegroundColor Yellow
    } else {
        Write-Host "  Kein Eintrag namens 'DIRECTORY' im Directory gefunden!" -ForegroundColor Yellow
    }
    Write-Host ""
}

# ---- Anzeige ----
$fileResults | Format-Table -AutoSize @(
    @{Label='Name'; Expression={$_.Name}},
    @{Label='Typ'; Expression={$_.Type}},
    @{Label='Sec'; Expression={if($_.Secret){'*'}else{''}}},
    @{Label='Frag'; Expression={if($_.Fragmented){'*'}else{''}}},
    @{Label='Mism'; Expression={if($_.CountMismatch){'!'}else{''}}},
    @{Label='Recs'; Expression={$_.RecordCount}},
    @{Label='Groesse'; Expression={$_.Size}},
    @{Label='Erstellt'; Expression={$_.CreationDate}},
    @{Label='Geaendert'; Expression={$_.ModDate}}
)

# ---- JSON-Export ----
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

$jsonExport = $fileResults | ForEach-Object {
    $f = $_
    [PSCustomObject]@{
        name   = $f.Name
        secret = $f.Secret

        # ---- Deskriptor: flach, alle im Handbuch (Abschn. 5.2.3) dokumentierten Felder ----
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
            creation_date             = $f.CreationDate
            modification_date         = $f.ModDate
            first_pointer_sector_record = $f.FirstPointerSec[0]
            first_pointer_sector_track  = $f.FirstPointerSec[1]
            # Nur bei Typ P (Procedure) belegt (Abschn. 5.2.3), sonst leer/0:
            segments                  = @($f.Segments | ForEach-Object { [ordered]@{ index = $_.Index; start = $_.Start; length = $_.Length } })
            low_address               = $f.LowAddress
            high_address              = $f.HighAddress
            stack_size                = $f.StackSize
        }

        # ---- Zeigersektoren: jeder Block der Kette mit allen dokumentierten Feldern
        #      (Abschn. 5.2.4) ----
        pointer_records = @($f.PointerBlocks | ForEach-Object {
            [ordered]@{
                record                     = $_.Record
                track                      = $_.Track
                offset                     = $_.Offset
                backward_pointer_record    = $_.BackwardPointer[0]
                backward_pointer_track     = $_.BackwardPointer[1]
                addresses                  = @($_.Addresses | ForEach-Object { [ordered]@{ record = $_[0]; track = $_[1] } })
                adrctr                     = $_.Adrctr
                bckzgr_record              = $_.Bckzgr[0]
                bckzgr_track               = $_.Bckzgr[1]
                forzgr_record              = $_.Forzgr[0]
                forzgr_track               = $_.Forzgr[1]
            }
        })

        # ---- abgeleitete/zusammenfassende Werte ----
        size_bytes             = $f.Size
        effective_record_count = $f.EffectiveRecordCount
        count_mismatch         = $f.CountMismatch
        fragmented             = $f.Fragmented
    }
}

try {
    $jsonExport | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $JsonPath -Encoding UTF8 -ErrorAction Stop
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

# ---- Dateien schreiben ----
if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir | Out-Null
}
$OutputDirResolved = (Resolve-Path -LiteralPath $OutputDir).ProviderPath

$writeErrors = 0
foreach ($f in $fileResults) {
    $safeName = ($f.Name -replace '[\\/:*?"<>|]', '_')
    $destPath = Join-Path $OutputDirResolved $safeName
    try {
        $parts = New-Object System.Collections.Generic.List[byte[]]
        for ($i = 0; $i -lt $f.DataAddresses.Count; $i++) {
            $addr = $f.DataAddresses[$i]
            $o = Get-Offset -Record $addr[0] -Track $addr[1]
            $len = if ($i -eq $f.DataAddresses.Count - 1) { $f.ByteCountLast } else { $f.RecordLength }
            if ($len -eq 0) { $len = $f.RecordLength }
            if ($o + $len -gt $bytes.Length) { $len = [math]::Max(0, $bytes.Length - $o) }
            $slice = New-Object byte[] $len
            [Array]::Copy($bytes, $o, $slice, 0, $len)
            $parts.Add($slice)
        }
        # Teile korrekt aneinanderhaengen:
        $totalLen = ($parts | ForEach-Object { $_.Length } | Measure-Object -Sum).Sum
        $combined = New-Object byte[] $totalLen
        $pos = 0
        foreach ($p in $parts) {
            [Array]::Copy($p, 0, $combined, $pos, $p.Length)
            $pos += $p.Length
        }
        [System.IO.File]::WriteAllBytes($destPath, $combined)
    } catch {
        Write-Warning "Fehler bei '$($f.Name)': $_"
        $writeErrors++
    }
}

Write-Host ""
Write-Host "Fertig: $($fileResults.Count - $writeErrors) von $($fileResults.Count) Dateien nach '$OutputDirResolved' geschrieben." -ForegroundColor Green
if ($writeErrors -gt 0) {
    Write-Host "$writeErrors Datei(en) mit Fehler." -ForegroundColor Red
}
$fragCount = ($fileResults | Where-Object { $_.Fragmented }).Count
Write-Host "$fragCount Datei(en) waren fragmentiert (nicht-sequentielle Datenrekords) - diese wurden korrekt ueber die Zeigersektor-Kette zusammengesetzt." -ForegroundColor DarkCyan
