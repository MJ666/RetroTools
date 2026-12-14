<#
.SYNOPSIS
    Shared helpers for Zilog MCZ/RIO 4.x disk images (77 cylinders, 2 sides, 26 sectors/track).

.DESCRIPTION
    Dot-sourced by Extract-Mcz2Image.ps1 and MCZ2-SectorExplorer.ps1.

    Image layout (raw image converted from IMD):
      * Cylinder-interleaved: cyl0/side0, cyl0/side1, cyl1/side0, ...
      * Cyl0/side0 = 26 x 128 bytes (FM, 0xD00 bytes); every other track = 26 x 256 bytes.
      * Functions in this file take the 0-based sector index in file order ("idx"): idx 0..25 = the
        128-byte sectors, idx 26.. = 256-byte sectors at offset 0xD00 + (idx-26)*256.
        Track t = idx 26*t .. 26*t+25. The user-visible LSN used by the file system is idx + 1.
      * Allocation unit = "block" = 2 sectors (512 bytes) = LSN b and b+1 (b odd) = idx b-1 and b.
        Every pointer in the file system names a block by the LSN of its FIRST sector.

    File system structures:
      * Descriptor sector  : name length at 0x88, name at 0x89, own pointer block id (word) at 0x04,
                             type byte at 0x0C, dates (ASCII yymmdd) at 0x18 and 0x20, A/B/C words at 0x80/0x82/0x84.
                             Stored twice (primary + mirror).
      * Pointer sector P   : byte0 = count, byte1 = 1, words 1..4 (offsets 2..9) = FFFF or extension links,
                             entries from offset 0x0A: e0 = P (primary), e1 = mirror pointer sector, e2 = P,
                             e3..e[count] = data block ids in file order.
      * Extension sector   : byte0 = count, byte1 = 2, e0 = owner P, e1..e[count] = more data block ids.
                             Referenced by the word at offset 4 of the pointer sector (sector = word-1).
      * Directory          : file named DIRECTORY; entries = [len | 0x80 if executable][name][word P]; ends with 0xFF.
      * Allocation map     : 24 byte disk id, 154 words (bit n = block n of the track is allocated; bits 13..15 padding),
                             used sectors (u32 @0x177), disk type (byte @0x17B), free sectors (u32 @0x17C).
#>

$script:RioTracks = 154
$script:RioSectorsPerTrack = 26

function Open-RioImage {
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 0xD00 + 256) { throw "Image too small: $($bytes.Length) bytes" }
    $n = [int](($bytes.Length - 0xD00) / 256) + 26
    [pscustomobject]@{ Path = $Path; Bytes = $bytes; SectorCount = $n }
}

function Get-RioSector {
    param($Img, [int]$Lsn)
    if ($Lsn -lt 0 -or $Lsn -ge $Img.SectorCount) { return $null }
    if ($Lsn -lt 26) { $off = $Lsn * 128; $len = 128 } else { $off = 0xD00 + ($Lsn - 26) * 256; $len = 256 }
    $b = New-Object byte[] $len
    [Array]::Copy($Img.Bytes, $off, $b, 0, $len)
    return , $b
}

function Get-U16 { param($B, [int]$O) return ([int]$B[$O] + 256 * [int]$B[$O + 1]) }

function Get-RioPointerInfo {
    # P = pointer block id (LSN of the pointer sector). Returns Ok, Blocks, Problems, Secondary, Count.
    param($Img, [int]$P)
    $res = [pscustomobject]@{ Ok = $false; P = $P; Count = 0; Secondary = 0; Blocks = (New-Object 'System.Collections.Generic.List[int]'); Problems = (New-Object 'System.Collections.Generic.List[string]'); Extensions = (New-Object 'System.Collections.Generic.List[int]') }
    $ps0 = Get-RioSector $Img $P
    if ($null -eq $ps0 -or $ps0.Length -ne 256 -or $ps0[1] -ne 1) { $res.Problems.Add("LSN $P is not a pointer sector"); return $res }
    $cnt = [int]$ps0[0]
    if ($cnt -lt 3 -or $cnt -gt 122) { $res.Problems.Add("bad pointer count $cnt"); return $res }
    if ((Get-U16 $ps0 10) -ne $P) { $res.Problems.Add("pointer sector e0 != own id") }
    $res.Count = $cnt
    $res.Secondary = Get-U16 $ps0 12
    for ($i = 3; $i -le $cnt; $i++) {
        $v = Get-U16 $ps0 (10 + 2 * $i)
        if ($v -lt 27 -or $v -ge $Img.SectorCount) { $res.Problems.Add("block pointer $v out of range"); continue }
        $res.Blocks.Add($v)
    }
    $next = Get-U16 $ps0 4
    $guard = 0
    while ($next -ne 0xFFFF -and $guard -lt 64) {
        $guard++
        $x = Get-RioSector $Img ($next - 1)
        if ($null -eq $x -or $x.Length -ne 256 -or $x[1] -ne 2) { $res.Problems.Add("bad extension at block $next"); break }
        $res.Extensions.Add($next - 1)
        $c = [int]$x[0]
        if ($c -gt 122) { $res.Problems.Add("bad extension count"); break }
        for ($i = 1; $i -le $c; $i++) {
            $v = Get-U16 $x (10 + 2 * $i)
            if ($v -lt 27 -or $v -ge $Img.SectorCount) { $res.Problems.Add("block pointer $v out of range"); continue }
            $res.Blocks.Add($v)
        }
        $next = Get-U16 $x 4
    }
    $res.Ok = ($res.Problems.Count -eq 0)
    return $res
}

function Read-RioBlocks {
    param($Img, $Blocks)
    $ms = New-Object System.IO.MemoryStream
    foreach ($b in $Blocks) {
        $s1 = Get-RioSector $Img ($b - 1)
        $s2 = Get-RioSector $Img $b
        $ms.Write($s1, 0, $s1.Length)
        $ms.Write($s2, 0, $s2.Length)
    }
    $arr = $ms.ToArray()
    $ms.Dispose()
    return , $arr
}

function Test-RioDescriptor {
    # Returns a descriptor object or $null.
    param($Img, [int]$Lsn)
    $x = Get-RioSector $Img $Lsn
    if ($null -eq $x -or $x.Length -ne 256) { return $null }
    $len = [int]$x[0x88]
    if ($len -lt 1 -or $len -gt 40) { return $null }
    $chars = New-Object char[] $len
    for ($i = 0; $i -lt $len; $i++) {
        $c = [int]$x[0x89 + $i]
        if ($c -lt 0x20 -or $c -gt 0x7E) { return $null }
        $chars[$i] = [char]$c
    }
    $P = Get-U16 $x 4
    if ($P -lt 27 -or $P -ge $Img.SectorCount) { return $null }
    $ps = Get-RioSector $Img $P
    if ($null -eq $ps -or $ps.Length -ne 256 -or $ps[1] -ne 1) { return $null }
    if ((Get-U16 $ps 10) -ne $P) { return $null }
    $d1 = $null; $d2 = $null
    $t1 = [System.Text.Encoding]::ASCII.GetString($x, 0x18, 6)
    $t2 = [System.Text.Encoding]::ASCII.GetString($x, 0x20, 6)
    if ($t1 -match '^\d{6}$') { $d1 = $t1 }
    if ($t2 -match '^\d{6}$') { $d2 = $t2 }
    [pscustomobject]@{
        Lsn = $Lsn; Name = (-join $chars); P = $P; Mirror = (Get-U16 $x 0x80)
        WordB = (Get-U16 $x 0x82); WordC = (Get-U16 $x 0x84)
        Type = [int]$x[0x0C]; BlockCount = (Get-U16 $x 0x0D)
        Date1 = $d1; Date2 = $d2
        Attr = ([BitConverter]::ToString($x, 0x10, 8)).Replace('-', ' ')
        Length2A = (Get-U16 $x 0x2A)
        Records = (Get-U16 $x 0x0D); RecLen = (Get-U16 $x 0x0F); BlockLen = (Get-U16 $x 0x11)
        Props = [int]$x[0x13]; Entry = (Get-U16 $x 0x14); LastBytes = (Get-U16 $x 0x16)
        Low = (Get-U16 $x 0x7A); High = (Get-U16 $x 0x7C); Stack = (Get-U16 $x 0x7E)
        DateRaw1 = ([BitConverter]::ToString($x, 0x18, 6)).Replace('-', '')
        DateRaw2 = ([BitConverter]::ToString($x, 0x20, 6)).Replace('-', '')
        Segments = (Get-RioSegments $x)
        Raw = $x
    }
}

function Get-RioSegments {
    # Segment list (type P): 4 bytes each (start, length), up to 16, ended by 0000 0000 or FFFF.
    param([byte[]]$X)
    $r = @()
    for ($i = 0; $i -lt 16; $i++) {
        $s = Get-U16 $X (0x28 + 4 * $i); $l = Get-U16 $X (0x2A + 4 * $i)
        if ($s -eq 0xFFFF -or ($s -eq 0 -and $l -eq 0)) { break }
        $r += , @($s, $l)
    }
    return , $r
}

function Get-RioDescriptorIndex {
    # Hashtable: pointer block id P -> List of descriptor LSNs (primary and mirror copies).
    param($Img)
    $idx = @{}
    for ($l = 26; $l -lt $Img.SectorCount; $l++) {
        $d = Test-RioDescriptor $Img $l
        if ($null -eq $d) { continue }
        if (-not $idx.ContainsKey($d.P)) { $idx[$d.P] = New-Object 'System.Collections.Generic.List[int]' }
        $idx[$d.P].Add($l)
    }
    return $idx
}

function Get-RioDirectory {
    # Returns entries of the root directory: Name, P, Executable.
    param($Img, $Index)
    $rootP = $null
    foreach ($k in ($Index.Keys | Sort-Object)) {
        $d = Test-RioDescriptor $Img $Index[$k][0]
        if ($d -and $d.Name -ceq 'DIRECTORY') { $rootP = [int]$k; break }
    }
    if ($null -eq $rootP) { throw "No DIRECTORY descriptor found - not a RIO image?" }
    $pi = Get-RioPointerInfo $Img $rootP
    $dat = Read-RioBlocks $Img $pi.Blocks
    $ents = New-Object System.Collections.ArrayList
    $i = 0
    while ($i -lt $dat.Length -and $dat[$i] -ne 0xFF) {
        $n = $dat[$i] -band 0x7F
        if ($n -lt 1 -or $n -gt 40 -or $i + 3 + $n -gt $dat.Length) { break }
        $name = [System.Text.Encoding]::ASCII.GetString($dat, $i + 1, $n)
        $p = Get-U16 $dat ($i + 1 + $n)
        [void]$ents.Add([pscustomobject]@{ Name = $name; P = $p; Executable = (($dat[$i] -band 0x80) -ne 0) })
        $i += 3 + $n
    }
    [pscustomobject]@{ RootP = $rootP; Entries = $ents }
}

function Get-RioAllocMap {
    param($Img)
    $cands = @(1252) + (26..($Img.SectorCount - 2))
    foreach ($l in $cands) {
        $a = Get-RioSector $Img $l; $b = Get-RioSector $Img ($l + 1)
        if ($null -eq $a -or $null -eq $b -or $a.Length -ne 256 -or $b.Length -ne 256) { continue }
        $m = New-Object byte[] 512
        [Array]::Copy($a, 0, $m, 0, 256); [Array]::Copy($b, 0, $m, 256, 256)
        $ok = $true
        $words = New-Object 'int[]' $script:RioTracks
        for ($t = 0; $t -lt $script:RioTracks; $t++) {
            $w = Get-U16 $m (0x18 + 2 * $t)
            if (($w -band 0xE000) -ne 0xE000) { $ok = $false; break }
            $words[$t] = $w
        }
        if (-not $ok) { continue }
        $used = [BitConverter]::ToUInt32($m, 0x177)
        $free = [BitConverter]::ToUInt32($m, 0x17C)
        if ($used + $free -ne $script:RioTracks * $script:RioSectorsPerTrack) { continue }
        $id = [System.Text.Encoding]::ASCII.GetString($m, 0, 24).TrimEnd()
        return [pscustomobject]@{ Lsn = $l; DiskId = $id; Words = $words; UsedSectors = [int]$used; FreeSectors = [int]$free; DiskType = [int]$m[0x17B] }
    }
    return $null
}

function Format-RioDate {
    param([string]$Yymmdd)
    if (-not $Yymmdd) { return $null }
    $yy = [int]$Yymmdd.Substring(0, 2)
    return ('19{0:00}-{1}-{2}' -f $yy, $Yymmdd.Substring(2, 2), $Yymmdd.Substring(4, 2))
}

function Get-RioTypeName {
    param([int]$T)
    if ($T -band 0x40) { return 'directory' }
    if ($T -band 0x20) { return 'text' }
    if ($T -band 0x10) { return 'object' }
    if ($T -band 0x80) { return 'executable' }
    return 'other'
}

function Get-RioFileLength {
    # Real byte length inside the block-padded data.
    # Default: descriptor formula (records-1)*record length + bytes in last record (same as the MCZ/UDOS extractors).
    # -TrimFill / fallback: heuristics (text ends at first 0xFF, executables use the length word at 0x2A, else strip 0xFF/0xAA fill).
    param([byte[]]$Data, $Desc, [bool]$TrimFill = $false)
    if ($Desc -and -not $TrimFill) {
        $n = $Desc.Records; $rl = $Desc.RecLen; $lb = $Desc.LastBytes
        if ($n -ge 1 -and $rl -ge 128 -and $lb -le $rl) {
            $f = ($n - 1) * $rl + $lb
            if ($f -gt 0 -and $f -le $Data.Length) { return [pscustomobject]@{ Length = $f; Source = 'descriptor-records' } }
        }
    }
    $e = $Data.Length
    while ($e -gt 0 -and ($Data[$e - 1] -eq 0xFF -or $Data[$e - 1] -eq 0xAA)) { $e-- }
    $t = 0
    if ($Desc) { $t = $Desc.Type }
    if ($t -band 0x20) {
        $f2 = [Array]::IndexOf($Data, [byte]0xFF)
        if ($f2 -ge 0) { return [pscustomobject]@{ Length = $f2; Source = 'ff-terminator' } }
        return [pscustomobject]@{ Length = $Data.Length; Source = 'full' }
    }
    if (($t -band 0x80) -and $Desc) {
        $L2 = $Desc.Length2A
        if ($L2 -ge $e -and $L2 -le $Data.Length) { return [pscustomobject]@{ Length = $L2; Source = 'descriptor-length-word' } }
    }
    return [pscustomobject]@{ Length = $e; Source = 'trimmed-fill' }
}

function Get-RioFileInfoText {
    # k1520DiskTool style .fileinfo (same layout as written by Extract-MczImage.ps1).
    param([string]$Name, $Desc, [int]$LastBytes, [string]$ScriptName = 'Extract-Mcz2Image.ps1')
    $t = $Desc.Type
    $typ = 'B'
    if ($t -band 0x80) { $typ = 'P' } elseif ($t -band 0x40) { $typ = 'D' } elseif ($t -band 0x20) { $typ = 'A' } elseif ($t -band 0x10) { $typ = 'B' }
    $eig = ''
    $letters = @(@(0x80, 'W'), @(0x40, 'E'), @(0x20, 'L'), @(0x10, 'S'), @(0x08, 'R'), @(0x04, 'F'))
    foreach ($pr in $letters) { if ($Desc.Props -band $pr[0]) { $eig += $pr[1] } }
    if ($eig -eq '') { $eig = '-' }
    $start = '0000'; $seg = ''; $mem = '0000:0000:0000'
    if ($typ -eq 'P') {
        $start = '{0:X4}' -f $Desc.Entry
        $seg = (@($Desc.Segments | ForEach-Object { '{0:X4}:{1}' -f $_[0], $_[1] })) -join ' '
        $mem = '{0:X4}:{1:X4}:{2:X4}' -f $Desc.Low, $Desc.High, $Desc.Stack
    }
    $comments = @()
    $erst = '000000'; $gea = '000000'
    if ($Desc.Date1) { $erst = $Desc.Date1 } else { $comments += "# Creation date in the descriptor is invalid: invalid($($Desc.DateRaw1))" }
    if ($Desc.Date2) { $gea = $Desc.Date2 } else { $comments += "# Modification date in the descriptor is invalid: invalid($($Desc.DateRaw2))" }
    $lines = @("# $ScriptName - information about '$Name'.", '# These values are NOT stored in the file itself. Same format as the .fileinfo files of k1520DiskTool.') + $comments + @(
        'fs=udos', "name=$Name", "typ=$typ", "eig=$eig", "start=$start", "satz=$($Desc.RecLen)", "block=$($Desc.BlockLen)",
        "rest=$LastBytes", "segment=$seg", "mem=$mem", "zusatz=$($t -band 0x0F)", "erst=$erst", "geaend=$gea", '')
    return ($lines -join "`r`n")
}

function Get-SafeFileName {
    param([string]$Name)
    $s = $Name -replace '[\\/:*?"<>|\x00-\x1F]', '_'
    $s = $s.TrimEnd('.', ' ')
    if ($s -match '^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?$') { $s = '_' + $s }
    if ($s.Length -eq 0) { $s = '_' }
    return $s
}
