<#
.SYNOPSIS
    Sektor-Explorer fuer Robotron UDOS/NDOS-Diskettenimages (P8000).

.BESCHREIBUNG
    Zeigt einzelne Sektoren eines Disketten-Rohimages (.img) als Hexdump + ASCII an,
    adressierbar per Byte-Offset oder per (Record,Spur). Zusaetzlich: gezieltes
    Decodieren eines Deskriptors oder Zeigersektors in Klartext (nuetzlich um z.B.
    einen von Extract-UDOS.ps1 als "corrupt" gemeldeten Eintrag manuell zu pruefen),
    Volltextsuche nach Byte-Mustern/Text, und eine Uebersicht ueber leere (0xE5- oder
    0xFF-gefuellte) Bereiche.

    GEOMETRIE (laut UDOS-Systemhandbuch, Abschn. 5, und UDOS.TEXT):
    80 Spuren x 32 Sektoren x 256 Byte = 655.360 Byte.
        Offset(Record, Spur) = Spur * 8192 + Record * 256
        Record 0-31, Spur 0-79.

.PARAMETER Path
    Pfad zur .img-Datei.

.PARAMETER Record / Track
    Adressierung per (Record,Spur) - zeigt den betreffenden 256-Byte-Sektor.

.PARAMETER Offset
    Direkter Byte-Offset ins Image (Alternative zu -Record/-Track).

.PARAMETER Length
    Anzahl anzuzeigender Bytes bei -Record/-Track oder -Offset (Default: 256).

.PARAMETER DecodeDescriptor
    Zeigt den Sektor bei -Record/-Track als DESKRIPTOR decodiert an (Abschn. 5.2.3):
    Zeiger, Typ, Datumsfelder, Record-Anzahl/-Laenge usw.

.PARAMETER DecodePointerBlock
    Zeigt den Sektor bei -Record/-Track als ZEIGERSEKTOR decodiert an (Abschn. 5.2.4):
    Rueckwaertszeiger, Adressliste, ADRCTR, BCKZGR, FORZGR.

.PARAMETER DecodeAllocationMap
    Zeigt den Diskettenbelegungsplan (Spur 23, Sektor 0-1) decodiert an: Diskettenname,
    gespeicherte Zaehler, gezaehlte Bits und die Belegung je Spur (1 = belegt, Zeichen n =
    Sektor n). Mit -Record/-Track nicht noetig - die Lage ist fest.

.PARAMETER FindPattern
    Sucht einen Hex-String (z.B. "4A5B") im gesamten Image, listet alle Fundstellen
    inkl. (Record,Spur).

.PARAMETER FindText
    Sucht ASCII-Text (z.B. "DELETE") im gesamten Image.

.PARAMETER ShowEmptyRanges
    Listet zusammenhaengende 0xE5- oder 0xFF-gefuellte (vermutlich freie/geloeschte)
    Sektorbereiche auf.

.BEISPIELE
    # Sektor bei Record=0, Spur=22 anzeigen (rohe Bytes):
    .\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22

    # Belegungsplan anzeigen:
    .\Sektor-Explorer.ps1 -Path .\Image.img -DecodeAllocationMap

    # Denselben Sektor als Deskriptor decodieren:
    .\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22 -DecodeDescriptor

    # Einen als "corrupt" gemeldeten Deskriptor pruefen (Record/Spur aus der
    # metadata.json von Extract-UDOS.ps1 -> descriptor.record/track):
    .\Sektor-Explorer.ps1 -Path .\Image.img -Record 5 -Track 12 -DecodeDescriptor

    # Nach Text suchen:
    .\Sektor-Explorer.ps1 -Path .\Image.img -FindText "DELETE"

    # Freie/leere Bereiche auflisten:
    .\Sektor-Explorer.ps1 -Path .\Image.img -ShowEmptyRanges
#>

[CmdletBinding(DefaultParameterSetName = 'ByRecordTrack')]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [Parameter(ParameterSetName = 'ByRecordTrack')]
    [Parameter(ParameterSetName = 'DecodeDescriptor')]
    [Parameter(ParameterSetName = 'DecodePointerBlock')]
    [int]$Record,

    [Parameter(ParameterSetName = 'ByRecordTrack')]
    [Parameter(ParameterSetName = 'DecodeDescriptor')]
    [Parameter(ParameterSetName = 'DecodePointerBlock')]
    [int]$Track,

    [Parameter(ParameterSetName = 'ByOffset')]
    [int64]$Offset,

    [Parameter(ParameterSetName = 'ByRecordTrack')]
    [Parameter(ParameterSetName = 'ByOffset')]
    [int]$Length = 256,

    [Parameter(ParameterSetName = 'DecodeDescriptor')]
    [switch]$DecodeDescriptor,

    [Parameter(ParameterSetName = 'DecodePointerBlock')]
    [switch]$DecodePointerBlock,

    [Parameter(ParameterSetName = 'DecodeAllocationMap')]
    [switch]$DecodeAllocationMap,

    [Parameter(ParameterSetName = 'FindPattern')]
    [string]$FindPattern,

    [Parameter(ParameterSetName = 'FindText')]
    [string]$FindText,

    [Parameter(ParameterSetName = 'ShowEmptyRanges')]
    [switch]$ShowEmptyRanges
)

# ---- Diskettengeometrie (siehe Dokumentation) ----
$SectorSize      = 256
$SectorsPerTrack = 32
$TrackBytes      = $SectorsPerTrack * $SectorSize   # 8192
# ------------------------------------------------------------------

if (-not (Test-Path -LiteralPath $Path)) {
    Write-Error "Datei nicht gefunden: $Path"
    return
}

# .NET-Arbeitsverzeichnis mit dem von PowerShell synchronisieren - vermeidet, dass
# relative Pfade an einem unerwarteten Ort gesucht/geschrieben werden.
[System.IO.Directory]::SetCurrentDirectory($PWD.ProviderPath)

$ResolvedPath = (Resolve-Path -LiteralPath $Path).ProviderPath
$bytes = [System.IO.File]::ReadAllBytes($ResolvedPath)
$totalSectors = [math]::Floor($bytes.Length / $SectorSize)

Write-Host "Image: $ResolvedPath" -ForegroundColor Cyan
Write-Host ("Groesse: {0} Byte ({1} Sektoren a {2} Byte)" -f $bytes.Length, $totalSectors, $SectorSize) -ForegroundColor Cyan
Write-Host ("Geometrie: 80 Spuren x {0} Sektoren/Spur x {1} Byte" -f $SectorsPerTrack, $SectorSize) -ForegroundColor DarkGray
Write-Host ""

function Get-Offset {
    param([int]$Record, [int]$Track)
    return ($Track * $TrackBytes) + ($Record * $SectorSize)
}

function Get-RecordTrack {
    param([int64]$ByteOffset)
    $track = [math]::Floor($ByteOffset / $TrackBytes)
    $record = [math]::Floor(($ByteOffset % $TrackBytes) / $SectorSize)
    [PSCustomObject]@{ Record = $record; Track = $track }
}

function Show-Hexdump {
    param([byte[]]$Data, [int64]$BaseOffset, [int]$Len, [int]$Width = 16)
    $end = [math]::Min($BaseOffset + $Len, $Data.Length)
    for ($i = $BaseOffset; $i -lt $end; $i += $Width) {
        $chunkEnd = [math]::Min($i + $Width, $end)
        $chunk = $Data[$i..($chunkEnd - 1)]
        $hexParts = foreach ($b in $chunk) { "{0:x2}" -f $b }
        $hexLine = ($hexParts -join ' ').PadRight($Width * 3 - 1)
        $asciiLine = -join ($chunk | ForEach-Object { if ($_ -ge 32 -and $_ -le 126) { [char]$_ } else { '.' } })
        "{0:x6}  {1}  {2}" -f $i, $hexLine, $asciiLine
    }
}

switch ($PSCmdlet.ParameterSetName) {

    'ByRecordTrack' {
        $off = Get-Offset -Record $Record -Track $Track
        Write-Host ("Record {0}, Spur {1}  ->  Offset 0x{2:x6}" -f $Record, $Track, $off) -ForegroundColor Yellow
        Show-Hexdump -Data $bytes -BaseOffset $off -Len $Length
    }

    'ByOffset' {
        $rt = Get-RecordTrack -ByteOffset $Offset
        Write-Host ("Offset 0x{0:x6}  ->  Record {1}, Spur {2}" -f $Offset, $rt.Record, $rt.Track) -ForegroundColor Yellow
        Show-Hexdump -Data $bytes -BaseOffset $Offset -Len $Length
    }

    'DecodeDescriptor' {
        $off = Get-Offset -Record $Record -Track $Track
        if ($off + 256 -gt $bytes.Length) { Write-Error "Ausserhalb des Images."; return }
        $d = New-Object byte[] 256
        [Array]::Copy($bytes, $off, $d, 0, 256)

        $typeSub = [int]$d[0x0C]
        $type = '?'
        if     ($typeSub -band 0x80) { $type = 'P (Procedure)' }
        elseif ($typeSub -band 0x40) { $type = 'D (Directory)' }
        elseif ($typeSub -band 0x20) { $type = 'A (Ascii)' }
        elseif ($typeSub -band 0x10) { $type = 'B (Binary)' }

        $props = [int]$d[0x13]
        $propList = @()
        if ($props -band 0x80) { $propList += 'W' }
        if ($props -band 0x40) { $propList += 'E' }
        if ($props -band 0x20) { $propList += 'L' }
        if ($props -band 0x10) { $propList += 'S' }
        if ($props -band 0x08) { $propList += 'R' }
        if ($props -band 0x04) { $propList += 'F' }

        $recCount = [int]$d[0x0D] + ([int]$d[0x0E] * 256)
        $recLen   = [int]$d[0x0F] + ([int]$d[0x10] * 256)
        $maxPossible = [math]::Ceiling($bytes.Length / 256.0)
        $plausible = ($recCount -le $maxPossible -and $recLen -gt 0 -and $recLen -le 4096)

        Write-Host ("=== Deskriptor bei Record={0}, Spur={1} (Offset 0x{2:x6}) ===" -f $Record, $Track, $off) -ForegroundColor Yellow
        Write-Host ("Plausibel: {0}" -f $(if ($plausible) { 'JA' } else { 'NEIN - vermutlich beschaedigter/geloeschter Eintrag' })) -ForegroundColor $(if ($plausible) { 'Green' } else { 'Red' })
        Write-Host ("Rueckzeiger Directory     : Record={0} Spur={1}" -f $d[0x06], $d[0x07])
        Write-Host ("Erster Datenrekord        : Record={0} Spur={1}" -f $d[0x08], $d[0x09])
        Write-Host ("Letzter Datenrekord       : Record={0} Spur={1}" -f $d[0x0A], $d[0x0B])
        Write-Host ("Typ / Subtyp              : {0} / {1}" -f $type, ($typeSub -band 0x0F))
        Write-Host ("Record Count              : {0}" -f $recCount)
        Write-Host ("Record Laenge             : {0}" -f $recLen)
        Write-Host ("Block Laenge              : {0}" -f ([int]$d[0x11] + ([int]$d[0x12] * 256)))
        Write-Host ("Eigenschaften             : {0}" -f ($propList -join ''))
        Write-Host ("Entry Point (nur Typ P)   : 0x{0:x4}" -f ([int]$d[0x14] + ([int]$d[0x15] * 256)))
        Write-Host ("Byteanzahl letzter Rekord : {0}" -f ([int]$d[0x16] + ([int]$d[0x17] * 256)))
        $creationDate = -join ($d[0x18..0x1D] | ForEach-Object { [char][int]$_ })
        $modDate      = -join ($d[0x20..0x25] | ForEach-Object { [char][int]$_ })
        Write-Host ("Erstellungsdatum (JJMMTT) : {0}" -f $creationDate)
        Write-Host ("Aenderungsdatum (JJMMTT)  : {0}" -f $modDate)
        Write-Host ("Erster Zeigersektor       : Record={0} Spur={1}" -f $d[0x80], $d[0x81])
        Write-Host ""
        Write-Host "Rohbytes:" -ForegroundColor DarkGray
        Show-Hexdump -Data $d -BaseOffset 0 -Len 256
    }

    'DecodePointerBlock' {
        $off = Get-Offset -Record $Record -Track $Track
        if ($off + 256 -gt $bytes.Length) { Write-Error "Ausserhalb des Images."; return }
        $d = New-Object byte[] 256
        [Array]::Copy($bytes, $off, $d, 0, 256)

        $adrctr = [int]$d[0xFA] + ([int]$d[0xFB] * 256)
        # UDOS.TEXT 3.2.3: 00H-F9H sind 125 Adress-Slots. Im ERSTEN Zeigersektor einer Datei
        # steht in Slot 0 die Adresse des Deskriptors (dann ist Byte 00/01 gleich BCKZGR);
        # in Folgebloecken beginnen die Datenadressen schon bei 00H.
        $isFirstBlock = ($d[0x00] -eq $d[0xFC] -and $d[0x01] -eq $d[0xFD])
        $start = 0
        if ($isFirstBlock) { $start = 2 }
        Write-Host ("=== Zeigersektor bei Record={0}, Spur={1} (Offset 0x{2:x6}) ===" -f $Record, $Track, $off) -ForegroundColor Yellow
        if ($isFirstBlock) {
            Write-Host ("Block-Art         : ERSTER Block (Slot 0 = Deskriptor-Adresse: Record={0} Spur={1})" -f $d[0x00], $d[0x01])
        } else {
            Write-Host "Block-Art         : FOLGEBLOCK (Datenadressen beginnen bei Byte 00H)"
        }
        Write-Host ("ADRCTR (letzter gueltiger Eintrag bei Byte-Offset): 0x{0:x2} ({1})" -f $adrctr, $adrctr)
        Write-Host ("BCKZGR            : Record={0} Spur={1}" -f $d[0xFC], $d[0xFD])
        $forRec = $d[0xFE]; $forTrk = $d[0xFF]
        $forInfo = if ($forRec -eq 0xFF -and $forTrk -eq 0xFF) { "ENDE DER KETTE" } else { "Record=$forRec Spur=$forTrk" }
        Write-Host ("FORZGR            : {0}" -f $forInfo)
        Write-Host ""
        Write-Host "Adressliste:" -ForegroundColor DarkGray
        $i = $start
        $n = 0
        while ($i -le $adrctr -and $i -lt 0xFA) {
            Write-Host ("  [{0,3}] Record={1,2} Spur={2,2}" -f $n, $d[$i], $d[$i+1])
            $i += 2
            $n++
        }
        Write-Host ""
        Write-Host "Rohbytes:" -ForegroundColor DarkGray
        Show-Hexdump -Data $d -BaseOffset 0 -Len 256
    }

    'DecodeAllocationMap' {
        $mapOff = Get-Offset -Record 0 -Track 23
        if ($mapOff + 0x180 -gt $bytes.Length) { Write-Error "Belegungsplan liegt ausserhalb des Images."; return }
        $m = New-Object byte[] 0x180
        [Array]::Copy($bytes, $mapOff, $m, 0, 0x180)

        $nameSb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt 0x18; $i++) {
            $c = [int]$m[$i]
            if ($c -eq 0x0D -or $c -eq 0x00) { break }
            if ($c -ge 32 -and $c -le 126) { [void]$nameSb.Append([char]$c) } else { [void]$nameSb.Append('.') }
        }
        $storedUsed = [int]$m[0x177] + ([int]$m[0x178] * 256)
        $storedFree = [int]$m[0x17C] + ([int]$m[0x17D] * 256)
        $masks = @(0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01)

        $fillVals = @{}
        for ($i = 0x158; $i -le 0x176; $i++) { $fillVals[[string][int]$m[$i]] = 1 }
        $fillList = (($fillVals.Keys | Sort-Object { [int]$_ } | ForEach-Object { '{0:X2}' -f [int]$_ }) -join ' ')
        $fillProfile = ''
        if ($fillVals.Count -eq 1) {
            $fb = [int]$m[0x158]
            if ($fb -eq 0x00) { $fillProfile = ' (PC1715)' }
            elseif ($fb -eq 0x77) { $fillProfile = ' (P8000)' }
            elseif ($fb -eq 0xFF) { $fillProfile = ' (A5120 / UDOS 5.0)' }
        }

        Write-Host ("=== Belegungsplan (Spur 23, Sektor 0-1, Offset 0x{0:x6}, 180H Byte) ===" -f $mapOff) -ForegroundColor Yellow
        Write-Host ""
        Write-Host "--- Kopf und Zaehler ---" -ForegroundColor Cyan
        Write-Host ("000H-017H Diskettenname   : '{0}'" -f $nameSb.ToString().TrimEnd())
        Write-Host ("          roh             : {0}" -f ((($m[0..0x17]) | ForEach-Object { '{0:X2}' -f $_ }) -join ' '))
        Write-Host ("158H-176H Fuellbyte(s)    : {0}{1}" -f $fillList, $fillProfile)
        Write-Host ("177H/178H belegt (Plan)   : {0}" -f $storedUsed)
        $b179 = [int]$m[0x179]; $b17A = [int]$m[0x17A]; $b17B = [int]$m[0x17B]
        $c179 = if ($b179 -eq 0x00) { 'ok' } else { 'ungueltig, erwartet 00H' }
        $c17A = if ($b17A -eq 0x20 -or $b17A -eq 0x10) { 'ok' } else { 'ungueltig, erwartet 20H oder 10H' }
        $c17B = if ($b17B -eq 0x50 -or $b17B -eq 0x28) { 'ok' } else { 'ungueltig, erwartet 50H oder 28H' }
        Write-Host ("179H      unbenutzt       : {0:X2}H ({1})" -f $b179, $c179)
        Write-Host ("17AH      Sektoren/Spur   : {0:X2}H = {0} ({1})" -f $b17A, $c17A)
        Write-Host ("17BH      Format. Spuren  : {0:X2}H = {0} ({1})" -f $b17B, $c17B)
        Write-Host ("17CH/17DH frei (Plan)     : {0}" -f $storedFree)
        Write-Host ("17EH/17FH roh             : {0}" -f ((($m[0x17E..0x17F]) | ForEach-Object { '{0:X2}' -f $_ }) -join ' '))
        Write-Host ("Summe belegt + frei       : {0} Sektoren = {1} Spuren" -f ($storedUsed + $storedFree), (($storedUsed + $storedFree) / 32))
        Write-Host ""
        Write-Host "--- Belegung je Spur (018H-157H, 4 Byte je Spur, MSB zuerst, 1 = belegt) ---" -ForegroundColor Cyan
        Write-Host "Spur Bytes        belegt frei  Sektoren 0..31                    Freie Sektoren" -ForegroundColor DarkGray
        $usedAll = 0
        $usedFirst77 = 0
        for ($t = 0; $t -lt 80; $t++) {
            $sb = New-Object System.Text.StringBuilder
            $cnt = 0
            $freeNums = New-Object System.Collections.Generic.List[int]
            $hexParts = New-Object System.Collections.Generic.List[string]
            for ($k = 0; $k -lt 4; $k++) {
                $b = [int]$m[0x18 + ($t * 4) + $k]
                [void]$hexParts.Add(('{0:X2}' -f $b))
                for ($bit = 0; $bit -lt 8; $bit++) {
                    if (($b -band $masks[$bit]) -ne 0) { [void]$sb.Append('1'); $cnt++ }
                    else { [void]$sb.Append('0'); [void]$freeNums.Add(($k * 8) + $bit) }
                }
            }
            $usedAll += $cnt
            if ($t -lt 77) { $usedFirst77 += $cnt }
            # freie Sektoren als Bereiche
            $ranges = New-Object System.Collections.Generic.List[string]
            $ri = 0
            while ($ri -lt $freeNums.Count) {
                $rs = $freeNums[$ri]
                $re = $rs
                while (($ri + 1) -lt $freeNums.Count -and $freeNums[$ri + 1] -eq ($re + 1)) { $ri++; $re = $freeNums[$ri] }
                if ($re -gt $rs) { [void]$ranges.Add(('{0}-{1}' -f $rs, $re)) } else { [void]$ranges.Add(('{0}' -f $rs)) }
                $ri++
            }
            $freeText = if ($ranges.Count -eq 0) { '-' } elseif ($ranges.Count -eq 1 -and $freeNums.Count -eq 32) { 'alle' } else { $ranges -join ',' }
            Write-Host ("{0,3}  {1}  {2,6} {3,4}  {4}  {5}" -f $t, ($hexParts -join ' '), $cnt, (32 - $cnt), $sb.ToString(), $freeText)
        }
        Write-Host ""
        Write-Host "--- Auswertung ---" -ForegroundColor Cyan
        Write-Host ("Bits belegt ueber Spur 0-76 (77 Spuren) : {0} belegt, {1} frei" -f $usedFirst77, ((77 * 32) - $usedFirst77))
        Write-Host ("Bits belegt ueber Spur 0-79 (80 Spuren) : {0} belegt, {1} frei" -f $usedAll, ((80 * 32) - $usedAll))
        if ($storedUsed -eq $usedFirst77) { Write-Host "Zaehler 'belegt' passt zu Spur 0-76 (P8000-Format)." -ForegroundColor Green }
        elseif ($storedUsed -eq $usedAll) { Write-Host "Zaehler 'belegt' passt zu Spur 0-79." -ForegroundColor Green }
        else { Write-Host "Zaehler 'belegt' passt weder zu 77 noch zu 80 Spuren." -ForegroundColor Red }
    }

    'FindPattern' {
        $hexClean = $FindPattern -replace '[^0-9A-Fa-f]', ''
        if ($hexClean.Length % 2 -ne 0) { Write-Error "Hex-Muster muss eine gerade Anzahl Hex-Ziffern haben."; return }
        $pattern = for ($i = 0; $i -lt $hexClean.Length; $i += 2) { [Convert]::ToByte($hexClean.Substring($i, 2), 16) }
        Write-Host "Suche Muster: $($pattern -join ' ') ($($pattern.Count) Byte)" -ForegroundColor Cyan

        $hits = New-Object System.Collections.Generic.List[int64]
        $plen = $pattern.Count
        for ($i = 0; $i -le $bytes.Length - $plen; $i++) {
            $match = $true
            for ($j = 0; $j -lt $plen; $j++) { if ($bytes[$i + $j] -ne $pattern[$j]) { $match = $false; break } }
            if ($match) { $hits.Add($i) }
        }
        Write-Host "Treffer: $($hits.Count)" -ForegroundColor Green
        foreach ($h in $hits) {
            $rt = Get-RecordTrack -ByteOffset $h
            Write-Host ("  Offset 0x{0:x6}  Record={1} Spur={2}" -f $h, $rt.Record, $rt.Track)
        }
    }

    'FindText' {
        $needle = [System.Text.Encoding]::ASCII.GetBytes($FindText)
        Write-Host "Suche Text: '$FindText'" -ForegroundColor Cyan
        $hits = New-Object System.Collections.Generic.List[int64]
        $plen = $needle.Length
        for ($i = 0; $i -le $bytes.Length - $plen; $i++) {
            $match = $true
            for ($j = 0; $j -lt $plen; $j++) { if ($bytes[$i + $j] -ne $needle[$j]) { $match = $false; break } }
            if ($match) { $hits.Add($i) }
        }
        Write-Host "Treffer: $($hits.Count)" -ForegroundColor Green
        foreach ($h in $hits) {
            $rt = Get-RecordTrack -ByteOffset $h
            Write-Host ("  Offset 0x{0:x6}  Record={1} Spur={2}" -f $h, $rt.Record, $rt.Track)
        }
    }

    'ShowEmptyRanges' {
        Write-Host "Suche zusammenhaengende 0xE5- oder 0xFF-gefuellte (vermutlich freie/geloeschte) Sektoren..." -ForegroundColor Cyan
        $emptySectors = New-Object System.Collections.Generic.List[int]
        for ($s = 0; $s -lt $totalSectors; $s++) {
            $base = $s * $SectorSize
            $countE5 = 0; $countFF = 0
            for ($k = 0; $k -lt $SectorSize; $k++) {
                if ($bytes[$base + $k] -eq 0xE5) { $countE5++ }
                if ($bytes[$base + $k] -eq 0xFF) { $countFF++ }
            }
            if ($countE5 -gt ($SectorSize - 16) -or $countFF -gt ($SectorSize - 16)) { $emptySectors.Add($s) }
        }
        if ($emptySectors.Count -eq 0) { Write-Host "Keine leeren Sektoren gefunden." -ForegroundColor Yellow; return }

        $rangeStart = $emptySectors[0]; $prev = $emptySectors[0]
        for ($idx = 1; $idx -lt $emptySectors.Count; $idx++) {
            $cur = $emptySectors[$idx]
            if ($cur -ne $prev + 1) {
                $rtStart = Get-RecordTrack -ByteOffset ($rangeStart * $SectorSize)
                $rtEnd = Get-RecordTrack -ByteOffset ($prev * $SectorSize)
                Write-Host ("  Sektor {0}-{1}  (Spur {2}/Rec{3}  bis  Spur {4}/Rec{5})" -f `
                    $rangeStart, $prev, $rtStart.Track, $rtStart.Record, $rtEnd.Track, $rtEnd.Record)
                $rangeStart = $cur
            }
            $prev = $cur
        }
        $rtStart = Get-RecordTrack -ByteOffset ($rangeStart * $SectorSize)
        $rtEnd = Get-RecordTrack -ByteOffset ($prev * $SectorSize)
        Write-Host ("  Sektor {0}-{1}  (Spur {2}/Rec{3}  bis  Spur {4}/Rec{5})" -f `
            $rangeStart, $prev, $rtStart.Track, $rtStart.Record, $rtEnd.Track, $rtEnd.Record)
    }
}
