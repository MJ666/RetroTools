<#
.SYNOPSIS
    Sector explorer for Zilog MCZ floppy images (RIO/ZDOS file system): allocation map, sectors, pointers, CRC, files.

.DESCRIPTION
    Companion of Extract-MczImage.ps1. Opens an MCZ image (77 tracks x 32 sectors x 136 bytes) read-only and lets
    you look around in it, either interactively (command prompt) or with -Command for one-shot / scripted use.

    Sector layout: 1 byte (0x80 | sector) + 1 byte track + 128 data bytes + back pointer (2) + forward pointer (2)
    + CRC-16 (poly 0x8005, init 0, MSB first, stored big endian, over the first 134 bytes). Pointers are
    (sector, track); FFFF = end of chain.

    Allocation map (tracks 23, sectors 0-2, the 3 x 128 data bytes are concatenated to 384 bytes):
      0x000-0x017  DSKID   disk name (24 bytes)
      0x018-0x14F  SECMAP  allocation bitmap, 4 bytes per track (78 x 4 = 312 bytes, track 77 does not exist);
                           a set bit = sector is in use
      0x150-0x176  TRKMAP  39 bytes (78 / 2): one nibble per track, high nibble = even track, low nibble = odd track.
                           F = DIRECTORY TRACK UNAVAILABLE, 8 = SYSTEM TRACKS UNAVAILABLE (the two extra tracks
                           of a system disk), 7 = UNALLOCATED SINGLE SECTOR TRACKS, 3 = initial value of the first
                           22 tracks (meaning not commented in the source)
      0x177-0x178  number of used sectors (little endian)
      0x179-0x17A  quarter tracks used (little endian)
      0x17B        unallocated tracks (little endian)
      0x17C-0x17D  number of free sectors (little endian)
    Bit order inside the 4 bytes of a track: sector s = byte (s / 8), bit (7 - s mod 8), i.e. byte by byte,
    most significant bit first (every sector owned by a file of the sample images is marked as used).

    Commands (type "help" in the prompt):
      info                      disk name, type, statistics, bitmap totals, TRKMAP, state of the map sectors
      map [alloc|owner]         track/sector grid; alloc = allocation bitmap, owner = who owns each sector
      track <t>                 one track, sector by sector (header, pointers, CRC, bitmap bit, owner)
      sector <s> <t> [n]        n sectors from <s>/<t> (default 1): header, pointers, CRC, bitmap, owner, hex dump
      next | prev               follow the forward / back pointer of the current sector
      ls                        directory listing (type, properties, records, size, dates, descriptor)
      file <name>               descriptor details and the sector chain of a file
      desc <s> <t> | <name>     decode a descriptor record field by field (raw bytes, values, plausibility checks)
      owner <s> <t>             which file a sector belongs to
      find <text>               search ASCII text in all sectors (also: find hex 1A2B3C)
      check                     cross-check of statistics, bitmap, files and sector CRCs
      quit

.PARAMETER Image
    Path to the MCZ image.

.PARAMETER Command
    One or more commands separated by ";" (for example "info; map owner; sector 0 22"). The script runs them
    and exits instead of opening the prompt.

.PARAMETER Interactive
    Open the command prompt (alias -i). This is the default when no -Command is given. With -Command the
    commands run and the script exits, unless -Interactive is added: then the prompt opens afterwards.

.PARAMETER MapTrack
    Optional: -MapTrack or -MapTrack 23. The allocation map is on track 23 (default), so the switch is normally
    not needed. A different track can be given as -MapTrack <n> (or as the second positional argument). The map occupies the first 3 sectors of that track.

.PARAMETER NoColor
    Plain text output without colors.

.PARAMETER Tracks
    Number of tracks. Default: detected from the image size (77 tracks = 335104 bytes, 78 tracks = 339456 bytes).
    The allocation map statistics (used/free sectors) always cover tracks 0-76.

.EXAMPLE
    .\MCZ-SectorExplorer.ps1 .\13-3001-03_MCZ-PDS_RIO_2-2.MCZ -Interactive

.EXAMPLE
    .\MCZ-SectorExplorer.ps1 .\image.MCZ -Command "info; check"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Image,
    [string]$Command,
    [Alias('i')][switch]$Interactive,
    [switch]$MapTrack,
    [Parameter(Position = 1)][int]$MapTrackNo = 23,
    [switch]$NoColor,
    [int]$Tracks = 0,
    [int]$SectorsPerTrack = 32
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$SectorSize = 136
$DataSize   = 128
$EndAddr    = 0xFFFF
$MapSectors = 3
$Latin1     = [Text.Encoding]::GetEncoding(28591)

# --- Load the image -----------------------------------------------------------------------
$Image = (Convert-Path -LiteralPath $Image)
$img   = [IO.File]::ReadAllBytes($Image)
# Number of tracks: 0 = detect from the image size (77 tracks = 335104 bytes, 78 tracks = 339456 bytes, ...)
if ($Tracks -le 0) {
    $trackBytes = $SectorsPerTrack * $SectorSize
    if (($img.Length % $trackBytes) -eq 0 -and ($img.Length / $trackBytes) -ge 24) { $Tracks = [int]($img.Length / $trackBytes) }
    else { $Tracks = 77; Write-Warning ('Image size {0} bytes is not a whole number of tracks; assuming 77 tracks.' -f $img.Length) }
}
$nSec  = $Tracks * $SectorsPerTrack
# the allocation map statistics (used/free sectors) cover tracks 0-76 only, also on images with a 78th track
$StatTracks = [math]::Min($Tracks, 77)
$statSec    = $StatTracks * $SectorsPerTrack
if ($img.Length -ne $nSec * $SectorSize) {
    Write-Warning ("Image size {0} bytes, expected {1} ({2} x {3} x {4})." -f $img.Length, ($nSec * $SectorSize), $Tracks, $SectorsPerTrack, $SectorSize)
}
if ($img.Length -lt $nSec * $SectorSize) { throw 'Image is too small.' }

# --- Basic helpers ------------------------------------------------------------------------
function SecOff([int]$k, [int]$t) {
    if ($k -lt 0 -or $k -ge $SectorsPerTrack -or $t -lt 0 -or $t -ge $Tracks) { return -1 }
    return (($t * $SectorsPerTrack + $k) * $SectorSize)
}
function Addr([int]$k, [int]$t) { return (($t -shl 8) -bor $k) }
function Format-Ptr([int]$a) {
    if ($a -eq 0xFFFF) { return 'END' }
    return ('{0}/{1}' -f ($a -band 0xFF), ($a -shr 8))
}
function Test-PtrRange([int]$a) {
    if ($a -eq 0xFFFF) { return $true }
    return ((($a -band 0xFF) -lt $SectorsPerTrack) -and (($a -shr 8) -lt $Tracks))
}
function Get-Le16([byte[]]$b, [int]$o) { return ([int]$b[$o] -bor ([int]$b[$o + 1] -shl 8)) }
function Get-SecData([int]$off) {
    $d = New-Object byte[] $DataSize
    [Array]::Copy($img, $off + 2, $d, 0, $DataSize)
    return , $d
}
function IdxOf([int]$k, [int]$t) { return ($t * $SectorsPerTrack + $k) }
function Out-Color([string]$Text, [string]$Color = '', [switch]$NoNewLine) {
    if ($NoColor -or -not $Color) {
        if ($NoNewLine) { Write-Host $Text -NoNewline } else { Write-Host $Text }
    } else {
        if ($NoNewLine) { Write-Host $Text -NoNewline -ForegroundColor $Color } else { Write-Host $Text -ForegroundColor $Color }
    }
}
function Format-Ranges([int[]]$v) {
    if ($v.Count -eq 0) { return '-' }
    $s = @($v | Sort-Object)
    $out = New-Object System.Collections.Generic.List[string]
    $a = $s[0]; $b = $s[0]
    for ($i = 1; $i -lt $s.Count; $i++) {
        if ($s[$i] -eq $b + 1) { $b = $s[$i]; continue }
        if ($a -eq $b) { $out.Add("$a") } else { $out.Add("$a-$b") }
        $a = $s[$i]; $b = $s[$i]
    }
    if ($a -eq $b) { $out.Add("$a") } else { $out.Add("$a-$b") }
    return ($out -join ',')
}
function Get-Printable([byte[]]$b, [int]$from, [int]$len) {
    $sb = New-Object System.Text.StringBuilder
    for ($i = $from; $i -lt $from + $len; $i++) {
        if ($b[$i] -ge 0x20 -and $b[$i] -le 0x7E) { [void]$sb.Append([char]$b[$i]) } else { [void]$sb.Append('.') }
    }
    return $sb.ToString()
}

# --- Sector check (header + CRC) ----------------------------------------------------------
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

$hdrOkArr  = New-Object 'bool[]' $nSec
$crcOkArr  = New-Object 'bool[]' $nSec
$valid     = New-Object 'bool[]' $nSec
$crcStored = New-Object 'int[]' $nSec
$crcCalc   = New-Object 'int[]' $nSec
$badHdr = 0; $badCrc = 0; $noCrc = 0
# A stored CRC of 0000 means "no CRC recorded" (e.g. utility disks): such a sector is not treated as damaged.
for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        $o   = SecOff $k $t
        $idx = IdxOf $k $t
        $h   = ($img[$o] -eq (0x80 -bor $k)) -and ($img[$o + 1] -eq $t)
        $st  = ([int]$img[$o + 134] -shl 8) -bor [int]$img[$o + 135]
        $ca  = Get-SectorCrc $o
        $hdrOkArr[$idx] = $h; $crcStored[$idx] = $st; $crcCalc[$idx] = $ca
        $crcOkArr[$idx] = (($st -eq $ca) -or ($st -eq 0))
        $valid[$idx]    = ($h -and $crcOkArr[$idx])
        if (-not $h) { $badHdr++ }
        if ($st -eq 0 -and $ca -ne 0) { $noCrc++ }
        elseif ($st -ne $ca) { $badCrc++ }
    }
}
if ($badHdr -gt ($nSec / 10)) {
    throw "Sector headers do not match the expected layout ($badHdr of $nSec differ). Not an MCZ image?"
}
function Test-Sector([int]$k, [int]$t) {
    if ($k -lt 0 -or $k -ge $SectorsPerTrack -or $t -lt 0 -or $t -ge $Tracks) { return $false }
    return [bool]$valid[(IdxOf $k $t)]
}

# back pointer index (successor lookup for damaged records)
$backMap = @{}
for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        if (-not $valid[(IdxOf $k $t)]) { continue }
        $o  = SecOff $k $t
        $bk = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131])
        if (-not $backMap.ContainsKey($bk)) { $backMap[$bk] = New-Object System.Collections.Generic.List[int] }
        $backMap[$bk].Add((Addr $k $t))
    }
}
function Find-Successor([int]$x) {
    if (-not $backMap.ContainsKey($x)) { return -1 }
    $c = $backMap[$x]
    $starts = @($c | Where-Object { -not $c.Contains($_ - 1) })
    if ($starts.Count -eq 1) { return [int]$starts[0] }
    return -1
}

# --- Allocation map -------------------------------------------------------------------------
# $mapData = the 3 x 128 data bytes of track $MapTrackNo, sectors 0-2
$mapData = New-Object byte[] ($MapSectors * $DataSize)
$mapProblems = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $MapSectors; $i++) {
    $o = SecOff $i $MapTrackNo
    if ($o -lt 0) { throw "Allocation map track $MapTrackNo is outside the image." }
    [Array]::Copy($img, $o + 2, $mapData, $i * $DataSize, $DataSize)
    if (-not $valid[(IdxOf $i $MapTrackNo)]) { $mapProblems.Add("map sector $i/$MapTrackNo is damaged") }
}
$MapBitmapOff = 0x018
$map = [pscustomobject]@{
    Name       = (Get-Printable $mapData 0 24)
    Used       = (Get-Le16 $mapData 0x177)
    Free       = (Get-Le16 $mapData 0x17C)
    Type       = [int]$mapData[0x17B]
}
function Get-AllocBit([int]$k, [int]$t) {
    $b = $mapData[$MapBitmapOff + 4 * $t + ($k -shr 3)]
    $sh = 7 - ($k -band 7)
    return ((($b -shr $sh) -band 1) -eq 1)
}
$bmUsed = 0
for ($t = 0; $t -lt $StatTracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) { if (Get-AllocBit $k $t) { $bmUsed++ } }
}

# --- Descriptor / directory parsing -----------------------------------------------------------
function Parse-DirSector([byte[]]$d) {
    $list = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $DataSize) {
        $b = $d[$i]
        if ($b -eq 0xFF) { break }
        $n = $b -band 0x7F                      # bits 0-6 = name length (max. 32), bit 7 = property S
        if ($n -eq 0 -or $n -gt 32 -or ($i + 1 + $n + 2) -gt $DataSize) { return $null }
        $sb = New-Object System.Text.StringBuilder
        for ($j = 1; $j -le $n; $j++) {
            $c = $d[$i + $j]
            if ($c -lt 0x20 -or $c -gt 0x7E) { return $null }
            [void]$sb.Append([char]$c)
        }
        $list.Add([pscustomobject]@{ Name = $sb.ToString(); Flags = [int]($b -band 0x80); K = [int]$d[$i + 1 + $n]; T = [int]$d[$i + 2 + $n] })
        $i += 3 + $n
    }
    return , $list
}
function Get-TypeLetter([int]$t) {
    if ($t -band 0x80) { return 'P' }
    if ($t -band 0x40) { return 'D' }
    if ($t -band 0x20) { return 'A' }
    if ($t -band 0x10) { return 'B' }
    return '?'
}
function Get-PropLetters([int]$p) {
    $s = ''
    if ($p -band 0x80) { $s += 'W' }
    if ($p -band 0x40) { $s += 'E' }
    if ($p -band 0x20) { $s += 'L' }
    if ($p -band 0x10) { $s += 'S' }
    if ($p -band 0x08) { $s += 'R' }
    if ($p -band 0x04) { $s += 'F' }
    if ($s.Length -eq 0) { $s = '-' }
    return $s
}
function Get-DateText([byte[]]$d, [int]$off) {
    $txt = [Text.Encoding]::ASCII.GetString($d, $off, 6)
    if ($txt -match '^\d{6}$') { return ('{0}-{1}-{2}' -f $txt.Substring(0, 2), $txt.Substring(2, 2), $txt.Substring(4, 2)) }
    return 'invalid'
}
function Get-Segments([byte[]]$d) {
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt 16; $i++) {
        $st = Get-Le16 $d (0x28 + 4 * $i); $ln = Get-Le16 $d (0x2A + 4 * $i)
        if ($st -eq 0xFFFF -or $ln -eq 0) { break }
        $out.Add(('{0:X4}:{1}' -f $st, $ln))
    }
    return , $out
}

# Sectors of a file: walks the record chain from the descriptor (all sectors of each record).
function Get-FileSectors([byte[]]$d) {
    $fra = Addr ([int]$d[8]) ([int]$d[9])
    $cnt = Get-Le16 $d 13
    $rl  = Get-Le16 $d 15
    if ($rl -le 0) { $rl = $DataSize }
    $nsec = [int][math]::Ceiling($rl / $DataSize)
    $secs = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    $cur = $fra; $n = 0; $note = 'OK'
    while ($n -lt $cnt) {
        if ($cur -eq 0xFFFF -or -not (Test-PtrRange $cur)) { $note = "bad pointer at record $($n + 1)"; break }
        if ($seen.ContainsKey($cur)) { $note = "loop at record $($n + 1)"; break }
        $seen[$cur] = $true
        $k = $cur -band 0xFF; $t = $cur -shr 8
        $first = -1
        for ($i = 0; $i -lt $nsec; $i++) {
            $kk = $k + $i; $tt = $t
            while ($kk -ge $SectorsPerTrack) { $kk -= $SectorsPerTrack; $tt++ }
            if ((SecOff $kk $tt) -lt 0) { continue }
            $secs.Add([pscustomobject]@{ K = $kk; T = $tt; Rec = ($n + 1) })
            if ($first -lt 0 -and (Test-Sector $kk $tt)) { $first = SecOff $kk $tt }
        }
        $n++
        if ($n -ge $cnt) { break }
        if ($first -ge 0) { $next = Addr ([int]$img[$first + 132]) ([int]$img[$first + 133]) }
        else { $next = Find-Successor $cur }
        if ($next -eq 0xFFFF) { $note = "chain ends after record $n of $cnt"; break }
        if ($next -lt 0) { $note = "chain broken after damaged record $n of $cnt"; break }
        $cur = $next
    }
    return [pscustomobject]@{ Sectors = $secs; Records = $n; Count = $cnt; RecLen = $rl; Note = $note }
}

# --- Build the file index and the owner table ---------------------------------------------------
$owner = New-Object 'object[]' $nSec          # per sector: [pscustomobject]@{ Name; Role; Rec }
function Set-Owner([int]$k, [int]$t, [string]$name, [string]$role, [int]$rec) {
    $i = IdxOf $k $t
    if ($i -lt 0 -or $i -ge $nSec) { return }
    if ($null -eq $owner[$i]) { $owner[$i] = [pscustomobject]@{ Name = $name; Role = $role; Rec = $rec } }
}
for ($i = 0; $i -lt $MapSectors; $i++) { Set-Owner $i $MapTrackNo 'ALLOCATION MAP' 'map' 0 }

# directory root: sector holding the entry "DIRECTORY" whose descriptor has the D bit and points back to it
function Find-Root {
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            if (-not (Test-Sector $k $t)) { continue }
            $ents = Parse-DirSector (Get-SecData (SecOff $k $t))
            if ($null -eq $ents) { continue }
            foreach ($e in $ents) {
                if ($e.Name -cne 'DIRECTORY') { continue }
                if (-not (Test-Sector $e.K $e.T)) { continue }
                $dd = Get-SecData (SecOff $e.K $e.T)
                if ((($dd[12] -band 0x40) -ne 0) -and ((Addr ([int]$dd[6]) ([int]$dd[7])) -eq (Addr $k $t))) {
                    return [pscustomobject]@{ Desc = $dd; K = $e.K; T = $e.T }
                }
            }
        }
    }
    return $null
}

$entries = New-Object System.Collections.Generic.List[object]
$dirNote = 'OK'
$root = Find-Root
$dirComplete = $false
if ($null -ne $root) {
    Set-Owner $root.K $root.T 'DIRECTORY' 'desc' 0
    $dsec = Get-FileSectors $root.Desc
    $dirComplete = ($dsec.Note -eq 'OK')
    $dirNote = $dsec.Note
    foreach ($s in $dsec.Sectors) {
        Set-Owner $s.K $s.T 'DIRECTORY' 'dir' $s.Rec
        if (Test-Sector $s.K $s.T) {
            $ents = Parse-DirSector (Get-SecData (SecOff $s.K $s.T))
            if ($null -ne $ents) { foreach ($e in $ents) { $entries.Add($e) } }
        }
    }
} else {
    $dirNote = 'DIRECTORY descriptor not found (damaged?)'
}
if (-not $dirComplete) {
    # fallback: scan all intact sectors for directory entries whose descriptor points back to that sector
    $known = @{}
    foreach ($e in $entries) { $known['{0}|{1}/{2}' -f $e.Name, $e.K, $e.T] = $true }
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            if (-not (Test-Sector $k $t)) { continue }
            $ents = Parse-DirSector (Get-SecData (SecOff $k $t))
            if ($null -eq $ents -or $ents.Count -eq 0) { continue }
            foreach ($e in $ents) {
                if (-not (Test-Sector $e.K $e.T)) { continue }
                $dd = Get-SecData (SecOff $e.K $e.T)
                $fra = Addr ([int]$dd[8]) ([int]$dd[9])
                if ((Addr ([int]$dd[6]) ([int]$dd[7])) -ne (Addr $k $t) -or $fra -eq 0xFFFF -or -not (Test-PtrRange $fra)) { continue }
                $key = '{0}|{1}/{2}' -f $e.Name, $e.K, $e.T
                if (-not $known.ContainsKey($key)) {
                    $known[$key] = $true; $entries.Add($e)
                    Set-Owner $k $t 'DIRECTORY' 'dir' 0       # directory sector found by scan
                }
            }
        }
    }
}

$files = New-Object System.Collections.Generic.List[object]
foreach ($e in $entries) {
    $row = [pscustomobject]@{
        Name = $e.Name; K = $e.K; T = $e.T; Desc = $null; Info = $null; DescOk = $false
        Type = '?'; Props = '-'; Records = 0; RecLen = 0; Size = 0; Created = ''; Modified = ''
        Sectors = @(); Note = ''
    }
    if ((SecOff $e.K $e.T) -ge 0 -and (Test-Sector $e.K $e.T)) {
        $d = Get-SecData (SecOff $e.K $e.T)
        $row.Desc = $d; $row.DescOk = $true
        $row.Type = Get-TypeLetter ([int]$d[12]); $row.Props = Get-PropLetters ([int]$d[19])
        $row.Created = Get-DateText $d 24; $row.Modified = Get-DateText $d 32
        if ($e.Name -ceq 'DIRECTORY') {
            $row.Note = 'directory file'
        } else {
            $fs = Get-FileSectors $d
            $row.Info = $fs; $row.Records = $fs.Count; $row.RecLen = $fs.RecLen; $row.Note = $fs.Note
            $row.Sectors = $fs.Sectors.ToArray()
            $last = Get-Le16 $d 22
            if ($last -le 0 -or $last -gt $fs.RecLen) { $last = $fs.RecLen }
            if ($fs.Count -gt 0) { $row.Size = ($fs.Count - 1) * $fs.RecLen + $last }
            foreach ($s in $fs.Sectors) { Set-Owner $s.K $s.T $e.Name 'data' $s.Rec }
        }
    } else {
        $row.Note = 'descriptor sector damaged'
    }
    Set-Owner $e.K $e.T $e.Name 'desc' 0
    $files.Add($row)
}

function Get-OwnerText([int]$k, [int]$t) {
    $o = $owner[(IdxOf $k $t)]
    if ($null -eq $o) { return '-' }
    switch ($o.Role) {
        'map'  { return 'allocation map' }
        'desc' { return ('{0} (descriptor)' -f $o.Name) }
        'dir'  { return ('{0} (directory sector)' -f $o.Name) }
        default { return ('{0} (record {1})' -f $o.Name, $o.Rec) }
    }
}

# --- Output helpers -----------------------------------------------------------------------------
function Show-HexDump([byte[]]$b, [int]$from, [int]$len, [int]$base = 0) {
    for ($i = 0; $i -lt $len; $i += 16) {
        $n = [math]::Min(16, $len - $i)
        $hex = New-Object System.Text.StringBuilder
        for ($j = 0; $j -lt 16; $j++) {
            if ($j -lt $n) { [void]$hex.Append(('{0:X2} ' -f $b[$from + $i + $j])) } else { [void]$hex.Append('   ') }
            if ($j -eq 7) { [void]$hex.Append(' ') }
        }
        Write-Host ('  {0:X4}: {1} |{2}|' -f ($base + $i), $hex.ToString(), (Get-Printable $b ($from + $i) $n))
    }
}

function Get-DescriptorLines([byte[]]$d) {
    $typ = [int]$d[12]
    $L = New-Object System.Collections.Generic.List[string]
    $L.Add(('Directory sector : {0}' -f (Format-Ptr (Addr ([int]$d[6]) ([int]$d[7])))))
    $L.Add(('First / last rec : {0} / {1}' -f (Format-Ptr (Addr ([int]$d[8]) ([int]$d[9]))), (Format-Ptr (Addr ([int]$d[10]) ([int]$d[11])))))
    $L.Add(('Type            : 0x{0:X2} = {1}, subtype {2}' -f $typ, (Get-TypeLetter $typ), ($typ -band 0x0F)))
    $L.Add(('Records         : {0} x {1} bytes (block length {2}), bytes in last record {3}' -f (Get-Le16 $d 13), (Get-Le16 $d 15), (Get-Le16 $d 17), (Get-Le16 $d 22)))
    $L.Add(('Properties      : 0x{0:X2} = {1}' -f [int]$d[19], (Get-PropLetters ([int]$d[19]))))
    $L.Add(('Entry point     : {0:X4}' -f (Get-Le16 $d 20)))
    $L.Add(('Created / modif.: {0} / {1} (YY-MM-DD)' -f (Get-DateText $d 24), (Get-DateText $d 32)))
    $seg = Get-Segments $d
    if ($seg.Count -gt 0) { $L.Add('Segments        : ' + ($seg -join ' ')) }
    if ($typ -band 0x80) {
        $L.Add(('LOW/HIGH/STACK  : {0:X4} / {1:X4} / {2:X4}' -f (Get-Le16 $d 0x7A), (Get-Le16 $d 0x7C), (Get-Le16 $d 0x7E)))
    }
    return , $L
}

# --- Commands -----------------------------------------------------------------------------------
$script:CurK = -1
$script:CurT = -1

function Parse-Address([string[]]$a) {
    $txt = ($a -join ' ').Trim()
    if ($txt -match '^(\S+)\s*[/ ,]\s*(\S+)$') { $k = [int]$Matches[1]; $t = [int]$Matches[2] }
    else { throw 'Give the address as "<sector> <track>" or "<sector>/<track>".' }
    if ($k -lt 0 -or $k -ge $SectorsPerTrack -or $t -lt 0 -or $t -ge $Tracks) {
        throw ("Address {0}/{1} is outside the disk (sector 0-{2}, track 0-{3})." -f $k, $t, ($SectorsPerTrack - 1), ($Tracks - 1))
    }
    return @($k, $t)
}

function Get-BitText([int]$k, [int]$t) { if (Get-AllocBit $k $t) { return 'used' } else { return 'free' } }

# TRKMAP: one nibble per track; the high nibble of a byte belongs to the even track, the low nibble to the odd one
function Get-TrkMapValue([int]$t) {
    $b = $mapData[0x150 + ($t -shr 1)]
    if (($t -band 1) -eq 0) { return (($b -shr 4) -band 0x0F) }
    return ($b -band 0x0F)
}
function Get-TrkMapName([int]$v) {
    switch ($v) {
        0x0F { return 'DIRECTORY TRACK UNAVAILABLE' }
        0x08 { return 'SYSTEM TRACKS UNAVAILABLE' }
        0x07 { return 'UNALLOCATED SINGLE SECTOR TRACKS' }
        0x03 { return 'initial value (meaning not commented in the source)' }
        default { return 'unknown' }
    }
}

function Cmd-Info {
    $freeBm = $statSec - $bmUsed
    Write-Host ('Image            : {0}' -f $Image)
    Write-Host ('Size             : {0} bytes, {1} tracks x {2} sectors x {3} bytes' -f $img.Length, $Tracks, $SectorsPerTrack, $SectorSize)
    Write-Host ('Allocation map   : track {0}, sectors 0-{1}' -f $MapTrackNo, ($MapSectors - 1))
    foreach ($m in $mapProblems) { Out-Color "  WARNING: $m" 'Yellow' }
    Write-Host ('Disk name (DSKID): "{0}"' -f $map.Name.TrimEnd('.', ' '))
    Write-Host ('  raw            : {0}' -f (($mapData[0..23] | ForEach-Object { '{0:X2}' -f $_ }) -join ' '))
    Write-Host ('Quarter tracks used (0x179-0x17A): {0}' -f (Get-Le16 $mapData 0x179))
    Write-Host ('Unallocated tracks  (0x17B)      : {0} (0x{0:X2})' -f $map.Type)
    $ok1 = if ($map.Used -eq $bmUsed) { 'matches bitmap' } else { "DIFFERS from bitmap ($bmUsed)" }
    $ok2 = if ($map.Free -eq $freeBm) { 'matches bitmap' } else { "DIFFERS from bitmap ($freeBm)" }
    Write-Host ('Used sectors     : {0}  ({1})' -f $map.Used, $ok1)
    Write-Host ('Free sectors     : {0}  ({1})' -f $map.Free, $ok2)
    Write-Host ('Used + free      : {0} (statistics cover {1} sectors, tracks 0-{2})' -f ($map.Used + $map.Free), $statSec, ($StatTracks - 1))
    Write-Host 'TRKMAP (0x150-0x176, one nibble per track):'
    $t = 0
    while ($t -lt $Tracks) {
        $v = Get-TrkMapValue $t; $e = $t
        while (($e + 1) -lt $Tracks -and (Get-TrkMapValue ($e + 1)) -eq $v) { $e++ }
        $range = if ($e -eq $t) { "track $t" } else { "tracks $t-$e" }
        Write-Host ('  {0,-14} {1:X}  {2}' -f $range, $v, (Get-TrkMapName $v))
        $t = $e + 1
    }
    Write-Host ('Sectors          : {0} headers wrong, {1} CRC errors, {2} with CRC 0000 (not recorded, treated as OK)' -f $badHdr, $badCrc, $noCrc)
    Write-Host ('Directory        : {0}; {1} entries' -f $dirNote, $entries.Count)
}

function Get-MapChar([int]$k, [int]$t, [string]$mode) {
    $idx = IdxOf $k $t
    $used = Get-AllocBit $k $t
    # map view: error only if the sector/track header is wrong or the stored CRC is wrong and not 0000
    $dmg  = -not $valid[$idx]
    $o = $owner[$idx]
    if ($mode -eq 'alloc') {
        if ($dmg) { return @('x', 'Red') }
        if ($used) { return @('#', 'Yellow') }
        return @('.', 'DarkGray')
    }
    if ($null -ne $o) {
        if (-not $used) { return @('!', 'Magenta') }
        switch ($o.Role) {
            'map'  { return @('A', 'White') }
            'desc' { return @('d', 'Cyan') }
            'dir'  { return @('R', 'Blue') }
            default { if ($dmg) { return @('x', 'Red') } else { return @('f', 'Green') } }
        }
    }
    if ($dmg) { return @('x', 'Red') }
    if ($used) { return @('#', 'Yellow') }
    return @('.', 'DarkGray')
}

function Cmd-Map([string]$mode) {
    if (-not $mode) { $mode = 'alloc' }
    if ($mode -notin 'alloc', 'owner') { throw 'map [alloc|owner]' }
    Write-Host ('      ' + ((0..($SectorsPerTrack - 1) | ForEach-Object { '{0}' -f ($_ % 10) }) -join ''))
    for ($t = 0; $t -lt $Tracks; $t++) {
        Out-Color ('{0,3}   ' -f $t) '' -NoNewLine
        $u = 0
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            $c = Get-MapChar $k $t $mode
            if (Get-AllocBit $k $t) { $u++ }
            Out-Color $c[0] $c[1] -NoNewLine
        }
        Write-Host ('  {0,2} used' -f $u)
    }
    if ($mode -eq 'alloc') { Write-Host 'Legend: # used  . free  x damaged sector (header wrong, or stored CRC wrong and not 0000)' }
    else { Write-Host 'Legend: d descriptor  f file data  R directory  A allocation map  # used but no owner found  ! owned but marked free  . free  x damaged (see above), no owner' }
}

function Show-SectorLine([int]$k, [int]$t) {
    $o = SecOff $k $t; $idx = IdxOf $k $t
    $pb = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131])
    $pf = Addr ([int]$img[$o + 132]) ([int]$img[$o + 133])
    $res = if ($valid[$idx]) { 'OK' } else { 'DAMAGED' }
    Write-Host ('{0,2}/{1,-2} hdr {2:X2}{3:X2} {4,-3} back {5,-6} fwd {6,-6} crc {7:X4}/{8:X4} {9,-8} {10,-4} {11}' -f `
        $k, $t, $img[$o], $img[$o + 1], $(if ($hdrOkArr[$idx]) { 'ok' } else { 'BAD' }), (Format-Ptr $pb), (Format-Ptr $pf), `
        $crcStored[$idx], $crcCalc[$idx], $res, (Get-BitText $k $t), (Get-OwnerText $k $t))
}

function Cmd-Track([string[]]$a) {
    if ($a.Count -lt 1) { throw 'track <t>' }
    $t = [int]$a[0]
    if ($t -lt 0 -or $t -ge $Tracks) { throw "Track must be 0-$($Tracks - 1)." }
    $v = Get-TrkMapValue $t
    Write-Host ('Track {0}: TRKMAP {1:X} = {2}' -f $t, $v, (Get-TrkMapName $v))
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) { Show-SectorLine $k $t }
}

# sector <s> <t> [n]  or  sector <s>/<t> [n]: show n consecutive sectors (default 1) in track/sector order
function Cmd-Sector([string[]]$a) {
    $tok = @($a | Where-Object { $_ -ne '' })
    $n = 1
    if ($tok.Count -ge 1 -and $tok[0] -match '[/,]') {
        if ($tok.Count -ge 2) { $n = [int]$tok[1] }
        $ad = Parse-Address @($tok[0])
    } else {
        if ($tok.Count -ge 3) { $n = [int]$tok[2]; $ad = Parse-Address @($tok[0], $tok[1]) }
        else { $ad = Parse-Address $tok }
    }
    if ($n -lt 1) { throw 'The sector count n must be at least 1.' }
    $first = IdxOf $ad[0] $ad[1]
    $last  = [math]::Min($first + $n - 1, $nSec - 1)
    for ($i = $first; $i -le $last; $i++) {
        if ($i -gt $first) { Write-Host '' }
        Show-SectorDetail ($i % $SectorsPerTrack) ([int][math]::Floor($i / $SectorsPerTrack))
    }
    if ($first + $n - 1 -gt $nSec - 1) { Write-Host ('(end of the disk after {0} sector(s))' -f ($last - $first + 1)) }
}

function Show-SectorDetail([int]$k, [int]$t) {
    $script:CurK = $k; $script:CurT = $t
    $o = SecOff $k $t; $idx = IdxOf $k $t
    $pb = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131])
    $pf = Addr ([int]$img[$o + 132]) ([int]$img[$o + 133])
    Write-Host ('Sector {0}/{1}   image offset 0x{2:X}   linear index {3}' -f $k, $t, $o, $idx)
    $hc = if ($hdrOkArr[$idx]) { 'OK' } else { ('BAD, expected {0:X2} {1:X2}' -f (0x80 -bor $k), $t) }
    Write-Host ('Header   : {0:X2} {1:X2}  {2}' -f $img[$o], $img[$o + 1], $hc)
    $pr = if ((Test-PtrRange $pb) -and (Test-PtrRange $pf)) { 'in range' } else { 'OUT OF RANGE' }
    Write-Host ('Pointers : back {0}, forward {1}  ({2})' -f (Format-Ptr $pb), (Format-Ptr $pf), $pr)
    $cc = if ($crcStored[$idx] -eq 0 -and $crcCalc[$idx] -ne 0) { 'not recorded (0000), treated as OK' } elseif ($crcOkArr[$idx]) { 'OK' } else { 'BAD' }
    Write-Host ('CRC      : stored {0:X4}, calculated {1:X4}  {2}' -f $crcStored[$idx], $crcCalc[$idx], $cc)
    Write-Host ('Bitmap   : {0}' -f (Get-BitText $k $t))
    Write-Host ('Owner    : {0}' -f (Get-OwnerText $k $t))
    Write-Host 'Data:'
    Show-HexDump $img ($o + 2) $DataSize 0
    $d = Get-SecData $o
    $ow = $owner[$idx]
    if ($null -ne $ow -and $ow.Role -eq 'desc' -and $ow.Name -cne 'ALLOCATION MAP') {
        Write-Host 'Interpretation: file descriptor'
        foreach ($l in (Get-DescriptorLines $d)) { Write-Host "  $l" }
    } else {
        $ents = Parse-DirSector $d
        if ($null -ne $ents -and $ents.Count -gt 0 -and $d[0] -ne 0) {
            Write-Host 'Interpretation: directory sector'
            foreach ($e in $ents) { Write-Host ('  {0,-24} descriptor {1}/{2}{3}' -f $e.Name, $e.K, $e.T, $(if ($e.Flags -band 0x80) { '  [S]' } else { '' })) }
        }
    }
}

function Cmd-Step([bool]$forward) {
    if ($script:CurK -lt 0) { throw 'No current sector. Use "sector <s> <t>" first.' }
    $o = SecOff $script:CurK $script:CurT
    if ($forward) { $p = Addr ([int]$img[$o + 132]) ([int]$img[$o + 133]) } else { $p = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131]) }
    if ($p -eq 0xFFFF) { Write-Host 'End of chain (pointer FFFF).'; return }
    if (-not (Test-PtrRange $p)) { throw ('Pointer {0:X4} is outside the disk.' -f $p) }
    Cmd-Sector @(('{0}/{1}' -f ($p -band 0xFF), ($p -shr 8)))
}

function Cmd-Ls {
    Write-Host ('{0,-22} T {1,-4} {2,5} {3,5} {4,7}  {5,-8} {6,-8} {7,-7} {8}' -f 'Name', 'Prop', 'Recs', 'RecL', 'Size', 'Created', 'Modified', 'Desc', 'Chain')
    foreach ($f in ($files | Sort-Object Name)) {
        Write-Host ('{0,-22} {1} {2,-4} {3,5} {4,5} {5,7}  {6,-8} {7,-8} {8,-7} {9}' -f `
            $f.Name, $f.Type, $f.Props, $f.Records, $f.RecLen, $f.Size, $f.Created, $f.Modified, ('{0}/{1}' -f $f.K, $f.T), $f.Note)
    }
    Write-Host ('{0} entries. Directory: {1}' -f $files.Count, $dirNote)
}

function Find-File([string]$name) {
    $m = @($files | Where-Object { $_.Name -ieq $name })
    if ($m.Count -eq 0) { $m = @($files | Where-Object { $_.Name -ilike $name }) }
    if ($m.Count -eq 0) { throw "No file matches '$name'." }
    return $m
}

function Cmd-File([string]$name) {
    if (-not $name) { throw 'file <name>' }
    foreach ($f in (Find-File $name)) {
        Write-Host ('File {0}   descriptor {1}/{2}   {3}' -f $f.Name, $f.K, $f.T, $f.Note)
        if (-not $f.DescOk) { Out-Color '  descriptor sector is damaged' 'Red'; continue }
        foreach ($l in (Get-DescriptorLines $f.Desc)) { Write-Host "  $l" }
        if ($f.Sectors.Count -gt 0) {
            Write-Host ('  Sectors ({0}): sector/track [bitmap, state]; record number changes mark record starts' -f $f.Sectors.Count)
            $prevRec = 0
            foreach ($s in $f.Sectors) {
                $flag = ''
                if (-not (Get-AllocBit $s.K $s.T)) { $flag += ' FREE-IN-BITMAP' }
                if (-not (Test-Sector $s.K $s.T)) { $flag += ' DAMAGED' }
                $mark = if ($s.Rec -ne $prevRec) { "rec $($s.Rec): " } else { '        ' }
                Write-Host ('    {0}{1}/{2}{3}' -f $mark, $s.K, $s.T, $flag)
                $prevRec = $s.Rec
            }
        }
    }
}

function Cmd-Owner([string[]]$a) {
    $ad = Parse-Address $a
    Write-Host ('{0}/{1}: bitmap {2}, owner {3}' -f $ad[0], $ad[1], (Get-BitText $ad[0] $ad[1]), (Get-OwnerText $ad[0] $ad[1]))
}

function Cmd-Find([string[]]$a) {
    if ($a.Count -lt 1) { throw 'find <text>   or   find hex <bytes>' }
    if ($a[0] -ieq 'hex') {
        $h = ($a[1..($a.Count - 1)] -join '') -replace '[^0-9A-Fa-f]', ''
        if ($h.Length -eq 0 -or ($h.Length % 2) -ne 0) { throw 'Give an even number of hex digits.' }
        $sb = New-Object System.Text.StringBuilder
        for ($i = 0; $i -lt $h.Length; $i += 2) { [void]$sb.Append([char][Convert]::ToInt32($h.Substring($i, 2), 16)) }
        $pat = $sb.ToString(); $cmp = [StringComparison]::Ordinal
    } else {
        $pat = ($a -join ' '); $cmp = [StringComparison]::OrdinalIgnoreCase
    }
    $hits = 0
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            $o = SecOff $k $t
            $s = $Latin1.GetString($img, $o + 2, $DataSize)
            $p = 0
            while (($p = $s.IndexOf($pat, $p, $cmp)) -ge 0) {
                $hits++
                $ctx = Get-Printable $img ($o + 2 + [math]::Max(0, $p - 8)) ([math]::Min(32, $DataSize - [math]::Max(0, $p - 8)))
                Write-Host ('{0,2}/{1,-2} offset 0x{2:X2}  {3,-30} |{4}|' -f $k, $t, $p, (Get-OwnerText $k $t), $ctx)
                $p++
                if ($hits -ge 200) { Write-Host '200 hits, stopping.'; return }
            }
        }
    }
    Write-Host "$hits hits (patterns that span two sectors are not found)."
}

function Cmd-Check {
    $problems = 0
    Write-Host '--- Statistics vs. bitmap ---'
    $freeBm = $statSec - $bmUsed
    if ($map.Used -eq $bmUsed -and $map.Free -eq $freeBm) { Out-Color ('OK    used {0} / free {1} agree with the bitmap' -f $map.Used, $map.Free) 'Green' }
    else { Out-Color ('DIFF  statistics used {0} / free {1}, bitmap used {2} / free {3}' -f $map.Used, $map.Free, $bmUsed, $freeBm) 'Yellow'; $problems++ }
    if (($map.Used + $map.Free) -ne $statSec) { Out-Color ('DIFF  used + free = {0}, statistics should cover {1} sectors' -f ($map.Used + $map.Free), $statSec) 'Yellow'; $problems++ }
    foreach ($m in $mapProblems) { Out-Color "DIFF  $m" 'Yellow'; $problems++ }

    Write-Host '--- Bitmap vs. files ---'
    $ownedFree = New-Object System.Collections.Generic.List[string]
    $usedNoOwner = @{}
    $nUsedNoOwner = 0
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            $has = $null -ne $owner[(IdxOf $k $t)]
            $bit = Get-AllocBit $k $t
            if ($has -and -not $bit) { $ownedFree.Add(('{0}/{1} ({2})' -f $k, $t, (Get-OwnerText $k $t))) }
            if ($bit -and -not $has) {
                $nUsedNoOwner++
                if (-not $usedNoOwner.ContainsKey($t)) { $usedNoOwner[$t] = New-Object System.Collections.Generic.List[int] }
                $usedNoOwner[$t].Add($k)
            }
        }
    }
    if ($ownedFree.Count -eq 0) { Out-Color 'OK    every sector owned by a file or the map is marked used' 'Green' }
    else {
        Out-Color ('DIFF  {0} sectors belong to a file but are marked free:' -f $ownedFree.Count) 'Yellow'; $problems++
        foreach ($s in ($ownedFree | Select-Object -First 40)) { Write-Host "      $s" }
        if ($ownedFree.Count -gt 40) { Write-Host '      ...' }
    }
    if ($nUsedNoOwner -eq 0) { Out-Color 'OK    no used sector without owner' 'Green' }
    else {
        Out-Color ('INFO  {0} sectors are marked used but no file in the directory owns them (deleted files, reserved/boot area, lost chains):' -f $nUsedNoOwner) 'Yellow'
        foreach ($t in ($usedNoOwner.Keys | Sort-Object)) { Write-Host ('      track {0,2}: sectors {1}' -f $t, (Format-Ranges $usedNoOwner[$t].ToArray())) }
    }

    Write-Host '--- Sector integrity ---'
    $dmg = New-Object System.Collections.Generic.List[string]
    $dmgOwned = @{}
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            if ($valid[(IdxOf $k $t)]) { continue }
            $dmg.Add("$k/$t")
            $ow = $owner[(IdxOf $k $t)]
            if ($null -ne $ow) { $dmgOwned[$ow.Name] = $true }
        }
    }
    if ($dmg.Count -eq 0) { Out-Color 'OK    all sectors have a correct header and CRC' 'Green' }
    else {
        Out-Color ('DIFF  {0} damaged sectors (header or CRC wrong): {1}' -f $dmg.Count, (($dmg | Select-Object -First 30) -join ' ') + $(if ($dmg.Count -gt 30) { ' ...' } else { '' })) 'Yellow'; $problems++
        if ($dmgOwned.Count -gt 0) { Write-Host ('      affected files: {0}' -f (($dmgOwned.Keys | Sort-Object) -join ', ')) }
    }
    Write-Host '--- Files ---'
    $badFiles = @($files | Where-Object { $_.Note -ne 'OK' -and $_.Note -ne 'directory file' })
    if ($badFiles.Count -eq 0) { Out-Color ('OK    {0} entries, all record chains complete' -f $files.Count) 'Green' }
    else {
        foreach ($f in $badFiles) { Out-Color ('DIFF  {0}: {1}' -f $f.Name, $f.Note) 'Yellow'; $problems++ }
    }
    Write-Host ('Result: {0} finding(s) that differ.' -f $problems)
}

# Decode a descriptor record field by field. Argument: sector address (<s> <t> | <s>/<t>) or a file name.
function Cmd-Desc([string[]]$a) {
    if ($a.Count -lt 1) { throw 'desc <s> <t>   or   desc <file name>' }
    $txt = ($a -join ' ').Trim()
    $isAddr = ($txt -match '^(0x[0-9a-fA-F]+|\d+)\s*[/ ,]\s*(0x[0-9a-fA-F]+|\d+)$')
    if ($isAddr) {
        $ad = Parse-Address $a
        $k = $ad[0]; $t = $ad[1]; $fname = ''
    } else {
        $f = @(Find-File $txt)[0]
        $k = $f.K; $t = $f.T; $fname = $f.Name
    }
    $o = SecOff $k $t
    $d = Get-SecData $o
    $script:CurK = $k; $script:CurT = $t
    $title = if ($fname) { " ($fname)" } else { '' }
    Write-Host ('Descriptor record at {0}/{1}{2}' -f $k, $t, $title)
    if (-not (Test-Sector $k $t)) { Out-Color '  WARNING: this sector is damaged (header or CRC wrong); the values may be wrong.' 'Yellow' }

    $typ = [int]$d[12]; $prop = [int]$d[19]
    $fra = Addr ([int]$d[8]) ([int]$d[9]); $lra = Addr ([int]$d[10]) ([int]$d[11])
    $dsa = Addr ([int]$d[6]) ([int]$d[7])
    $typeBits = @()
    if ($typ -band 0x80) { $typeBits += 'P procedure' }
    if ($typ -band 0x40) { $typeBits += 'D directory' }
    if ($typ -band 0x20) { $typeBits += 'A ASCII' }
    if ($typ -band 0x10) { $typeBits += 'B binary' }
    $propBits = @()
    if ($prop -band 0x80) { $propBits += 'W write protected' }
    if ($prop -band 0x40) { $propBits += 'E erase protected' }
    if ($prop -band 0x20) { $propBits += 'L locked attributes' }
    if ($prop -band 0x10) { $propBits += 'S secret' }
    if ($prop -band 0x08) { $propBits += 'R random access' }
    if ($prop -band 0x04) { $propBits += 'F force load' }
    if ($prop -band 0x03) { $propBits += 'reserved bits set' }
    $rows = @(
        @('0x00-0x03', 'Reserved',               ('{0:X2} {1:X2} {2:X2} {3:X2}' -f $d[0], $d[1], $d[2], $d[3]), ''),
        @('0x04-0x05', 'File ID',                ('{0:X2} {1:X2}' -f $d[4], $d[5]), ''),
        @('0x06-0x07', 'Directory sector',       ('{0:X2} {1:X2}' -f $d[6], $d[7]), (Format-Ptr $dsa)),
        @('0x08-0x09', 'First record (FRA)',     ('{0:X2} {1:X2}' -f $d[8], $d[9]), (Format-Ptr $fra)),
        @('0x0A-0x0B', 'Last record (LRA)',      ('{0:X2} {1:X2}' -f $d[10], $d[11]), (Format-Ptr $lra)),
        @('0x0C',      'Type / subtype',         ('{0:X2}' -f $d[12]), ('{0}; subtype {1}' -f ($(if ($typeBits.Count) { $typeBits -join ', ' } else { 'no type bit' })), ($typ -band 0x0F))),
        @('0x0D-0x0E', 'Record count',           ('{0:X2} {1:X2}' -f $d[13], $d[14]), "$(Get-Le16 $d 13)"),
        @('0x0F-0x10', 'Record length',          ('{0:X2} {1:X2}' -f $d[15], $d[16]), ('{0} bytes = {1} sector(s)' -f (Get-Le16 $d 15), [math]::Ceiling((Get-Le16 $d 15) / $DataSize))),
        @('0x11-0x12', 'Block length',            ('{0:X2} {1:X2}' -f $d[17], $d[18]), "$(Get-Le16 $d 17)"),
        @('0x13',      'Properties',             ('{0:X2}' -f $d[19]), ('{0}: {1}' -f (Get-PropLetters $prop), ($(if ($propBits.Count) { $propBits -join ', ' } else { 'none' })))),
        @('0x14-0x15', 'Entry point',            ('{0:X2} {1:X2}' -f $d[20], $d[21]), ('{0:X4}' -f (Get-Le16 $d 20))),
        @('0x16-0x17', 'Bytes in last record',   ('{0:X2} {1:X2}' -f $d[22], $d[23]), "$(Get-Le16 $d 22)"),
        @('0x18-0x1F', 'Creation date',          (($d[24..31] | ForEach-Object { '{0:X2}' -f $_ }) -join ' '), ('"{0}" -> {1}' -f (Get-Printable $d 24 6), (Get-DateText $d 24))),
        @('0x20-0x27', 'Modification date',      (($d[32..39] | ForEach-Object { '{0:X2}' -f $_ }) -join ' '), ('"{0}" -> {1}' -f (Get-Printable $d 32 6), (Get-DateText $d 32)))
    )
    Write-Host ('  {0,-10} {1,-22} {2,-26} {3}' -f 'Offset', 'Field', 'Raw', 'Value')
    foreach ($r in $rows) { Write-Host ('  {0,-10} {1,-22} {2,-26} {3}' -f $r[0], $r[1], $r[2], $r[3]) }

    $seg = Get-Segments $d
    if ($seg.Count -gt 0 -or ($typ -band 0x80)) {
        Write-Host ('  0x28-0x67  Memory segments (start:length)  {0}' -f $(if ($seg.Count) { $seg -join ' ' } else { '(none)' }))
        Write-Host ('  0x7A-0x7F  LOW {0:X4}  HIGH {1:X4}  STACK {2:X4}' -f (Get-Le16 $d 0x7A), (Get-Le16 $d 0x7C), (Get-Le16 $d 0x7E))
    }
    Write-Host '  User area 0x28-0x7F (hex dump):'
    Show-HexDump $d 0x28 0x58 0x28

    Write-Host 'Checks:'
    $ok = { param($t) Out-Color "  OK    $t" 'Green' }
    $bad = { param($t) Out-Color "  DIFF  $t" 'Yellow' }
    if ($typeBits.Count -eq 1) { & $ok 'exactly one type bit is set' } else { & $bad 'type byte has no or several type bits (is this a descriptor?)' }
    foreach ($n in @(@('directory sector', $dsa), @('first record', $fra), @('last record', $lra))) {
        if ($n[1] -ne 0xFFFF -and (Test-PtrRange $n[1])) { & $ok ('{0} pointer is inside the disk' -f $n[0]) } else { & $bad ('{0} pointer {1} is not a valid address' -f $n[0], (Format-Ptr $n[1])) }
    }
    if ($fra -ne 0xFFFF -and (Test-PtrRange $fra) -and (Test-Sector ($fra -band 0xFF) ($fra -shr 8))) {
        $fo = SecOff ($fra -band 0xFF) ($fra -shr 8)
        $bp = Addr ([int]$img[$fo + 130]) ([int]$img[$fo + 131])
        if ($bp -eq (Addr $k $t)) { & $ok 'back pointer of the first record points to this descriptor' }
        else { & $bad ('back pointer of the first record is {0}, expected {1}' -f (Format-Ptr $bp), (Format-Ptr (Addr $k $t))) }
    } else { & $bad 'first record is not readable, back pointer not checked' }
    if ((Test-PtrRange $dsa) -and $dsa -ne 0xFFFF -and (Test-Sector ($dsa -band 0xFF) ($dsa -shr 8))) {
        $ents = Parse-DirSector (Get-SecData (SecOff ($dsa -band 0xFF) ($dsa -shr 8)))
        $hit = $null
        if ($null -ne $ents) { $hit = @($ents | Where-Object { $_.K -eq $k -and $_.T -eq $t }) | Select-Object -First 1 }
        if ($null -ne $hit) { & $ok ('directory sector {0} holds the entry "{1}"{2}' -f (Format-Ptr $dsa), $hit.Name, $(if ($hit.Flags -band 0x80) { ' (S bit set)' } else { '' })) }
        else { & $bad ('directory sector {0} has no entry pointing to this descriptor' -f (Format-Ptr $dsa)) }
    } else { & $bad 'directory sector is not readable' }
    if ((Get-DateText $d 24) -eq 'invalid') { & $bad 'creation date is not a valid YYMMDD' } else { & $ok 'creation date is valid' }
    if ((Get-DateText $d 32) -eq 'invalid') { & $bad 'modification date is not a valid YYMMDD' } else { & $ok 'modification date is valid' }
    $ow = $owner[(IdxOf $k $t)]
    if ($null -ne $ow -and $ow.Role -eq 'desc') { & $ok ('this sector is the descriptor of "{0}" according to the directory' -f $ow.Name) }
    else { & $bad 'no directory entry in this image points to this sector' }
    $cnt = Get-Le16 $d 13
    if ($fname -and $fname -cne 'DIRECTORY') {
        $fe = @($files | Where-Object { $_.K -eq $k -and $_.T -eq $t })[0]
        if ($null -ne $fe -and $fe.Note -eq 'OK') { & $ok ('record chain complete ({0} records, {1} sectors)' -f $cnt, $fe.Sectors.Count) }
        elseif ($null -ne $fe) { & $bad ('record chain: {0}' -f $fe.Note) }
    }
}

function Show-Help {
    Write-Host @'
info                       disk name, type, statistics, bitmap totals, TRKMAP, map sector state
map [alloc|owner]          grid of all sectors (default alloc)
track <t>                  all sectors of a track with pointers, CRC, bitmap bit and owner
sector <s> <t> [n]         n sectors from <s>/<t> (default 1) with hex dump and interpretation
next | prev                follow forward / back pointer of the current sector
ls                         directory listing
file <name>                descriptor and sector chain of a file (wildcards * ? allowed)
desc <s> <t> | <name>      decode a descriptor record field by field and check it
owner <s> <t>              owner of a sector
find <text>                search ASCII text in all sectors;  find hex 1A2B3C  searches bytes
check                      cross-check statistics, bitmap, files, CRCs
help, quit
'@
}

function Invoke-Line([string]$line) {
    $line = $line.Trim()
    if (-not $line) { return $true }
    $parts = @($line -split '\s+')
    $cmd = $parts[0].ToLowerInvariant()
    $rest = @()
    if ($parts.Count -gt 1) { $rest = @($parts[1..($parts.Count - 1)]) }
    try {
        switch ($cmd) {
            { $_ -in 'q', 'quit', 'exit' } { return $false }
            { $_ -in 'h', 'help', '?' }    { Show-Help }
            'info'   { Cmd-Info }
            'map'    { Cmd-Map $(if ($rest.Count) { $rest[0].ToLowerInvariant() } else { '' }) }
            { $_ -in 't', 'track' }        { Cmd-Track $rest }
            { $_ -in 's', 'sector' }       { Cmd-Sector $rest }
            { $_ -in 'n', 'next' }         { Cmd-Step $true }
            { $_ -in 'p', 'prev' }         { Cmd-Step $false }
            { $_ -in 'ls', 'dir' }         { Cmd-Ls }
            'file'   { Cmd-File ($rest -join ' ') }
            { $_ -in 'desc', 'descriptor' } { Cmd-Desc $rest }
            'owner'  { Cmd-Owner $rest }
            'find'   { Cmd-Find $rest }
            'check'  { Cmd-Check }
            default  { Write-Host "Unknown command '$cmd'. Type help." }
        }
    } catch {
        Write-Host ('Error: ' + $_.Exception.Message) -ForegroundColor Red
    }
    return $true
}

# --- Main ---------------------------------------------------------------------------------------
if ($Command) {
    foreach ($l in ($Command -split ';')) {
        if (-not (Invoke-Line $l)) { break }
    }
    if (-not $Interactive) { return }
}

Write-Host ('MCZ Sector Explorer - {0}' -f (Split-Path -Leaf $Image))
Write-Host ('Disk "{0}", {1} used / {2} free sectors, {3} directory entries. Type "help".' -f $map.Name.TrimEnd('.', ' '), $map.Used, $map.Free, $files.Count)
Write-Host ('Allocation map read from track {0}, sectors 0-{1}.' -f $MapTrackNo, ($MapSectors - 1))
if (($map.Used + $map.Free) -ne $statSec -or $map.Used -ne $bmUsed) {
    Out-Color ('WARNING: the map on track {0} does not look like an allocation map (used {1} + free {2} <> {3} sectors, bitmap has {4} used). Wrong -MapTrack?' -f $MapTrackNo, $map.Used, $map.Free, $statSec, $bmUsed) 'Yellow'
}
while ($true) {
    $line = Read-Host 'mcz'
    if ($null -eq $line) { break }
    if (-not (Invoke-Line $line)) { break }
}
