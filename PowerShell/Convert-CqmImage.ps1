<#
.SYNOPSIS
    Converts floppy disk images between the CopyQM format (.cqm) and an
    uncompressed RAW sector image (.img/.dsk/...) - in both directions.

.DESCRIPTION
    A PowerShell port of the CQM read/write logic from the MAME driver
    "cqm_image.c" (derived from LIBDSK, John Elliott / Matt Knoth).

    CQM files consist of a 133-byte header, an optional comment block,
    and then the sector data encoded with a simple run-length encoding (RLE):

        int16 length
          length > 0 : followed by "length" bytes of literal data
          length < 0 : followed by 1 byte, which is repeated "-length" times
          length = 0 : no effect (ignored)

    The script can:
      - CQM  -> RAW   (unpack / decompress)
      - RAW  -> CQM   (pack / compress, including a valid CRC + header checksum)
      - Just display the full CQM header (-ShowHeader)

.PARAMETER InputFile
    Path to the source file (.cqm or RAW image).

.PARAMETER OutputFile
    Path to the destination file. Optional when using -ShowHeader without conversion.

.PARAMETER Mode
    Auto (default) automatically detects whether the input is a CQM file by
    checking for the "CQ" magic bytes. Can be forced with ToRaw / ToCqm.

.PARAMETER ShowHeader
    Prints all information contained in the CQM header.

.PARAMETER SectorSize, SectorsPerTrack, Heads, Tracks
    Geometry used for RAW -> CQM. If Tracks is not given (0), it is
    automatically calculated from the file size.

.EXAMPLE
    .\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img

.EXAMPLE
    .\Convert-CqmImage.ps1 -InputFile udossys.img -OutputFile udossys.cqm -SectorSize 256 -SectorsPerTrack 16 -Heads 2

.EXAMPLE
    .\Convert-CqmImage.ps1 -InputFile udossys.cqm -ShowHeader
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$InputFile,

    [Parameter(Position = 1)]
    [string]$OutputFile,

    [ValidateSet('Auto', 'ToRaw', 'ToCqm')]
    [string]$Mode = 'Auto',

    [switch]$ShowHeader,

    [switch]$Force,

    # --- Geometry for RAW -> CQM ---
    [int]$SectorSize = 256,
    [int]$SectorsPerTrack = 16,
    [int]$Heads = 2,
    [int]$Tracks = 0,
    [int]$SecBase = 0,
    [int]$Interleave = 0,
    [int]$Skew = 0,
    [byte]$Density = 0,
    [byte]$Blind = 1,
    [string]$Description,
    [string]$VolumeLabel = '** NONE **'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Script:QM_HEADER_SIZE = 133

# ---------------------------------------------------------------------------
# CRC32 (reversed / "zip" polynomial 0xEDB88320) table
# Note: CopyQM has a bug in its CRC calculation - when indexing the table it
# only uses "(byte ^ crc) & 0x3F" (6 bits instead of 8). This bug is
# intentionally reproduced here so the CRC matches real CQM files.
# ---------------------------------------------------------------------------
function New-Crc32Table {
    $table = New-Object 'System.UInt32[]' 256
    for ($n = 0; $n -lt 256; $n++) {
        [uint32]$c = $n
        for ($k = 0; $k -lt 8; $k++) {
            if (($c -band 1) -ne 0) {
                $c = [uint32](0xEDB88320 -bxor ($c -shr 1))
            } else {
                $c = [uint32]($c -shr 1)
            }
        }
        $table[$n] = $c
    }
    return $table
}
$Script:Crc32Table = New-Crc32Table

function Update-CqmCrc {
    param([uint32]$Crc, [byte]$Byte)
    $idx = ($Byte -bxor ($Crc -band 0xFF)) -band 0x3F
    return [uint32]($Script:Crc32Table[$idx] -bxor ($Crc -shr 8))
}

# ---------------------------------------------------------------------------
# Parse header (layout according to drv_qm_load_header in cqm_image.c)
# ---------------------------------------------------------------------------
function Read-CqmHeader {
    param([byte[]]$Bytes)

    if ($Bytes.Length -lt $Script:QM_HEADER_SIZE) {
        throw "File is smaller than the CQM header ($($Script:QM_HEADER_SIZE) bytes) - not a valid CQM file."
    }

    $hdr = $Bytes[0..($Script:QM_HEADER_SIZE - 1)]

    $sum = 0
    foreach ($b in $hdr) { $sum = ($sum + $b) -band 0xFF }
    $checksumOk = ($sum -eq 0)

    if (-not ($hdr[0] -eq 0x43 -and $hdr[1] -eq 0x51)) {   # 'C','Q'
        throw "Not a valid CQM file (magic 'CQ' is missing)."
    }

    $descBytes = $hdr[0x1c..0x57]
    $descEnd = [Array]::IndexOf($descBytes, [byte]0)
    if ($descEnd -lt 0) { $descEnd = $descBytes.Length }
    $description = [System.Text.Encoding]::ASCII.GetString($descBytes, 0, $descEnd)

    $volBytes = $hdr[0x60..0x6e]
    $volEnd = [Array]::IndexOf($volBytes, [byte]0)
    if ($volEnd -lt 0) { $volEnd = $volBytes.Length }
    $volumeLabel = [System.Text.Encoding]::ASCII.GetString($volBytes, 0, $volEnd)

    [pscustomobject]@{
        Magic           = [System.Text.Encoding]::ASCII.GetString($hdr, 0, 2)
        VersionByte     = $hdr[0x02]
        SectorSize      = [BitConverter]::ToUInt16($hdr, 0x03)
        NbrSectors      = [BitConverter]::ToUInt16($hdr, 0x0b)
        SectorsPerTrack = [BitConverter]::ToUInt16($hdr, 0x10)
        Heads           = $hdr[0x12]
        Description     = $description
        Blind           = $hdr[0x58]
        Density         = $hdr[0x59]
        UsedTracks      = $hdr[0x5a]
        TotalTracks     = $hdr[0x5b]
        Crc             = [BitConverter]::ToUInt32($hdr, 0x5c)
        VolumeLabel     = $volumeLabel
        CommentLength   = [BitConverter]::ToUInt16($hdr, 0x6f)
        SecBase         = [sbyte]$hdr[0x71]
        Interleave      = $hdr[0x74]
        Skew            = [sbyte]$hdr[0x75]
        ChecksumOk      = $checksumOk
        RawHeaderBytes  = $hdr
    }
}

function Show-CqmHeaderInfo {
    param($Info, [object]$ComputedCrc, [long]$ImageSize)

    Write-Host ""
    Write-Host "===== CQM Header Information =====" -ForegroundColor Cyan
    Write-Host ("Magic                    : {0}" -f $Info.Magic)
    Write-Host ("Version byte             : 0x{0:X2}" -f $Info.VersionByte)
    Write-Host ("Header checksum OK       : {0}" -f $Info.ChecksumOk)
    Write-Host ("Description              : {0}" -f $Info.Description)
    Write-Host ("Volume label             : {0}" -f $Info.VolumeLabel)
    Write-Host ("Sector size              : {0} bytes" -f $Info.SectorSize)
    Write-Host ("Sectors/track            : {0}" -f $Info.SectorsPerTrack)
    Write-Host ("Heads                    : {0}" -f $Info.Heads)
    Write-Host ("Used tracks              : {0}" -f $Info.UsedTracks)
    Write-Host ("Total tracks             : {0}" -f $Info.TotalTracks)
    Write-Host ("Sectors (header field)   : {0}" -f $Info.NbrSectors)
    Write-Host ("Sector base (secbase)    : {0} (first sector = {1})" -f $Info.SecBase, ($Info.SecBase + 1))
    Write-Host ("Interleave               : {0}" -f $Info.Interleave)
    Write-Host ("Skew                     : {0}" -f $Info.Skew)
    Write-Host ("Blind transfer           : {0}" -f $Info.Blind)
    Write-Host ("Density                  : {0} (0=DD, 1=HD)" -f $Info.Density)
    Write-Host ("Comment length           : {0} bytes" -f $Info.CommentLength)
    Write-Host ("CRC in header            : 0x{0:X8}" -f $Info.Crc)
    if ($null -ne $ComputedCrc) {
        [uint32]$cc = $ComputedCrc
        $match = ($cc -eq $Info.Crc)
        $color = if ($Info.Crc -eq 0) { 'Yellow' } elseif ($match) { 'Green' } else { 'Red' }
        $note = if ($Info.Crc -eq 0) { '(CRC=0 -> old image, verification not possible)' } elseif ($match) { '(OK, matches)' } else { '(!!! DOES NOT MATCH !!!)' }
        Write-Host ("Computed CRC             : 0x{0:X8} {1}" -f $cc, $note) -ForegroundColor $color
    }
    Write-Host ("Unpacked image size      : {0} bytes ({1:N0} KB)" -f $ImageSize, ($ImageSize / 1024))
    Write-Host "===================================" -ForegroundColor Cyan
    Write-Host ""
}

# ---------------------------------------------------------------------------
# CQM -> RAW  (port of drv_qm_load_image)
# ---------------------------------------------------------------------------
function Convert-CqmToRaw {
    param(
        [byte[]]$Data,
        $Info
    )

    $imageSize = [long]$Info.SectorSize * $Info.SectorsPerTrack * $Info.Heads * $Info.TotalTracks
    if ($imageSize -le 0) {
        throw "Invalid geometry in header (image size is 0)."
    }

    $image = New-Object byte[] $imageSize
    $srcLen = $Data.Length
    $pos = $Script:QM_HEADER_SIZE + $Info.CommentLength
    $writePos = 0L
    [uint32]$crc = 0

    while ($writePos -lt $imageSize) {

        if (($pos + 2) -gt $srcLen) {
            # End of file reached: fill the rest with 0xF6 (no CRC update, as in the original)
            for ($i = $writePos; $i -lt $imageSize; $i++) { $image[$i] = 0xF6 }
            $writePos = $imageSize
            break
        }

        $length = [BitConverter]::ToInt16($Data, $pos)
        $pos += 2

        if ($length -lt 0) {
            if ($pos -ge $srcLen) { throw "Unexpected end of file while reading a repeat byte (position $pos)." }
            $c = $Data[$pos]
            $pos += 1
            $runLen = -$length
            if (($writePos + $runLen) -gt $imageSize) { throw "Corrupted CQM image: run length exceeds the image size." }
            for ($i = 0; $i -lt $runLen; $i++) {
                $image[$writePos + $i] = $c
                $crc = Update-CqmCrc -Crc $crc -Byte $c
            }
            $writePos += $runLen
        }
        elseif ($length -gt 0) {
            if (($pos + $length) -gt $srcLen) { throw "Unexpected end of file while reading $length literal bytes (position $pos)." }
            if (($writePos + $length) -gt $imageSize) { throw "Corrupted CQM image: literal block exceeds the image size." }
            [Array]::Copy($Data, $pos, $image, $writePos, $length)
            for ($i = 0; $i -lt $length; $i++) {
                $crc = Update-CqmCrc -Crc $crc -Byte $Data[$pos + $i]
            }
            $pos += $length
            $writePos += $length
        }
        # $length -eq 0 : no effect, next block
    }

    return @{ Image = $image; Crc = $crc }
}

# ---------------------------------------------------------------------------
# RAW -> CQM  (RLE compression as one continuous stream over the whole image)
#
# Note: the MAME driver's own writer (drv_qm_dump_compressed) resets its
# state at every single sector (256 bytes), which needlessly splits RLE runs
# that cross a sector boundary and produces a noticeably larger file. Real
# CQM files created by the original DOS CopyQM.EXE tool do NOT do this -
# runs are allowed to span sector boundaries. The CQM decoder itself is
# completely sector-agnostic (it just decodes chunks until the image is
# full), so a continuous encoder is fully compatible and produces output
# very close in size to genuine CopyQM files. This function implements
# that continuous strategy.
#
# Minimum run length: a RUN chunk always costs a fixed 3 bytes (2-byte
# length + 1-byte value), and breaking it out of an open literal chunk
# always forces a *new* literal chunk afterward with its own 2-byte
# header that would not otherwise be needed - so splitting costs 5 bytes
# of fixed overhead versus L bytes if the run had simply stayed literal.
# At L=5 this is an exact wash (5 vs. 5 bytes) - there is no causal
# benefit to splitting, only a data-dependent coincidence in how it
# happens to shift the parser's position for whatever follows. Splitting
# only has a *guaranteed*, non-coincidental benefit from L=6 upward
# (6 bytes literal vs. 5 bytes split - a real 1-byte saving). The
# original CopyQM/MAME algorithm uses a fixed minimum of 4, which is
# actually a net loss for isolated 4-byte runs (costs 5 bytes instead
# of 4). We use 6 here as the threshold that only ever splits when it
# provably helps.
# ---------------------------------------------------------------------------
$Script:MaxChunkLength = 32767   # int16 max - a chunk's length field is signed 16-bit
$Script:MinRunLength = 6         # see cost analysis above

function Write-CqmLiteralChunk {
    param([System.IO.BinaryWriter]$Writer, [byte[]]$Buffer, [long]$Start, [long]$Length)
    $off = 0L
    while ($off -lt $Length) {
        $chunk = [Math]::Min($Script:MaxChunkLength, $Length - $off)
        $Writer.Write([int16]$chunk)
        $Writer.Write($Buffer, [int]($Start + $off), [int]$chunk)
        $off += $chunk
    }
}

function Write-CqmRunChunk {
    param([System.IO.BinaryWriter]$Writer, [byte]$Value, [long]$Length)
    $off = 0L
    while ($off -lt $Length) {
        $chunk = [Math]::Min($Script:MaxChunkLength, $Length - $off)
        $Writer.Write([int16](-$chunk))
        $Writer.Write([byte]$Value)
        $off += $chunk
    }
}

function Compress-CqmStream {
    param(
        [byte[]]$Buffer,
        [System.IO.BinaryWriter]$Writer
    )

    $n = [long]$Buffer.Length
    $p = 0L
    $i = 0L
    $l = 0L
    $minRun = $Script:MinRunLength
    $limit = $n - $minRun

    while ($l -lt $limit) {

        $a = $Buffer[$p + $i]
        $isRun = $true
        for ($k = 1; $k -lt $minRun; $k++) {
            if ($Buffer[$p + $i + $k] -ne $a) { $isRun = $false; break }
        }

        if ($isRun) {

            if ($i -gt 0) {
                Write-CqmLiteralChunk -Writer $Writer -Buffer $Buffer -Start $p -Length $i
                $p += $i
                $i = 0
            }

            $runVal = $Buffer[$p]
            $runLen = 0L
            while (($l -lt $n) -and ($Buffer[$p] -eq $runVal)) {
                $runLen++; $l++; $p++
            }
            Write-CqmRunChunk -Writer $Writer -Value $runVal -Length $runLen
            $i = 0
        }
        else {
            $i++
            $l++
        }
    }

    if (($i -gt 0) -or ($l -lt $n)) {
        $i += ($n - $l)
        Write-CqmLiteralChunk -Writer $Writer -Buffer $Buffer -Start $p -Length $i
    }
}

function Convert-RawToCqm {
    param(
        [byte[]]$Image,
        [int]$SectorSize,
        [int]$SectorsPerTrack,
        [int]$Heads,
        [int]$Tracks
    )

    $nSectors = $SectorsPerTrack * $Heads * $Tracks
    $expected = [long]$SectorSize * $nSectors
    if ($Image.Length -ne $expected) {
        throw "RAW file does not match the geometry: expected $expected bytes ($SectorsPerTrack sectors/track x $Heads heads x $Tracks tracks x $SectorSize bytes), found $($Image.Length) bytes."
    }

    Write-Progress -Activity "Computing CRC"
    [uint32]$crc = 0
    for ($n = 0; $n -lt $Image.Length; $n++) {
        $crc = Update-CqmCrc -Crc $crc -Byte $Image[$n]
        if (($n % 65536) -eq 0) {
            Write-Progress -Activity "Computing CRC" -PercentComplete ([int](100 * $n / $Image.Length))
        }
    }
    Write-Progress -Activity "Computing CRC" -Completed

    Write-Progress -Activity "Compressing image"
    $ms = New-Object System.IO.MemoryStream
    $writer = New-Object System.IO.BinaryWriter($ms)
    Compress-CqmStream -Buffer $Image -Writer $writer
    Write-Progress -Activity "Compressing image" -Completed

    $writer.Flush()
    $compressed = $ms.ToArray()
    $writer.Dispose()
    $ms.Dispose()

    return @{ Compressed = $compressed; Crc = $crc }
}

function New-CqmHeaderBytes {
    param(
        [int]$SectorSize, [int]$SectorsPerTrack, [int]$Heads, [int]$Tracks,
        [uint32]$Crc, [int]$SecBase, [int]$Interleave, [int]$Skew,
        [byte]$Density, [byte]$Blind, [string]$Description, [string]$VolumeLabel
    )

    $buf = New-Object byte[] $Script:QM_HEADER_SIZE   # 133 bytes, all zero

    $buf[0x00] = 0x43  # 'C'
    $buf[0x01] = 0x51  # 'Q'
    $buf[0x02] = 0x14

    [Array]::Copy([BitConverter]::GetBytes([uint16]$SectorSize), 0, $buf, 0x03, 2)

    $nSectors = $Tracks * $Heads * $SectorsPerTrack
    [Array]::Copy([BitConverter]::GetBytes([uint16]($nSectors -band 0xFFFF)), 0, $buf, 0x0b, 2)

    [Array]::Copy([BitConverter]::GetBytes([uint16]$SectorsPerTrack), 0, $buf, 0x10, 2)
    $buf[0x12] = [byte]$Heads

    if ([string]::IsNullOrEmpty($Description)) {
        $kb = ($Tracks * $Heads * $SectorsPerTrack * $SectorSize) -shr 10
        $Description = "${kb}K RAW-CQM conversion (PowerShell)"
    }
    $descBytes = [System.Text.Encoding]::ASCII.GetBytes($Description)
    $maxDesc = 0x58 - 0x1c - 1
    if ($descBytes.Length -gt $maxDesc) { $descBytes = $descBytes[0..($maxDesc - 1)] }
    [Array]::Copy($descBytes, 0, $buf, 0x1c, $descBytes.Length)

    $buf[0x58] = $Blind
    $buf[0x59] = $Density
    $buf[0x5a] = [byte]($Tracks -band 0xFF)   # used tracks = total tracks (as in the original writer)
    $buf[0x5b] = [byte]($Tracks -band 0xFF)

    [Array]::Copy([BitConverter]::GetBytes([uint32]$Crc), 0, $buf, 0x5c, 4)

    $volBytes = [System.Text.Encoding]::ASCII.GetBytes($VolumeLabel)
    $maxVol = 0x6f - 0x60 - 1
    if ($volBytes.Length -gt $maxVol) { $volBytes = $volBytes[0..($maxVol - 1)] }
    [Array]::Copy($volBytes, 0, $buf, 0x60, $volBytes.Length)

    # CommentLength (0x6f/0x70) stays 0 - this script does not write comments.

    $buf[0x71] = [byte]$SecBase
    if ($Interleave -eq 0) { $buf[0x74] = 0 } else { $buf[0x74] = [byte]$Interleave }
    $buf[0x75] = [byte]$Skew

    $sum = 0
    for ($k = 0; $k -lt 132; $k++) { $sum = ($sum + $buf[$k]) -band 0xFF }
    $buf[0x84] = [byte]((0x100 - $sum) -band 0xFF)

    return $buf
}

# ===========================================================================
# Main program
# ===========================================================================

if (-not (Test-Path -LiteralPath $InputFile -PathType Leaf)) {
    throw "Input file not found: $InputFile"
}
$inputData = [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $InputFile))

$isCqm = ($inputData.Length -ge 2 -and $inputData[0] -eq 0x43 -and $inputData[1] -eq 0x51)

$effectiveMode = $Mode
if ($effectiveMode -eq 'Auto') {
    $effectiveMode = if ($isCqm) { 'ToRaw' } else { 'ToCqm' }
    Write-Verbose "Mode auto-detected: $effectiveMode"
}

if ($ShowHeader) {
    if (-not $isCqm) {
        Write-Warning "-ShowHeader ignored: '$InputFile' is not a CQM file (magic 'CQ' is missing)."
    }
    else {
        $hdrInfo = Read-CqmHeader -Bytes $inputData
        $result = Convert-CqmToRaw -Data $inputData -Info $hdrInfo
        $imageSize = $hdrInfo.SectorSize * $hdrInfo.SectorsPerTrack * $hdrInfo.Heads * $hdrInfo.TotalTracks
        Show-CqmHeaderInfo -Info $hdrInfo -ComputedCrc $result.Crc -ImageSize $imageSize
    }
}

if (-not $OutputFile) {
    if (-not $ShowHeader) {
        throw "Please specify -OutputFile (or use -ShowHeader alone to only display the header)."
    }
    return
}

# Resolve relative paths against the PowerShell location ($PWD), not against the
# actual process working directory (which can e.g. be C:\WINDOWS\system32 and
# often differs from $PWD in a PowerShell console). Without this resolution,
# [System.IO.File] methods would create relative output paths in the wrong place
# or fail with "Access denied".
$OutputFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)

if ((Test-Path -LiteralPath $OutputFile) -and -not $Force) {
    throw "Destination file '$OutputFile' already exists. Use -Force to overwrite."
}

if ($effectiveMode -eq 'ToRaw') {

    Write-Host "Unpacking CQM -> RAW: $InputFile -> $OutputFile"
    $hdrInfo = Read-CqmHeader -Bytes $inputData
    $result = Convert-CqmToRaw -Data $inputData -Info $hdrInfo

    if ($hdrInfo.Crc -ne 0) {
        if ($result.Crc -eq $hdrInfo.Crc) {
            Write-Host ("CRC check passed (0x{0:X8})." -f $result.Crc) -ForegroundColor Green
        }
        else {
            Write-Warning ("CRC check failed! Header: 0x{0:X8}, computed: 0x{1:X8}. The image might be corrupted." -f $hdrInfo.Crc, $result.Crc)
        }
    }

    [System.IO.File]::WriteAllBytes($OutputFile, $result.Image)
    Write-Host ("Done: {0} bytes written." -f $result.Image.Length) -ForegroundColor Green
}
elseif ($effectiveMode -eq 'ToCqm') {

    $tracksToUse = $Tracks
    if ($tracksToUse -eq 0) {
        $bytesPerTrack = [long]$SectorSize * $SectorsPerTrack * $Heads
        if ($bytesPerTrack -eq 0 -or ($inputData.Length % $bytesPerTrack) -ne 0) {
            throw "Could not automatically determine the number of tracks: file size $($inputData.Length) bytes is not divisible by $bytesPerTrack for SectorSize=$SectorSize, SectorsPerTrack=$SectorsPerTrack, Heads=$Heads. Please specify -Tracks explicitly."
        }
        $tracksToUse = [int]($inputData.Length / $bytesPerTrack)
        Write-Verbose "Track count auto-detected: $tracksToUse"
    }

    Write-Host "Packing RAW -> CQM: $InputFile -> $OutputFile"
    Write-Host "Geometry: SectorSize=$SectorSize SectorsPerTrack=$SectorsPerTrack Heads=$Heads Tracks=$tracksToUse"

    $result = Convert-RawToCqm -Image $inputData -SectorSize $SectorSize -SectorsPerTrack $SectorsPerTrack -Heads $Heads -Tracks $tracksToUse

    $headerBytes = New-CqmHeaderBytes -SectorSize $SectorSize -SectorsPerTrack $SectorsPerTrack -Heads $Heads -Tracks $tracksToUse `
        -Crc $result.Crc -SecBase $SecBase -Interleave $Interleave -Skew $Skew -Density $Density -Blind $Blind `
        -Description $Description -VolumeLabel $VolumeLabel

    $outStream = [System.IO.File]::Open($OutputFile, [System.IO.FileMode]::Create)
    try {
        $outStream.Write($headerBytes, 0, $headerBytes.Length)
        $outStream.Write($result.Compressed, 0, $result.Compressed.Length)
    }
    finally {
        $outStream.Dispose()
    }

    $totalOut = $headerBytes.Length + $result.Compressed.Length
    $ratio = [math]::Round((100.0 * $totalOut / $inputData.Length), 1)
    Write-Host ("Done: {0} bytes written (header {1} + compressed data {2}, {3}% of RAW size), CRC 0x{4:X8}." -f `
            $totalOut, $headerBytes.Length, $result.Compressed.Length, $ratio, $result.Crc) -ForegroundColor Green
}
