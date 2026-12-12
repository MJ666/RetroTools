<#
.SYNOPSIS
    Calculates the missing sector CRCs of a Zilog MCZ image (stored CRC 0000) and saves the result as a new image.

.DESCRIPTION
    Some MCZ images (for example utility disks) have the CRC 0000 in the sectors: no CRC was recorded.
    This script reads such an image, calculates the CRC of every sector whose stored CRC is 0000 and writes
    the result to a NEW image file. The source image is never changed.

    Sector layout: 1 byte (0x80 | sector) + 1 byte track + 128 data bytes + back pointer (2) + forward pointer (2)
    + CRC-16 (poly 0x8005, init 0, MSB first, stored big endian, over the first 134 bytes).

    Rules:
      - stored CRC 0000 and sector header correct   -> CRC is calculated and stored
      - stored CRC 0000 and sector header wrong     -> left unchanged (use -IncludeBadHeaders to change it too)
      - stored CRC not 0000 (correct or wrong)      -> left unchanged, wrong ones are reported
      - a calculated CRC of 0000 stays 0000

.PARAMETER Image
    Path to the source MCZ image.

.PARAMETER OutImage
    Path of the new image. Default: <image name>_crc<extension> next to the source image.
    It must differ from the source image.

.PARAMETER IncludeBadHeaders
    Also calculate the CRC of sectors with CRC 0000 whose sector/track header is wrong.

.PARAMETER ListOnly
    Only report what would be changed; write no file.

.PARAMETER Force
    Overwrite -OutImage if it already exists.

.PARAMETER Tracks
    Number of tracks. Default: detected from the image size (77 tracks = 335104 bytes, 78 tracks = 339456 bytes).

.PARAMETER SectorsPerTrack
    Sectors per track (default 32).

.EXAMPLE
    .\Update-MczCrc.ps1 .\utility.MCZ
    Writes .\utility_crc.MCZ.

.EXAMPLE
    .\Update-MczCrc.ps1 .\utility.MCZ -OutImage .\fixed.MCZ -ListOnly
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Image,
    [Parameter(Position = 1)][string]$OutImage,
    [switch]$IncludeBadHeaders,
    [switch]$ListOnly,
    [switch]$Force,
    [int]$Tracks = 0,
    [int]$SectorsPerTrack = 32
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$SectorSize = 136
$Image = (Convert-Path -LiteralPath $Image)
if (-not $OutImage) {
    $OutImage = Join-Path (Split-Path -Parent $Image) ([IO.Path]::GetFileNameWithoutExtension($Image) + '_crc' + [IO.Path]::GetExtension($Image))
}
# plain file system path, also for UNC locations (no provider prefix)
$OutFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutImage)
if ($OutFull -ieq $Image) { throw 'The output image must differ from the source image.' }
if (-not $ListOnly -and (Test-Path -LiteralPath $OutFull) -and -not $Force) {
    throw "Output image '$OutFull' already exists. Use -Force to overwrite it."
}

$img  = [IO.File]::ReadAllBytes($Image)
# Number of tracks: 0 = detect from the image size (77 tracks = 335104 bytes, 78 tracks = 339456 bytes, ...)
if ($Tracks -le 0) {
    $trackBytes = $SectorsPerTrack * $SectorSize
    if (($img.Length % $trackBytes) -eq 0 -and ($img.Length / $trackBytes) -ge 24) { $Tracks = [int]($img.Length / $trackBytes) }
    else { $Tracks = 77; Write-Warning ('Image size {0} bytes is not a whole number of tracks; assuming 77 tracks.' -f $img.Length) }
}
$nSec = $Tracks * $SectorsPerTrack
if ($img.Length -ne $nSec * $SectorSize) {
    throw ("Image size {0} bytes, expected {1} ({2} x {3} x {4})." -f $img.Length, ($nSec * $SectorSize), $Tracks, $SectorsPerTrack, $SectorSize)
}

# CRC-16, polynomial 0x8005, init 0, MSB first
$crcTable = New-Object 'int[]' 256
for ($i = 0; $i -lt 256; $i++) {
    $c = $i -shl 8
    for ($j = 0; $j -lt 8; $j++) {
        if ($c -band 0x8000) { $c = (($c -shl 1) -bxor 0x8005) -band 0xFFFF } else { $c = ($c -shl 1) -band 0xFFFF }
    }
    $crcTable[$i] = $c
}
function Get-SectorCrc([int]$o) {
    $crc = 0
    for ($i = 0; $i -lt 134; $i++) {
        $crc = (($crc -shl 8) -band 0xFFFF) -bxor $crcTable[(($crc -shr 8) -bxor $img[$o + $i]) -band 0xFF]
    }
    return $crc
}

$updated = 0; $okAlready = 0; $wrong = 0; $badHdrSkipped = 0; $zeroStays = 0
$updatedList = New-Object System.Collections.Generic.List[string]
$wrongList   = New-Object System.Collections.Generic.List[string]
$skipList    = New-Object System.Collections.Generic.List[string]
$out = [byte[]]$img.Clone()

for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        $o   = ($t * $SectorsPerTrack + $k) * $SectorSize
        $hdr = ($img[$o] -eq (0x80 -bor $k)) -and ($img[$o + 1] -eq $t)
        $st  = ([int]$img[$o + 134] -shl 8) -bor [int]$img[$o + 135]
        $ca  = Get-SectorCrc $o
        if ($st -eq $ca -and $st -ne 0) { $okAlready++; continue }
        if ($st -ne 0) { $wrong++; $wrongList.Add(('{0}/{1} (stored {2:X4}, calculated {3:X4})' -f $k, $t, $st, $ca)); continue }
        # stored CRC is 0000
        if ($ca -eq 0) { $zeroStays++; continue }
        if (-not $hdr -and -not $IncludeBadHeaders) { $badHdrSkipped++; $skipList.Add("$k/$t"); continue }
        $out[$o + 134] = [byte]($ca -shr 8)
        $out[$o + 135] = [byte]($ca -band 0xFF)
        $updated++
        $updatedList.Add(('{0}/{1}' -f $k, $t))
    }
}

Write-Host ('Source image       : {0}' -f $Image)
Write-Host ('Sectors            : {0}' -f $nSec)
Write-Host ('CRC already correct: {0}' -f $okAlready)
Write-Host ('CRC calculated     : {0}' -f $updated)
if ($badHdrSkipped -gt 0) {
    Write-Host ('Skipped (CRC 0000, header wrong; use -IncludeBadHeaders): {0}' -f $badHdrSkipped)
    Write-Host ('  sectors: {0}' -f ((($skipList | Select-Object -First 40) -join ' ') + $(if ($skipList.Count -gt 40) { ' ...' } else { '' })))
}
if ($wrong -gt 0) {
    Write-Warning ('{0} sector(s) have a stored CRC that is wrong and not 0000; they were left unchanged:' -f $wrong)
    foreach ($w in ($wrongList | Select-Object -First 40)) { Write-Host "  $w" }
    if ($wrongList.Count -gt 40) { Write-Host '  ...' }
}
if ($zeroStays -gt 0) { Write-Host ('CRC 0000 and calculated CRC is 0000 as well (unchanged): {0}' -f $zeroStays) }

if ($ListOnly) {
    Write-Host 'List only: no file written.'
    return
}
if ($updated -eq 0) {
    Write-Warning 'Nothing to change; the new image is an identical copy.'
}
[IO.File]::WriteAllBytes($OutFull, $out)

# verify: read the new image back and count the sectors that still have CRC 0000 with a correct header
$chk = [IO.File]::ReadAllBytes($OutFull)
$img = $chk
$left = 0; $bad = 0
for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        $o  = ($t * $SectorsPerTrack + $k) * $SectorSize
        $st = ([int]$chk[$o + 134] -shl 8) -bor [int]$chk[$o + 135]
        $ca = Get-SectorCrc $o
        if ($st -eq 0 -and $ca -ne 0) { $left++ }
        elseif ($st -ne $ca) { $bad++ }
    }
}
Write-Host ('New image          : {0}' -f $OutFull)
Write-Host ('Check of the new image: {0} sectors still without CRC, {1} sectors with wrong CRC' -f $left, $bad)
