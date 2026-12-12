<#
.SYNOPSIS
    Extracts files and their metadata from a Zilog MCZ floppy disk image (RIO/ZDOS file system).

.DESCRIPTION
    Image layout (determined from 13-3001-03_MCZ-PDS_RIO_2-2.MCZ and 13-3208-02_RIO_COMMANDS_SOURCE_1_OF_2.MCZ):
      - 77 tracks x 32 sectors x 136 bytes = 335104 bytes, stored in track/sector order
      - sector = 1 byte sector number (high bit set) + 1 byte track number + 128 data bytes
                 + 2 byte back pointer + 2 byte forward pointer + 2 byte CRC
      - CRC = CRC-16, polynomial 0x8005, initial value 0, MSB first, stored big endian; it covers the
        134 bytes before it (header, data, back and forward pointer)
      - pointers are always (sector, track); 0xFF,0xFF marks the end of a chain
      - files are doubly linked chains of records (1 to 8 physically consecutive sectors per record)
      - every file has a descriptor record (1 sector); the directory "DIRECTORY" is itself a file made of
        128 byte records holding entries [length+S bit][name][sector][track], terminated by 0xFF

    Descriptor (offsets into the 128 data bytes, multi-byte values little endian; field order and
    meaning according to the Z80-RIO / UDOS manuals, offsets verified against the images):
      0x04-0x05  file ID
      0x06-0x07  address of the directory sector that holds the entry
      0x08-0x09  first record (FRA)             0x0A-0x0B  last record (LRA)
      0x0C       file type / subtype            bit 7 = P (procedure), bit 6 = D (directory),
                                                bit 5 = A (ASCII),     bit 4 = B (binary),
                                                bits 0-3 = subtype
      0x0D-0x0E  record count
      0x0F-0x10  record length in bytes
      0x11-0x12  block length
      0x13       file properties                bit 7 W (write protected), bit 6 E (erase protected),
                                                bit 5 L (locked attributes), bit 4 S (secret),
                                                bit 3 R (random access), bit 2 F (force load),
                                                bits 1-0 reserved (Z80-RIO manual, OPEN request)
      0x14-0x15  entry point (P files)
      0x16-0x17  number of bytes in the last record
      0x18-0x1D  creation date (ASCII YYMMDD)   0x20-0x25  last modification date (ASCII YYMMDD)
      0x28-...   memory segments of P files: up to 16 x (start, length), unused = 0xFFFF
      0x7A-0x7B  LOW address (P files)          0x7C-0x7D  HIGH address (P files)
      0x7E-0x7F  stack size (P files)

    Besides the extracted files the script writes
      - manifest.csv         one row per directory entry (all raw values included)
      - <file>.fileinfo      per file, same key=value format as the .fileinfo files of k1520DiskTool

    The .fileinfo files contain the same keys for every file type (fs, name, typ, eig, start, satz, block,
    rest, segment, mem, zusatz, erst, geaend). start, segment and mem are the raw descriptor values; if
    the descriptor holds none (as for the A and B files of the RIO images) segment is empty and mem is
    0000:0000:0000. eig is "-" if no property bit is set.

    Directory entry: 1 byte (bits 0-6 = name length, max. 32; bit 7 = property S), name, 2 bytes descriptor
    address (sector, track). The key "zusatz" is filled with the subtype (bits 0-3 of the type byte).

.PARAMETER Image
    Path to the image file.

.PARAMETER OutDir
    Target folder (default: <image name>_extract next to the image).

.PARAMETER ListOnly
    Only read the directory and write manifest.csv; do not extract any files.

.PARAMETER TextCrLf
    Convert CR (0x0D) to CR+LF in text files (type A).

.PARAMETER NoTimestamps
    Do not set the file timestamps from the descriptor dates (creation time = first date, last write time =
    second date). Without this switch the times are read back after setting them and every difference is
    reported; the result is in the manifest column TimestampStatus.

.PARAMETER NoFileInfo
    Do not write the <file>.fileinfo files.

.PARAMETER Log
    Also write everything the script prints (plus a header with the run parameters) to
    <OutDir>\extract.log. The file is overwritten on every run.

.PARAMETER RecoverOrphans
    Also look for file descriptors that no directory entry points to (e.g. because the directory sector
    holding the name is damaged) and extract those files as ORPHAN_<sector>_<track> (the name is lost).
    A sector counts as a descriptor if its fields are plausible and the back pointer of the first record
    points to it. Note: descriptors of deleted files may still be on the disk and are found as well.

.PARAMETER DotsToUnderscore
    Replace "." by "_" in the extracted file names (FORLIB.OBJ -> FORLIB_OBJ and FORLIB_OBJ.fileinfo), as
    in the .fileinfo examples of k1520DiskTool. The original name is kept in the name= key.

.PARAMETER LogDetail
    Implies -Log. Additionally documents in the log the check results of every sector (header, back and
    forward pointer, stored and calculated CRC) and of every file's record chain (pointer consistency,
    sector CRCs, successor lookup for damaged records).

.PARAMETER NoCrcCheck
    Do not verify the sector CRC (only the sector header is checked). A stored CRC of 0000 means "no CRC
    recorded" (utility disks) and is always accepted, with or without this switch.

.PARAMETER NoMapCheck
    Skip the allocation map check. By default the map (track 23, sectors 0-2) is decoded and compared with its
    own statistics (used/free sectors) and with the sectors of all files found: sectors of files that are marked
    free are reported as warnings, used sectors without an owner are counted (details with -LogDetail).

.PARAMETER NoSalvage
    Disable salvage mode. By default a damaged sector (header or CRC does not match) is replaced by 0x00
    and the chain is continued via the back pointer of the following record. The file then gets the
    status "Partial ..." in the manifest. With -NoSalvage the file ends before the damaged record.

.EXAMPLE
    .\Extract-MczImage.ps1 -Image .\13-3001-03_MCZ-PDS_RIO_2-2.MCZ -OutDir .\out
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)][string]$Image,
    [string]$OutDir,
    [int]$Tracks = 0,
    [int]$SectorsPerTrack = 32,
    [switch]$ListOnly,
    [switch]$TextCrLf,
    [switch]$NoTimestamps,
    [switch]$NoFileInfo,
    [switch]$NoSalvage,
    [switch]$NoCrcCheck,
    [switch]$Log,
    [switch]$LogDetail,
    [switch]$DotsToUnderscore,
    [switch]$RecoverOrphans,
    [switch]$NoMapCheck
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$SectorSize = 136      # 2 header + 128 data + 6 trailer
$DataSize   = 128
$EndAddr    = 0xFFFF

# --- Load the image -----------------------------------------------------------
$Image = (Convert-Path -LiteralPath $Image)
$img   = [IO.File]::ReadAllBytes($Image)
if (-not $OutDir) {
    $OutDir = Join-Path (Split-Path -Parent $Image) ([IO.Path]::GetFileNameWithoutExtension($Image) + '_extract')
}

# --- Logging --------------------------------------------------------------------------
# Add-LogLine writes to the log file only, Write-Log prints to the console and to the log file.
$script:LogPath = $null
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Add-LogLine([string]$Message, [string]$Level = 'INFO') {
    if (-not $script:LogPath) { return }
    $line = '{0} [{1}] {2}{3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message, "`r`n"
    [IO.File]::AppendAllText($script:LogPath, $line, $script:Utf8NoBom)
}

function Write-Log([string]$Message, [string]$Level = 'INFO') {
    if ($Level -eq 'WARN') { Write-Warning $Message } else { Write-Host $Message }
    Add-LogLine $Message $Level
}

# Log the message, then abort the script with it.
function Fail([string]$Message) {
    Add-LogLine $Message 'ERROR'
    throw $Message
}

if ($LogDetail) { $Log = $true }
if ($Log) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $OutDir = (Convert-Path -LiteralPath $OutDir)
    $script:LogPath = Join-Path $OutDir 'extract.log'
    [IO.File]::WriteAllText($script:LogPath, '', $script:Utf8NoBom)
    $opts = @()
    foreach ($n in 'ListOnly', 'TextCrLf', 'NoTimestamps', 'NoFileInfo', 'NoSalvage', 'NoCrcCheck', 'LogDetail') {
        if ($PSBoundParameters.ContainsKey($n) -and $PSBoundParameters[$n]) { $opts += "-$n" }
    }
    Add-LogLine ('Extract-MczImage.ps1 started ({0})' -f ($(if ($opts.Count) { $opts -join ' ' } else { 'default options' })))
    Add-LogLine "Image:  $Image ($($img.Length) bytes)"
    Add-LogLine "OutDir: $OutDir"
}

# Number of tracks: 0 = detect from the image size (77 tracks = 335104 bytes, 78 tracks = 339456 bytes, ...)
if ($Tracks -le 0) {
    $trackBytes = $SectorsPerTrack * $SectorSize
    if (($img.Length % $trackBytes) -eq 0 -and ($img.Length / $trackBytes) -ge 24) { $Tracks = [int]($img.Length / $trackBytes) }
    else { $Tracks = 77; Write-Log ('Image size {0} bytes is not a whole number of tracks; assuming 77 tracks.' -f $img.Length) 'WARN' }
}
$expected = $Tracks * $SectorsPerTrack * $SectorSize
if ($img.Length -ne $expected) {
    Write-Log ("Image size {0} bytes, expected {1} ({2} x {3} x {4}). Check the layout." -f `
        $img.Length, $expected, $Tracks, $SectorsPerTrack, $SectorSize) 'WARN'
}

# --- Helper functions -----------------------------------------------------------

# Byte offset of sector k on track t inside the image, or -1 if outside.
function SecOff([int]$k, [int]$t) {
    if ($k -lt 0 -or $k -ge $SectorsPerTrack -or $t -lt 0 -or $t -ge $Tracks) { return -1 }
    $o = ($t * $SectorsPerTrack + $k) * $SectorSize
    if ($o + $SectorSize -gt $img.Length) { return -1 }
    return $o
}

# Pack (sector, track) into one integer; 0xFFFF = end of chain.
function Addr([int]$k, [int]$t) { return (($t -shl 8) -bor $k) }

# Packed address -> "sector/track" text, or END for the end-of-chain marker.
function Format-Ptr([int]$a) {
    if ($a -eq 0xFFFF) { return 'END' }
    return ('{0}/{1}' -f ($a -band 0xFF), ($a -shr 8))
}

# A pointer is plausible if it is the end marker or lies inside the disk.
function Test-PtrRange([int]$a) {
    if ($a -eq 0xFFFF) { return $true }
    return ((($a -band 0xFF) -lt $SectorsPerTrack) -and (($a -shr 8) -lt $Tracks))
}

# 16-bit little endian value at offset $o.
function Get-Le16([byte[]]$b, [int]$o) { return ([int]$b[$o] -bor ([int]$b[$o + 1] -shl 8)) }

# Copy the 128 data bytes of the sector at image offset $off.
function Get-SecData([int]$off) {
    $d = New-Object byte[] $DataSize
    [Array]::Copy($img, $off + 2, $d, 0, $DataSize)
    return , $d
}

# A sector is intact if its header and its CRC are correct (result of the check further below).
function Test-Sector([int]$k, [int]$t) {
    if ($k -lt 0 -or $k -ge $SectorsPerTrack -or $t -lt 0 -or $t -ge $Tracks) { return $false }
    return [bool]$valid[$t * $SectorsPerTrack + $k]
}

# Parse one directory sector. Returns the list of entries, or $null if it is not a valid directory sector.
function Parse-DirSector([byte[]]$d) {
    $list = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $DataSize) {
        $b = $d[$i]
        if ($b -eq 0xFF) { break }                  # terminator
        $n = $b -band 0x7F                          # bits 0-6 = name length (max. 32), bit 7 = property S
        if ($n -eq 0 -or $n -gt 32 -or ($i + 1 + $n + 2) -gt $DataSize) { return $null }
        $sb = New-Object System.Text.StringBuilder
        for ($j = 1; $j -le $n; $j++) {
            $c = $d[$i + $j]
            if ($c -lt 0x20 -or $c -gt 0x7E) { return $null }
            [void]$sb.Append([char]$c)
        }
        $list.Add([pscustomobject]@{
            Name  = $sb.ToString()
            Flags = [int]($b -band 0x80)
            K     = [int]$d[$i + 1 + $n]            # descriptor sector
            T     = [int]$d[$i + 2 + $n]            # descriptor track
        })
        $i += 3 + $n
    }
    return , $list
}

# Successor of a damaged record: the record start whose back pointer points to $x.
function Find-Successor([int]$x) {
    if (-not $backMap.ContainsKey($x)) { return -1 }
    $c = $backMap[$x]
    # records of several sectors repeat the same trailer; keep only the first sector of each group
    $starts = @($c | Where-Object { -not $c.Contains($_ - 1) })
    if ($starts.Count -eq 1) { return [int]$starts[0] }
    return -1
}

# Describes why a sector counts as damaged (for the detail log).
function Get-SectorProblem([int]$k, [int]$t) {
    $o   = SecOff $k $t
    $idx = $t * $SectorsPerTrack + $k
    $parts = @()
    if (-not $hdrOkArr[$idx]) {
        $parts += ('header BAD (found {0:X2} {1:X2}, expected {2:X2} {3:X2})' -f $img[$o], $img[$o + 1], (0x80 -bor $k), $t)
    }
    if (-not $crcOkArr[$idx]) {
        $parts += ('CRC BAD (stored {0:X4}, calculated {1:X4})' -f $crcStored[$idx], $crcCalc[$idx])
    }
    return ('{0}/{1}: ' -f $k, $t) + ($parts -join ', ')
}

# Follow the record chain of a file, starting from its descriptor. $Label is only used for the log.
function Read-Chain([byte[]]$d, [string]$Label = '') {
    $fra  = Addr ([int]$d[8]) ([int]$d[9])
    $lra  = Addr ([int]$d[10]) ([int]$d[11])
    $cnt  = Get-Le16 $d 13
    $rl   = Get-Le16 $d 15
    if ($rl -le 0) { $rl = $DataSize }
    $nsec = [int][math]::Ceiling($rl / $DataSize)
    $last = Get-Le16 $d 22
    if ($last -le 0 -or $last -gt $rl) { $last = $rl }

    if ($LogDetail) {
        Add-LogLine ('{0}: first record {1}, last record {2}, {3} records of {4} bytes ({5} sectors each)' -f `
            $Label, (Format-Ptr $fra), (Format-Ptr $lra), $cnt, $rl, $nsec) 'CHAIN'
    }

    $ms     = New-Object System.IO.MemoryStream
    $status = 'OK'
    $cur    = $fra
    $prev   = -1
    $n      = 0
    $lost   = New-Object System.Collections.Generic.List[string]

    while ($true) {
        $k = $cur -band 0xFF
        $t = $cur -shr 8

        # Read the sectors of this record (nsec physically consecutive sectors)
        $buf = New-Object byte[] ($nsec * $DataSize)
        $firstGood = -1
        $bad = 0
        $outside = $false
        $badInfo = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $nsec; $i++) {
            $kk = $k + $i
            $tt = $t
            while ($kk -ge $SectorsPerTrack) { $kk -= $SectorsPerTrack; $tt++ }
            $o2 = SecOff $kk $tt
            if ($o2 -lt 0) { $outside = $true; break }
            if (Test-Sector $kk $tt) {
                if ($firstGood -lt 0) { $firstGood = $o2 }
                [Array]::Copy($img, $o2 + 2, $buf, $i * $DataSize, $DataSize)
            } else {
                $bad++                               # damaged sector stays zero-filled
                if ($LogDetail) { $badInfo.Add((Get-SectorProblem $kk $tt)) }
            }
        }
        if ($outside) {
            $status = "Invalid address $k/$t (record $($n + 1))"
            if ($LogDetail) { Add-LogLine ('  record {0}/{1} at {2}: address outside the image' -f ($n + 1), $cnt, (Format-Ptr $cur)) 'CHAIN' }
            break
        }

        # Pointers come from the first intact sector of the record
        $haveTrailer = ($firstGood -ge 0)
        $back = -1
        $fw   = -1
        $backChk = 'n/a'
        $isLast = ($cur -eq $lra) -or (($n + 1) -ge $cnt)
        if ($haveTrailer) {
            $back = Addr ([int]$img[$firstGood + 130]) ([int]$img[$firstGood + 131])
            $fw   = Addr ([int]$img[$firstGood + 132]) ([int]$img[$firstGood + 133])
            if ($prev -eq -1)       { $backChk = 'first record' }
            elseif ($back -eq $prev) { $backChk = 'OK' }
            else                    { $backChk = 'MISMATCH, expected ' + (Format-Ptr $prev) }
        }

        if ($LogDetail) {
            if ($bad -eq 0) { $secTxt = 'sectors OK ({0}/{0}), CRC OK' -f $nsec }
            else { $secTxt = 'sectors DAMAGED ({0} of {1}): {2}' -f $bad, $nsec, ($badInfo -join '; ') }
            if ($haveTrailer) {
                if ($fw -eq $EndAddr) {
                    if ($isLast) { $fwChk = 'OK, end of chain' } else { $fwChk = 'END but the chain should continue' }
                } elseif (-not (Test-PtrRange $fw)) { $fwChk = 'OUT OF RANGE' }
                elseif ($isLast) { $fwChk = 'not END at the last record' }
                else { $fwChk = 'in range' }
                $ptrTxt = 'back {0} [{1}], fwd {2} [{3}]' -f (Format-Ptr $back), $backChk, (Format-Ptr $fw), $fwChk
            } else {
                $ptrTxt = 'pointers unavailable (no intact sector in the record)'
            }
            Add-LogLine ('  record {0}/{1} at {2}: {3}; {4}' -f ($n + 1), $cnt, (Format-Ptr $cur), $secTxt, $ptrTxt) 'CHAIN'
        }

        if ($bad -gt 0) {
            if ($NoSalvage) { $status = "Damaged record $($n + 1) of $cnt ($k/$t)"; break }
            $lost.Add(('{0} ({1}/{2})' -f ($n + 1), $k, $t))
        }

        if ($haveTrailer -and $prev -ne -1 -and $back -ne $prev) {
            $status = "Pointer error at record $($n + 1) of $cnt"
            break
        }

        if ($isLast) {
            $ms.Write($buf, 0, $last)                # last record: only the used bytes
            $n++
            break
        }
        $ms.Write($buf, 0, $buf.Length)
        $n++

        if ($haveTrailer) { $next = $fw }
        else {
            $next = Find-Successor $cur
            if ($LogDetail) {
                if ($next -ge 0) { $sTxt = Format-Ptr $next } else { $sTxt = 'none or ambiguous' }
                Add-LogLine ('  record {0}/{1}: successor via back pointer index: {2}' -f $n, $cnt, $sTxt) 'CHAIN'
            }
        }
        if ($next -lt 0) { $status = "Chain ends after damaged record $n of $cnt"; break }
        if ($next -eq $EndAddr) { $status = "Chain ends after record $n of $cnt"; break }
        $prev = $cur
        $cur  = $next
        if ($n -gt 20000) { $status = 'Chain too long (loop?)'; break }
    }

    if ($status -eq 'OK' -and $lost.Count -gt 0) {
        $status = 'Partial: damaged records (filled with 0x00): ' + ($lost -join ', ')
    }
    if ($LogDetail) { Add-LogLine ('{0}: result {1}, {2} records read' -f $Label, $status, $n) 'CHAIN' }

    return [pscustomobject]@{
        Data    = $ms.ToArray()
        Status  = $status
        Records = $n
        RecLen  = $rl
        Count   = $cnt
        FRA     = '{0}/{1}' -f ($fra -band 0xFF), ($fra -shr 8)
        LRA     = '{0}/{1}' -f ($lra -band 0xFF), ($lra -shr 8)
    }
}

# Date field of the descriptor (6 ASCII digits YYMMDD) as text; other content is returned as "invalid(<hex>)".
function Get-DateText([byte[]]$d, [int]$off) {
    $txt = [Text.Encoding]::ASCII.GetString($d, $off, 6)
    if ($txt -match '^\d{6}$') { return $txt }
    return 'invalid(' + (($d[$off..($off + 5)] | ForEach-Object { '{0:X2}' -f $_ }) -join '') + ')'
}

# ASCII YYMMDD -> DateTime (or $null if invalid)
function ConvertFrom-Yymmdd([string]$s) {
    if ($s -notmatch '^\d{6}$') { return $null }
    $yy = [int]$s.Substring(0, 2); $mm = [int]$s.Substring(2, 2); $dd = [int]$s.Substring(4, 2)
    $yyyy = if ($yy -lt 70) { 2000 + $yy } else { 1900 + $yy }
    try { return (New-Object DateTime $yyyy, $mm, $dd) } catch { return $null }
}

# File type letter from the type byte: P = procedure, D = directory, A = ASCII, B = binary
function Get-TypeLetter([int]$t) {
    if ($t -band 0x80) { return 'P' }
    if ($t -band 0x40) { return 'D' }
    if ($t -band 0x20) { return 'A' }
    if ($t -band 0x10) { return 'B' }
    return '?'
}

# File properties byte -> letters W, E, L, S, R, F (bits 7..2; bits 1..0 are reserved)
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

# Memory segments of a P file: list of "start:length" (start hex, length decimal), up to 16 entries.
function Get-Segments([byte[]]$d) {
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt 16; $i++) {
        $st = Get-Le16 $d (0x28 + 4 * $i)
        $ln = Get-Le16 $d (0x2A + 4 * $i)
        if ($st -eq 0xFFFF -or $ln -eq 0) { break }
        $out.Add(('{0:X4}:{1}' -f $st, $ln))
    }
    return , $out
}

# Build the text of a .fileinfo file (key=value format of k1520DiskTool).
function New-FileInfoText([string]$name, [byte[]]$d, [string]$status) {
    $typ    = [int]$d[12]
    $letter = Get-TypeLetter $typ
    $L = New-Object System.Collections.Generic.List[string]
    $L.Add("# Extract-MczImage.ps1 - information about '$name'.")
    $L.Add('# These values are NOT stored in the file itself. Same format as the .fileinfo files of k1520DiskTool.')
    if ($status -ne 'OK') { $L.Add("# Status: $status") }
    $cr = Get-DateText $d 24
    $mo = Get-DateText $d 32
    if ($cr -like 'invalid*') { $L.Add("# Creation date in the descriptor is invalid: $cr"); $cr = '000000' }
    if ($mo -like 'invalid*') { $L.Add("# Modification date in the descriptor is invalid: $mo"); $mo = '000000' }
    $L.Add('fs=udos')
    $L.Add("name=$name")
    $L.Add("typ=$letter")
    $L.Add('eig=' + (Get-PropLetters ([int]$d[19])))
    $L.Add('start=' + ('{0:X4}' -f (Get-Le16 $d 20)))
    $L.Add('satz=' + (Get-Le16 $d 15))
    $L.Add('block=' + (Get-Le16 $d 17))
    $L.Add('rest=' + (Get-Le16 $d 22))
    $L.Add('segment=' + ((Get-Segments $d) -join ' '))
    $L.Add('mem=' + ('{0:X4}:{1:X4}:{2:X4}' -f (Get-Le16 $d 0x7A), (Get-Le16 $d 0x7C), (Get-Le16 $d 0x7E)))
    $L.Add('zusatz=' + ($typ -band 0x0F))
    $L.Add('erst=' + $cr)
    $L.Add('geaend=' + $mo)
    return (($L -join "`n") + "`n")
}

# Make a name usable as a Windows file name.
function Get-SafeName([string]$name) {
    $s = $name
    foreach ($c in [IO.Path]::GetInvalidFileNameChars()) { $s = $s.Replace([string]$c, '_') }
    $s = $s.TrimEnd('.', ' ')
    if ($DotsToUnderscore) { $s = $s.Replace('.', '_') }
    if ($s.Length -eq 0) { $s = '_' }
    # reserved Windows device names (also with an extension, e.g. CON.MAIN.OBJ)
    $base = $s.Split('.')[0]
    if ($base -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') { $s = '_' + $s }
    return $s
}

# Locate the DIRECTORY file: a directory sector holding the entry "DIRECTORY" whose descriptor has the
# directory type bit and points back to that very sector.
function Find-Root {
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            $o = SecOff $k $t
            if ($o -lt 0) { continue }
            if (-not (Test-Sector $k $t)) { continue }
            $ents = Parse-DirSector (Get-SecData $o)
            if ($null -eq $ents) { continue }
            foreach ($e in $ents) {
                if ($e.Name -ceq 'DIRECTORY') {
                    $po = SecOff $e.K $e.T
                    if ($po -lt 0) { continue }
                    if (-not (Test-Sector $e.K $e.T)) { continue }
                    $dd = Get-SecData $po
                    if ((($dd[12] -band 0x40) -ne 0) -and ((Addr ([int]$dd[6]) ([int]$dd[7])) -eq (Addr $k $t))) {
                        return [pscustomobject]@{ Desc = $dd; Where = "$k/$t" }
                    }
                }
            }
        }
    }
    return $null
}

# Fallback if the DIRECTORY file cannot be used (damaged descriptor or directory sector): scan all intact
# sectors for directory entries. An entry is accepted only if its (intact) descriptor points back to the
# sector that holds the entry (descriptor bytes 6-7) and has a plausible first record.
function Get-EntriesByScan {
    $list = New-Object System.Collections.Generic.List[object]
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            if (-not (Test-Sector $k $t)) { continue }
            $ents = Parse-DirSector (Get-SecData (SecOff $k $t))
            if ($null -eq $ents -or $ents.Count -eq 0) { continue }
            foreach ($e in $ents) {
                if (-not (Test-Sector $e.K $e.T)) {
                    if ($LogDetail) { Add-LogLine ("scan: entry '{0}' in {1}/{2} skipped, descriptor sector {3}/{4} is damaged" -f $e.Name, $k, $t, $e.K, $e.T) 'DIR' }
                    continue
                }
                $dd  = Get-SecData (SecOff $e.K $e.T)
                $dsa = Addr ([int]$dd[6]) ([int]$dd[7])
                $fra = Addr ([int]$dd[8]) ([int]$dd[9])
                if ($dsa -ne (Addr $k $t) -or $fra -eq 0xFFFF -or -not (Test-PtrRange $fra)) { continue }
                $list.Add($e)
            }
        }
    }
    return , $list
}

# Descriptor sectors without directory entry (see -RecoverOrphans). $known holds the "sector/track" keys of
# all descriptors already referenced by a directory entry.
function Get-OrphanEntries([hashtable]$known) {
    $list = New-Object System.Collections.Generic.List[object]
    for ($t = 0; $t -lt $Tracks; $t++) {
        for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
            if ($known.ContainsKey("$k/$t")) { continue }
            if (-not (Test-Sector $k $t)) { continue }
            $d   = Get-SecData (SecOff $k $t)
            $typ = [int]$d[12]
            if (($typ -band 0xF0) -eq 0 -or ($typ -band 0x40)) { continue }      # no type / directory
            $fra = Addr ([int]$d[8]) ([int]$d[9])
            $lra = Addr ([int]$d[10]) ([int]$d[11])
            $dsa = Addr ([int]$d[6]) ([int]$d[7])
            $cnt = Get-Le16 $d 13
            $rl  = Get-Le16 $d 15
            $lst = Get-Le16 $d 22
            if ($fra -eq 0xFFFF -or $lra -eq 0xFFFF -or $dsa -eq 0xFFFF) { continue }
            if (-not ((Test-PtrRange $fra) -and (Test-PtrRange $lra) -and (Test-PtrRange $dsa))) { continue }
            if ($cnt -lt 1 -or $rl -lt $DataSize -or $rl -gt 8192 -or ($rl % $DataSize) -ne 0 -or $lst -lt 1 -or $lst -gt $rl) { continue }
            if ((Get-DateText $d 24) -like 'invalid*' -and (Get-DateText $d 32) -like 'invalid*') { continue }
            # the first record must point back to this descriptor
            $fk = $fra -band 0xFF; $ft = $fra -shr 8
            if (-not (Test-Sector $fk $ft)) { continue }
            $fo = SecOff $fk $ft
            if ((Addr ([int]$img[$fo + 130]) ([int]$img[$fo + 131])) -ne (Addr $k $t)) { continue }
            $list.Add([pscustomobject]@{ Name = ('ORPHAN_{0}_{1}' -f $k, $t); Flags = 0; K = $k; T = $t })
        }
    }
    return , $list
}

# --- Verify every sector: header and CRC ---------------------------------------------
# CRC-16, polynomial 0x8005, initial value 0, MSB first, stored big endian in the last two bytes of the
# sector. It covers the 134 bytes before it: header, data, back pointer and forward pointer.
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

$nSec      = $Tracks * $SectorsPerTrack
$valid     = New-Object 'bool[]' $nSec     # header and CRC correct
$hdrOkArr  = New-Object 'bool[]' $nSec
$crcOkArr  = New-Object 'bool[]' $nSec
$crcStored = New-Object 'int[]' $nSec
$crcCalc   = New-Object 'int[]' $nSec
$bad    = 0     # sectors with a wrong header
$badCrc = 0     # sectors with a wrong CRC
$noCrc  = 0     # sectors with stored CRC 0000 ("no CRC recorded", e.g. utility disks): treated as OK
$total  = 0
if ($LogDetail) {
    Add-LogLine 'Sector check (sector/track): header, back and forward pointer, stored/calculated CRC' 'SECTOR'
}
for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        $o = SecOff $k $t
        if ($o -lt 0) { continue }
        $total++
        $idx    = $t * $SectorsPerTrack + $k
        $hdrOk  = ($img[$o] -eq (0x80 -bor $k)) -and ($img[$o + 1] -eq $t)
        $crcOk  = $true
        $stored = ([int]$img[$o + 134] -shl 8) -bor [int]$img[$o + 135]
        $calc   = -1
        if (-not $NoCrcCheck) {
            $calc  = Get-SectorCrc $o
            $crcOk = (($calc -eq $stored) -or ($stored -eq 0))
            if ($stored -eq 0 -and $calc -ne 0) { $noCrc++ }
        }
        if (-not $hdrOk) { $bad++ }
        if (-not $crcOk) { $badCrc++ }
        $hdrOkArr[$idx]  = $hdrOk
        $crcOkArr[$idx]  = $crcOk
        $crcStored[$idx] = $stored
        $crcCalc[$idx]   = $calc
        $valid[$idx]     = ($hdrOk -and $crcOk)

        if ($LogDetail) {
            $pb = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131])
            $pf = Addr ([int]$img[$o + 132]) ([int]$img[$o + 133])
            $hdrTxt = 'OK'
            if (-not $hdrOk) { $hdrTxt = 'BAD (found {0:X2} {1:X2})' -f $img[$o], $img[$o + 1] }
            $ptrTxt = 'in range'
            if (-not ((Test-PtrRange $pb) -and (Test-PtrRange $pf))) { $ptrTxt = 'OUT OF RANGE' }
            if ($NoCrcCheck) { $crcTxt = 'not checked' }
            elseif ($stored -eq 0 -and $calc -ne 0) { $crcTxt = '0000 (not recorded)/{0:X4} treated as OK' -f $calc }
            elseif ($crcOk)  { $crcTxt = '{0:X4}/{1:X4} OK' -f $stored, $calc }
            else             { $crcTxt = '{0:X4}/{1:X4} BAD' -f $stored, $calc }
            $res = 'OK'
            if (-not ($hdrOk -and $crcOk)) { $res = 'DAMAGED' }
            Add-LogLine ('{0,2}/{1,2}  header {2}; back {3}, fwd {4} ({5}); CRC {6}  => {7}' -f `
                $k, $t, $hdrTxt, (Format-Ptr $pb), (Format-Ptr $pf), $ptrTxt, $crcTxt, $res) 'SECTOR'
        }
    }
}
if ($total -eq 0 -or $bad -gt ($total / 10)) {
    Fail "Sector headers do not match the expected layout ($bad of $total differ). Not an MCZ image with 136 byte sectors?"
}
if ($bad -gt 0)    { Write-Log "$bad of $total sector headers differ." 'WARN' }
if ($badCrc -gt 0) { Write-Log "$badCrc of $total sectors fail the CRC check." 'WARN' }
if ($noCrc -gt 0)  { Write-Log "$noCrc of $total sectors have the stored CRC 0000 (no CRC recorded); they are treated as correct." }

# --- Back pointer index (used to skip over damaged sectors) ----------------------------
$backMap = @{}
for ($t = 0; $t -lt $Tracks; $t++) {
    for ($k = 0; $k -lt $SectorsPerTrack; $k++) {
        $o = SecOff $k $t
        if ($o -lt 0) { continue }
        if (-not $valid[$t * $SectorsPerTrack + $k]) { continue }
        $bk = Addr ([int]$img[$o + 130]) ([int]$img[$o + 131])
        if (-not $backMap.ContainsKey($bk)) { $backMap[$bk] = New-Object System.Collections.Generic.List[int] }
        $backMap[$bk].Add((Addr $k $t))
    }
}

# --- Read the directory -----------------------------------------------------------
$entries = New-Object System.Collections.Generic.List[object]
$dirComplete = $false
$root = Find-Root
if ($null -ne $root) {
    Write-Log "Directory descriptor found at sector/track $($root.Where)"
    $dirChain = Read-Chain $root.Desc 'DIRECTORY'
    if ($dirChain.Status -ne 'OK') { Write-Log "Directory: $($dirChain.Status)" 'WARN' }
    $dirComplete = ($dirChain.Status -eq 'OK')
    for ($i = 0; ($i + $DataSize) -le $dirChain.Data.Length; $i += $DataSize) {
        $slice = New-Object byte[] $DataSize
        [Array]::Copy($dirChain.Data, $i, $slice, 0, $DataSize)
        $ents = Parse-DirSector $slice
        if ($null -ne $ents) { foreach ($e in $ents) { $entries.Add($e) } }
    }
} else {
    Write-Log 'Directory file DIRECTORY not usable (descriptor or directory sector damaged). Scanning all sectors for directory entries instead.' 'WARN'
}

if (-not $dirComplete) {
    # directory chain unusable or incomplete: add every entry the sector scan can verify
    $known = @{}
    foreach ($e in $entries) { $known['{0}|{1}/{2}' -f $e.Name, $e.K, $e.T] = $true }
    $scan  = Get-EntriesByScan
    $added = 0
    foreach ($e in $scan) {
        $key = '{0}|{1}/{2}' -f $e.Name, $e.K, $e.T
        if (-not $known.ContainsKey($key)) { $known[$key] = $true; $entries.Add($e); $added++ }
    }
    Write-Log "Directory scan: $($scan.Count) verified entries, $added of them not found via the directory file"
}
if ($RecoverOrphans) {
    $knownDesc = @{}
    foreach ($e in $entries) { $knownDesc['{0}/{1}' -f $e.K, $e.T] = $true }
    if ($null -ne $root) { $knownDesc['{0}' -f $root.Where] = $true }
    $orph = Get-OrphanEntries $knownDesc
    foreach ($e in $orph) { $entries.Add($e); Write-Log ("Descriptor without directory entry at {0}/{1}, extracting as {2}" -f $e.K, $e.T, $e.Name) 'WARN' }
    Write-Log "$($orph.Count) descriptors without directory entry"
}
if ($entries.Count -eq 0) { Fail 'No directory entries found.' }
Write-Log "$($entries.Count) directory entries"

# --- Allocation map check -------------------------------------------------------------
# Track 23, sectors 0-2 (3 x 128 bytes): 0x000 disk name (24), 0x018-0x14F SECMAP bitmap (78 x 4 bytes, track 77 does not exist; byte by byte,
# most significant bit first, set bit = used), 0x177 used sectors (LE), 0x179 quarter tracks used (LE),
# 0x17B unallocated tracks, 0x17C free sectors (LE). The map is compared with the statistics and with the sectors of the files found.
function Get-ChainSectorIdx([byte[]]$d) {
    $fra  = Addr ([int]$d[8]) ([int]$d[9])
    $cnt  = Get-Le16 $d 13
    $rl   = Get-Le16 $d 15
    if ($rl -le 0) { $rl = $DataSize }
    $nsec = [int][math]::Ceiling($rl / $DataSize)
    $res  = New-Object System.Collections.Generic.List[int]
    $seen = @{}
    $cur = $fra; $n = 0
    while ($n -lt $cnt) {
        if ($cur -eq 0xFFFF -or -not (Test-PtrRange $cur) -or $seen.ContainsKey($cur)) { break }
        $seen[$cur] = $true
        $k = $cur -band 0xFF; $t = $cur -shr 8
        $first = -1
        for ($i = 0; $i -lt $nsec; $i++) {
            $kk = $k + $i; $tt = $t
            while ($kk -ge $SectorsPerTrack) { $kk -= $SectorsPerTrack; $tt++ }
            if ((SecOff $kk $tt) -lt 0) { continue }
            $res.Add($tt * $SectorsPerTrack + $kk)
            if ($first -lt 0 -and (Test-Sector $kk $tt)) { $first = SecOff $kk $tt }
        }
        $n++
        if ($n -ge $cnt) { break }
        if ($first -ge 0) { $next = Addr ([int]$img[$first + 132]) ([int]$img[$first + 133]) } else { $next = Find-Successor $cur }
        if ($next -lt 0 -or $next -eq 0xFFFF) { break }
        $cur = $next
    }
    return , $res
}

function Format-Ranges([int[]]$v) {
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

$MapTrack = 23
if (-not $NoMapCheck -and $MapTrack -lt $Tracks -and $SectorsPerTrack -ge 3) {
    $mapData = New-Object byte[] (3 * $DataSize)
    $mapBad  = @()
    for ($i = 0; $i -lt 3; $i++) {
        [Array]::Copy($img, (SecOff $i $MapTrack) + 2, $mapData, $i * $DataSize, $DataSize)
        if (-not (Test-Sector $i $MapTrack)) { $mapBad += "$i/$MapTrack" }
    }
    $nm = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt 24; $i++) { if ($mapData[$i] -ge 0x20 -and $mapData[$i] -le 0x7E) { [void]$nm.Append([char]$mapData[$i]) } else { [void]$nm.Append(' ') } }
    $mUsed = Get-Le16 $mapData 0x177
    $mFree = Get-Le16 $mapData 0x17C
    $mQuarter = Get-Le16 $mapData 0x179
    $mUnalloc = [int]$mapData[0x17B]
    Write-Log ('Allocation map (track {0}): disk name "{1}", {2} used / {3} free sectors, quarter tracks used {4}, unallocated tracks {5}' -f $MapTrack, $nm.ToString().Trim(), $mUsed, $mFree, $mQuarter, $mUnalloc)
    if ($mapBad.Count -gt 0) { Write-Log ('Allocation map: damaged map sector(s) {0}, values may be wrong' -f ($mapBad -join ', ')) 'WARN' }

    function Test-MapBit([int]$k, [int]$t) {
        return ((($mapData[0x18 + 4 * $t + ($k -shr 3)] -shr (7 - ($k -band 7))) -band 1) -eq 1)
    }
    $bmUsed = 0
    $statTracks = [math]::Min($Tracks, 77)      # the statistics cover tracks 0-76 only, also on images with a 78th track
    for ($t = 0; $t -lt $statTracks; $t++) { for ($k = 0; $k -lt $SectorsPerTrack; $k++) { if (Test-MapBit $k $t) { $bmUsed++ } } }
    $bmFree = $statTracks * $SectorsPerTrack - $bmUsed
    if ($mUsed -eq $bmUsed -and $mFree -eq $bmFree) {
        Write-Log "Allocation map check: statistics agree with the bitmap ($bmUsed used, $bmFree free)"
    } else {
        Write-Log ("Allocation map check: statistics say {0} used / {1} free, bitmap has {2} used / {3} free" -f $mUsed, $mFree, $bmUsed, $bmFree) 'WARN'
    }

    # sectors owned by the map, the directory and the files found
    $own = New-Object 'bool[]' $nSec
    for ($i = 0; $i -lt 3; $i++) { $own[$MapTrack * $SectorsPerTrack + $i] = $true }
    if ($null -ne $root) {
        $own[[int]($root.Where.Split('/')[1]) * $SectorsPerTrack + [int]($root.Where.Split('/')[0])] = $true
        foreach ($ix in (Get-ChainSectorIdx $root.Desc)) { $own[$ix] = $true }
    }
    foreach ($e in $entries) {
        if ((SecOff $e.K $e.T) -lt 0) { continue }
        $own[$e.T * $SectorsPerTrack + $e.K] = $true
        if ((Test-Sector $e.K $e.T) -and $e.Name -cne 'DIRECTORY') {
            foreach ($ix in (Get-ChainSectorIdx (Get-SecData (SecOff $e.K $e.T)))) { $own[$ix] = $true }
        }
    }
    $ownedFree = New-Object System.Collections.Generic.List[int]
    $usedNoOwn = New-Object System.Collections.Generic.List[int]
    for ($ix = 0; $ix -lt $nSec; $ix++) {
        $bit = Test-MapBit ($ix % $SectorsPerTrack) ([math]::Floor($ix / $SectorsPerTrack))
        if ($own[$ix] -and -not $bit) { $ownedFree.Add($ix) }
        if ($bit -and -not $own[$ix]) { $usedNoOwn.Add($ix) }
    }
    if ($ownedFree.Count -eq 0) {
        Write-Log 'Allocation map check: every sector of the files found is marked as used'
    } else {
        Write-Log ("Allocation map check: {0} sectors of files are marked as FREE in the bitmap (linear sector index {1})" -f $ownedFree.Count, (Format-Ranges $ownedFree.ToArray())) 'WARN'
    }
    Write-Log ("Allocation map check: {0} sectors are marked as used but belong to no file found (deleted files, system area, unreachable chains)" -f $usedNoOwn.Count)
    if ($LogDetail -and $usedNoOwn.Count -gt 0) {
        $byTrack = $usedNoOwn | Group-Object { [math]::Floor($_ / $SectorsPerTrack) }
        foreach ($g in $byTrack) {
            $secs = @($g.Group | ForEach-Object { $_ % $SectorsPerTrack })
            Add-LogLine ('track {0}: sectors {1}' -f $g.Name, (Format-Ranges $secs)) 'MAP'
        }
    }
}

# --- Extract the files --------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Convert-Path -LiteralPath $OutDir)

$manifest = New-Object System.Collections.Generic.List[object]
$used = @{}

foreach ($e in $entries) {
    $row = [ordered]@{
        Name = $e.Name; NameFlags = ('0x{0:X2}' -f $e.Flags)
        Type = ''; TypeLetter = ''; Subtype = ''; Properties = ''; PropertyLetters = ''
        EntryPoint = ''; Low = ''; High = ''; Stack = ''; Segments = ''
        RecordLength = ''; Records = ''; Size = ''; Created = ''; Modified = ''; CreatedDate = ''; ModifiedDate = ''; TimestampStatus = ''
        DescriptorAddress = ('{0}/{1}' -f $e.K, $e.T); FirstRecord = ''; LastRecord = ''
        Status = ''; OutputFile = ''; DescriptorHex = ''; UserAreaHex = ''
    }

    $po = SecOff $e.K $e.T
    if ($po -lt 0) {
        $row.Status = 'Invalid descriptor address'
        $manifest.Add([pscustomobject]$row); Write-Log "$($e.Name): $($row.Status)" 'WARN'; continue
    }
    if (-not (Test-Sector $e.K $e.T)) {
        $row.Status = "Damaged descriptor sector $($e.K)/$($e.T)"
        $manifest.Add([pscustomobject]$row); Write-Log "$($e.Name): $($row.Status)" 'WARN'; continue
    }
    $d = Get-SecData $po

    # descriptor metadata
    $typ = [int]$d[12]
    $row.Type                     = '0x{0:X2}' -f $typ
    $row.TypeLetter            = Get-TypeLetter $typ
    $row.Subtype                = $typ -band 0x0F
    $row.Properties           = '0x{0:X2}' -f [int]$d[19]
    $row.PropertyLetters = Get-PropLetters ([int]$d[19])
    $row.EntryPoint = '0x{0:X4}' -f (Get-Le16 $d 20)
    $row.Low        = '0x{0:X4}' -f (Get-Le16 $d 0x7A)
    $row.High       = '0x{0:X4}' -f (Get-Le16 $d 0x7C)
    $row.Stack      = '0x{0:X4}' -f (Get-Le16 $d 0x7E)
    $row.Segments   = (Get-Segments $d) -join ' '
    $row.DescriptorHex  = (($d[0..39] | ForEach-Object { '{0:X2}' -f $_ }) -join '')
    $row.UserAreaHex = (($d[40..127] | ForEach-Object { '{0:X2}' -f $_ }) -join '')
    $d1 = Get-DateText $d 24     # creation date
    $d2 = Get-DateText $d 32     # last modification date
    $row.Created = $d1; $row.Modified = $d2
    $c = ConvertFrom-Yymmdd $d1
    $m = ConvertFrom-Yymmdd $d2
    if ($c) { $row.CreatedDate  = $c.ToString('yyyy-MM-dd') }
    if ($m) { $row.ModifiedDate = $m.ToString('yyyy-MM-dd') }

    if ($e.Name -ceq 'DIRECTORY') {
        $row.Status = 'Directory file (not extracted)'
        $manifest.Add([pscustomobject]$row); continue
    }

    # file contents
    $chain = Read-Chain $d $e.Name
    $data  = $chain.Data
    $row.RecordLength  = $chain.RecLen
    $row.Records       = $chain.Records
    $row.FirstRecord  = $chain.FRA
    $row.LastRecord = $chain.LRA
    $row.Status        = $chain.Status

    if ($TextCrLf -and $row.TypeLetter -eq 'A') {
        $o2 = New-Object System.IO.MemoryStream
        foreach ($b in $data) {
            $o2.WriteByte($b)
            if ($b -eq 0x0D) { $o2.WriteByte(0x0A) }
        }
        $data = $o2.ToArray()
    }
    $row.Size = $data.Length

    if (-not $ListOnly) {
        # unique Windows file name (case-insensitive)
        $safe = Get-SafeName $e.Name
        $key  = $safe.ToLowerInvariant()
        if ($used.ContainsKey($key)) {
            $nn = 2
            while ($used.ContainsKey(("{0}_{1}" -f $key, $nn))) { $nn++ }
            $safe = '{0}_{1}' -f $safe, $nn
            $key  = $safe.ToLowerInvariant()
        }
        $used[$key] = $true
        $path = Join-Path $OutDir $safe
        [IO.File]::WriteAllBytes($path, $data)
        $row.OutputFile = $path

        if (-not $NoTimestamps) {
            $notes = New-Object System.Collections.Generic.List[string]
            if ($c) {
                try { [IO.File]::SetCreationTime($path, $c) } catch { $notes.Add("creation time not set: $($_.Exception.Message)") }
            } else { $notes.Add("creation date $d1 is not a valid date, not set") }
            if ($m) {
                try { [IO.File]::SetLastWriteTime($path, $m) } catch { $notes.Add("modification time not set: $($_.Exception.Message)") }
            } else { $notes.Add("modification date $d2 is not a valid date, not set") }

            # Read the times back: some file systems (e.g. FAT/exFAT: no dates before 1980) change or reject them.
            $fi = Get-Item -LiteralPath $path
            if ($m -and [math]::Abs(($fi.LastWriteTime - $m).TotalSeconds) -gt 2) {
                $notes.Add(('modification time reads back as {0:yyyy-MM-dd HH:mm:ss}, wanted {1:yyyy-MM-dd}' -f $fi.LastWriteTime, $m))
            }
            if ($c -and [Environment]::OSVersion.Platform -eq 'Win32NT' -and [math]::Abs(($fi.CreationTime - $c).TotalSeconds) -gt 2) {
                $notes.Add(('creation time reads back as {0:yyyy-MM-dd HH:mm:ss}, wanted {1:yyyy-MM-dd}' -f $fi.CreationTime, $c))
            }
            if ($notes.Count -eq 0) { $row.TimestampStatus = 'OK' }
            else {
                $row.TimestampStatus = $notes -join '; '
                Write-Log ("{0}: {1}" -f $e.Name, $row.TimestampStatus) 'WARN'
            }
            if ($LogDetail) {
                Add-LogLine ('{0}: descriptor dates created {1}, modified {2} -> {3}' -f $e.Name, $d1, $d2, $row.TimestampStatus) 'FILE'
            }
        }

        if (-not $NoFileInfo) {
            $info = New-FileInfoText $e.Name $d $chain.Status
            [IO.File]::WriteAllText(($path + '.fileinfo'), $info, (New-Object System.Text.UTF8Encoding $false))
        }
    }

    if ($chain.Status -eq 'OK') { Write-Log ("OK      {0}  ({1} bytes)" -f $e.Name, $data.Length) }
    else { Write-Log ("{0}: {1} - {2} bytes read" -f $e.Name, $chain.Status, $data.Length) 'WARN' }

    $manifest.Add([pscustomobject]$row)
}

# --- Manifest -----------------------------------------------------------------------
$csv = Join-Path $OutDir 'manifest.csv'
$manifest | Export-Csv -LiteralPath $csv -NoTypeInformation -Delimiter ';' -Encoding UTF8

$ok   = @($manifest | Where-Object { $_.Status -eq 'OK' }).Count
$part = @($manifest | Where-Object { $_.Status -like 'Partial*' }).Count
$err  = @($manifest | Where-Object { $_.Status -ne 'OK' -and $_.Status -notlike 'Partial*' -and $_.Status -notlike 'Directory file*' }).Count
Write-Host ''
Write-Log ("{0} files OK, {1} partial (damaged sectors), {2} with problems. Manifest: {3}" -f $ok, $part, $err, $csv)
