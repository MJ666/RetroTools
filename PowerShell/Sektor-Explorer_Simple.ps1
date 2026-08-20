<#
.SYNOPSIS
    Sektor-Explorer fuer Robotron NDOS/UDOS Diskettenimages (und aehnliche Rohformate).

.BESCHREIBUNG
    Zeigt einzelne Sektoren eines Disketten-Rohimages (.img) als Hexdump + ASCII an.
    Adressierung wahlweise per Byte-Offset oder per Spur/Sektor/Seite (CHS-Angabe),
    passend zur ermittelten Geometrie: 2 Seiten x 80 Spuren x 16 Sektoren x 256 Byte
    = 655.360 Byte. Diese Werte lassen sich unten anpassen, falls sich bei einem
    anderen Image eine andere Geometrie herausstellt.

    Zusaetzlich: Suche nach Byte-Mustern im gesamten Image (z.B. um Directory-
    Kandidaten oder bekannte Dateinamen/Datums-Strings zu finden) und eine
    Uebersicht ueber "leere" (0xE5-gefuellte) Bereiche.

.PARAMETER Path
    Pfad zur .img-Datei.

.PARAMETER Sector
    Absolute Sektornummer (0-basiert), alternativ zu -Track/-Side/-SectorInTrack.

.PARAMETER Track
    Spurnummer (0-basiert). Wird zusammen mit -Side und -SectorInTrack verwendet.

.PARAMETER Side
    Seite (0 oder 1).

.PARAMETER SectorInTrack
    Sektor innerhalb der Spur (0-basiert, je nach System evtl. 1-basiert -
    im Zweifel beide Varianten ausprobieren).

.PARAMETER Offset
    Direkter Byte-Offset ins Image (Alternative zu Sektor-Angaben).

.PARAMETER Length
    Anzahl anzuzeigender Bytes (Default: 256, also ein Sektor).

.PARAMETER FindPattern
    Sucht einen Hex-String (z.B. "0F16" oder "E5E5") im gesamten Image und
    listet alle Fundstellen mit Sektornummer.

.PARAMETER FindText
    Sucht einen ASCII-Text (z.B. "DELETE") im gesamten Image.

.PARAMETER ShowEmptyRanges
    Listet zusammenhaengende Bloecke von 0xE5-gefuellten (typischerweise freien)
    Sektoren auf.

.BEISPIELE
    # Sektor 9 anzeigen
    .\Sektor-Explorer.ps1 -Path .\TestImage.img -Sector 9

    # Spur 40, Seite 0, Sektor 0 anzeigen, 512 Byte
    .\Sektor-Explorer.ps1 -Path .\TestImage.img -Track 40 -Side 0 -SectorInTrack 0 -Length 512

    # Nach Hex-Muster suchen
    .\Sektor-Explorer.ps1 -Path .\TestImage.img -FindPattern "000000000F16"

    # Nach Text suchen
    .\Sektor-Explorer.ps1 -Path .\TestImage.img -FindText "DELETE"

    # Freie/leere Bereiche auflisten
    .\Sektor-Explorer.ps1 -Path .\TestImage.img -ShowEmptyRanges
#>

[CmdletBinding(DefaultParameterSetName = 'BySector')]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [Parameter(ParameterSetName = 'BySector')]
    [int]$Sector,

    [Parameter(ParameterSetName = 'ByCHS')]
    [int]$Track,

    [Parameter(ParameterSetName = 'ByCHS')]
    [int]$Side = 0,

    [Parameter(ParameterSetName = 'ByCHS')]
    [int]$SectorInTrack = 0,

    [Parameter(ParameterSetName = 'ByOffset')]
    [int64]$Offset,

    [int]$Length = 256,

    [Parameter(ParameterSetName = 'FindPattern')]
    [string]$FindPattern,

    [Parameter(ParameterSetName = 'FindText')]
    [string]$FindText,

    [Parameter(ParameterSetName = 'ShowEmptyRanges')]
    [switch]$ShowEmptyRanges
)

# ---- Diskettengeometrie (bei Bedarf anpassen) ----
$SectorSize   = 256
$SectorsPerTrack = 32
$Tracks       = 80
$Sides        = 1
$TrackBytes   = $SectorsPerTrack * $SectorSize
$SideBytes    = $Tracks * $TrackBytes
# ---------------------------------------------------

if (-not (Test-Path -LiteralPath $Path)) {
    Write-Error "Datei nicht gefunden: $Path"
    return
}

# Wichtig: .NET-Methoden wie [System.IO.File]::ReadAllBytes() nutzen NICHT das
# PowerShell-Arbeitsverzeichnis (Get-Location), sondern das Prozess-Arbeitsverzeichnis.
# Bei relativen Pfaden (z.B. ".\TestImage.img") kann das zu "Datei nicht gefunden"
# fuehren, obwohl Test-Path sie findet. Deshalb hier immer in einen absoluten Pfad
# aufloesen:
$ResolvedPath = (Resolve-Path -LiteralPath $Path).ProviderPath

$bytes = [System.IO.File]::ReadAllBytes($ResolvedPath)
$totalSectors = [math]::Floor($bytes.Length / $SectorSize)

Write-Host "Image: $ResolvedPath" -ForegroundColor Cyan
Write-Host ("Groesse: {0} Byte ({1} Sektoren a {2} Byte)" -f $bytes.Length, $totalSectors, $SectorSize) -ForegroundColor Cyan
Write-Host ("Angenommene Geometrie: {0} Seiten x {1} Spuren x {2} Sektoren/Spur" -f $Sides, $Tracks, $SectorsPerTrack) -ForegroundColor DarkGray
Write-Host ""

function Show-Hexdump {
    param(
        [byte[]]$Data,
        [int64]$BaseOffset,
        [int]$Len,
        [int]$Width = 16
    )
    $end = [math]::Min($BaseOffset + $Len, $Data.Length)
    for ($i = $BaseOffset; $i -lt $end; $i += $Width) {
        $chunkEnd = [math]::Min($i + $Width, $end)
        $chunk = $Data[$i..($chunkEnd - 1)]

        $hexParts = foreach ($b in $chunk) { "{0:x2}" -f $b }
        $hexLine = ($hexParts -join ' ').PadRight($Width * 3 - 1)

        $asciiLine = -join ($chunk | ForEach-Object {
            if ($_ -ge 32 -and $_ -le 126) { [char]$_ } else { '.' }
        })

        "{0:x6}  {1}  {2}" -f $i, $hexLine, $asciiLine
    }
}

function Get-SectorInfo {
    param([int64]$ByteOffset)
    $sectorNum = [math]::Floor($ByteOffset / $SectorSize)
    $side = [math]::Floor($ByteOffset / $SideBytes)
    $offsetInSide = $ByteOffset % $SideBytes
    $trackNum = [math]::Floor($offsetInSide / $TrackBytes)
    $offsetInTrack = $offsetInSide % $TrackBytes
    $sectorInTrackNum = [math]::Floor($offsetInTrack / $SectorSize)
    [PSCustomObject]@{
        Sektor        = $sectorNum
        Seite         = $side
        Spur          = $trackNum
        SektorInSpur  = $sectorInTrackNum
        ByteOffset    = $ByteOffset
    }
}

switch ($PSCmdlet.ParameterSetName) {

    'BySector' {
        $off = [int64]$Sector * $SectorSize
        $info = Get-SectorInfo -ByteOffset $off
        Write-Host ("Sektor {0}  ->  Seite {1}, Spur {2}, SektorInSpur {3}, Offset 0x{4:x6}" -f `
            $info.Sektor, $info.Seite, $info.Spur, $info.SektorInSpur, $info.ByteOffset) -ForegroundColor Yellow
        Show-Hexdump -Data $bytes -BaseOffset $off -Len $Length
    }

    'ByCHS' {
        $off = ($Side * $SideBytes) + ($Track * $TrackBytes) + ($SectorInTrack * $SectorSize)
        $info = Get-SectorInfo -ByteOffset $off
        Write-Host ("Seite {0}, Spur {1}, SektorInSpur {2}  ->  Sektor {3}, Offset 0x{4:x6}" -f `
            $Side, $Track, $SectorInTrack, $info.Sektor, $off) -ForegroundColor Yellow
        Show-Hexdump -Data $bytes -BaseOffset $off -Len $Length
    }

    'ByOffset' {
        $info = Get-SectorInfo -ByteOffset $Offset
        Write-Host ("Offset 0x{0:x6}  ->  Sektor {1}, Seite {2}, Spur {3}, SektorInSpur {4}" -f `
            $Offset, $info.Sektor, $info.Seite, $info.Spur, $info.SektorInSpur) -ForegroundColor Yellow
        Show-Hexdump -Data $bytes -BaseOffset $Offset -Len $Length
    }

    'FindPattern' {
        $hexClean = $FindPattern -replace '[^0-9A-Fa-f]', ''
        if ($hexClean.Length % 2 -ne 0) {
            Write-Error "Hex-Muster muss eine gerade Anzahl Hex-Ziffern haben."
            return
        }
        $pattern = for ($i = 0; $i -lt $hexClean.Length; $i += 2) {
            [Convert]::ToByte($hexClean.Substring($i, 2), 16)
        }
        Write-Host "Suche Muster: $($pattern -join ' ') ($($pattern.Count) Byte)" -ForegroundColor Cyan

        $hits = New-Object System.Collections.Generic.List[int64]
        $plen = $pattern.Count
        for ($i = 0; $i -le $bytes.Length - $plen; $i++) {
            $match = $true
            for ($j = 0; $j -lt $plen; $j++) {
                if ($bytes[$i + $j] -ne $pattern[$j]) { $match = $false; break }
            }
            if ($match) { $hits.Add($i) }
        }

        Write-Host "Treffer: $($hits.Count)" -ForegroundColor Green
        foreach ($h in $hits) {
            $info = Get-SectorInfo -ByteOffset $h
            Write-Host ("  Offset 0x{0:x6}  Sektor {1}  (Seite {2}, Spur {3}, SektorInSpur {4})" -f `
                $h, $info.Sektor, $info.Seite, $info.Spur, $info.SektorInSpur)
        }
    }

    'FindText' {
        $needle = [System.Text.Encoding]::ASCII.GetBytes($FindText)
        Write-Host "Suche Text: '$FindText'" -ForegroundColor Cyan

        $hits = New-Object System.Collections.Generic.List[int64]
        $plen = $needle.Length
        for ($i = 0; $i -le $bytes.Length - $plen; $i++) {
            $match = $true
            for ($j = 0; $j -lt $plen; $j++) {
                if ($bytes[$i + $j] -ne $needle[$j]) { $match = $false; break }
            }
            if ($match) { $hits.Add($i) }
        }

        Write-Host "Treffer: $($hits.Count)" -ForegroundColor Green
        foreach ($h in $hits) {
            $info = Get-SectorInfo -ByteOffset $h
            Write-Host ("  Offset 0x{0:x6}  Sektor {1}  (Seite {2}, Spur {3}, SektorInSpur {4})" -f `
                $h, $info.Sektor, $info.Seite, $info.Spur, $info.SektorInSpur)
        }
    }

    'ShowEmptyRanges' {
        Write-Host "Suche zusammenhaengende 0xE5-gefuellte (vermutlich freie) Sektoren..." -ForegroundColor Cyan
        $emptySectors = New-Object System.Collections.Generic.List[int]
        for ($s = 0; $s -lt $totalSectors; $s++) {
            $base = $s * $SectorSize
            $count = 0
            for ($k = 0; $k -lt $SectorSize; $k++) {
                if ($bytes[$base + $k] -eq 0xE5) { $count++ }
            }
            if ($count -gt ($SectorSize - 16)) { $emptySectors.Add($s) }
        }

        if ($emptySectors.Count -eq 0) {
            Write-Host "Keine E5-gefuellten Sektoren gefunden." -ForegroundColor Yellow
            return
        }

        $rangeStart = $emptySectors[0]
        $prev = $emptySectors[0]
        for ($idx = 1; $idx -lt $emptySectors.Count; $idx++) {
            $cur = $emptySectors[$idx]
            if ($cur -ne $prev + 1) {
                $infoStart = Get-SectorInfo -ByteOffset ($rangeStart * $SectorSize)
                $infoEnd = Get-SectorInfo -ByteOffset ($prev * $SectorSize)
                Write-Host ("  Sektor {0}-{1}  (Spur {2}/Seite {3}  bis  Spur {4}/Seite {5})" -f `
                    $rangeStart, $prev, $infoStart.Spur, $infoStart.Seite, $infoEnd.Spur, $infoEnd.Seite)
                $rangeStart = $cur
            }
            $prev = $cur
        }
        $infoStart = Get-SectorInfo -ByteOffset ($rangeStart * $SectorSize)
        $infoEnd = Get-SectorInfo -ByteOffset ($prev * $SectorSize)
        Write-Host ("  Sektor {0}-{1}  (Spur {2}/Seite {3}  bis  Spur {4}/Seite {5})" -f `
            $rangeStart, $prev, $infoStart.Spur, $infoStart.Seite, $infoEnd.Spur, $infoEnd.Seite)
    }
}
