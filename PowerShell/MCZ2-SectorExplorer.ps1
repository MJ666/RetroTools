<#
.SYNOPSIS
    Interactive sector explorer for Zilog MCZ/RIO 4.x disk images.

.PARAMETER ImagePath
    Raw image (77 cyl x 2 sides x 26 sectors).

.PARAMETER Lsn
    Optional: dump this sector and exit. LSN = sector number as used by the file system pointers (counted from 1).

.PARAMETER Track
    Optional, together with -Sector: dump track/sector (track = cyl*2+side, 0..153) and exit.

.PARAMETER Sector
    Sector within the track, 0..25 (use 'base 1' in the prompt for 1..26 numbering).

.NOTES
    Commands in the prompt:
      s <lsn>        show sector (LSN counted from 1, as in the file system pointers) (hex + ASCII + decoded descriptor / pointer / extension record)
      s <track>:<sec>  same, by track and sector, e.g.  s 44:0   (track = cyl*2+side)
      ts <track> <sec> same as above
      cs <cyl> <side> <sec>  by cylinder, side (0/1) and sector
      base 0|1       sector numbering for track/sector input and output (default 0; 1 = IMD style 1..26)
      n / p          next / previous sector
      t <track>      show first sector of a track (track = 26 sectors; track = cyl*2+side)
      dir            list the directory
      f <name>       show descriptor, pointer data and block list of a file
      map            allocation map (one line per cylinder, side 0 / side 1, X = allocated block)
      map owner      allocation map per sector with owner class (d p e f R A # ! x . - see legend)
      map <name>     allocation map highlighting the blocks of one file (X)
      find <text>    search ASCII text in all sectors (also: find 0x<hex bytes>, e.g. find 0x4D435A32)
      go             follow: if the current sector is a pointer sector, list its blocks
      q              quit
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ImagePath,
    [int]$Lsn = -1,
    [int]$Track = -1,
    [int]$Sector = -1
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Mcz2Common.ps1')

$img = Open-RioImage (Resolve-Path -LiteralPath $ImagePath).Path
$script:index = $null
$script:cur = 26

function Get-Index { if ($null -eq $script:index) { $script:index = Get-RioDescriptorIndex $img }; return $script:index }

function Show-HexDump {
    param([byte[]]$B)
    $prev = $null; $skipped = $false
    for ($o = 0; $o -lt $B.Length; $o += 16) {
        $n = [Math]::Min(16, $B.Length - $o)
        $chunk = New-Object byte[] $n
        [Array]::Copy($B, $o, $chunk, 0, $n)
        $key = [BitConverter]::ToString($chunk)
        if ($key -eq $prev -and $o + 16 -lt $B.Length) { if (-not $skipped) { Write-Host '   *'; $skipped = $true }; continue }
        $skipped = $false; $prev = $key
        $hex = ($key -replace '-', ' ').PadRight(47)
        $asc = -join ($chunk | ForEach-Object { if ($_ -ge 32 -and $_ -lt 127) { [char]$_ } else { '.' } })
        Write-Host ('{0:X3}: {1}  {2}' -f $o, $hex, $asc)
    }
}

function Get-SectorKind {
    param([int]$L)
    $x = Get-RioSector $img $L
    if ($null -eq $x) { return 'out of range' }
    if ($L -lt 26) { return 'track 0 / side 0 (128-byte sector)' }
    $m = Get-RioAllocMap $img
    if ($m -and ($L -eq $m.Lsn -or $L -eq $m.Lsn + 1)) { return "allocation map / disk id '$($m.DiskId)'" }
    $d = Test-RioDescriptor $img $L
    if ($d) { return ("file descriptor '{0}'  type 0x{1:X2} ({2})  pointer block {3}  mirror {4}" -f $d.Name, $d.Type, (Get-RioTypeName $d.Type), $d.P, $d.Mirror) }
    if ($x[1] -eq 1 -and $x[0] -ge 3 -and $x[0] -le 122 -and (Get-U16 $x 10) -ge 26 -and (Get-U16 $x 10) -lt $img.SectorCount) {
        return ("pointer sector  count={0}  (entries e0={1} e1={2})" -f $x[0], (Get-U16 $x 10), (Get-U16 $x 12))
    }
    if ($x[1] -eq 2 -and $x[0] -le 122 -and (Get-U16 $x 10) -ge 26) { return ("pointer extension sector  count={0} owner={1}" -f $x[0], (Get-U16 $x 10)) }
    $same = $true; foreach ($v in $x) { if ($v -ne $x[0]) { $same = $false; break } }
    if ($same) { return ('filled with 0x{0:X2}' -f $x[0]) }
    return 'data'
}


$script:secBase = 0

function Resolve-Lsn {
    # accepts: 1145 | 0x479 (LSN, counted from 1) | 44:0 (track:sector). Returns the 0-based image sector index.
    param([string]$Text)
    $t = $Text.Trim()
    if ($t -match '^(\d+):(\d+)$') { return (To-Lsn ([int]$Matches[1]) ([int]$Matches[2])) }
    if ($t -match '^0x([0-9A-Fa-f]+)$') { return [Convert]::ToInt32($Matches[1], 16) - 1 }
    return [int]$t - 1
}

function To-Lsn {
    param([int]$Trk, [int]$Sec)
    $s0 = $Sec - $script:secBase
    if ($Trk -lt 0 -or $Trk -ge $script:RioTracks -or $s0 -lt 0 -or $s0 -ge 26) { throw "track/sector out of range (track 0..153, sector $($script:secBase)..$($script:secBase + 25))" }
    return 26 * $Trk + $s0
}

function Show-Field {
    param([string]$Off, [string]$Val, [string]$Meaning)
    Write-Host ('  {0,-6} {1,-22} {2}' -f $Off, $Val, $Meaning)
}

function Format-Block {
    # block id = LSN (counted from 1) of the FIRST sector of a 2-sector block: LSN b and b+1
    param([int]$B)
    $i0 = $B - 1
    return ('{0} (LSN {0}+{1}, track {2} sector {3})' -f $B, ($B + 1), [Math]::Floor($i0 / 26), ($i0 % 26 + $script:secBase))
}

function Show-DescriptorDecode {
    param($D)
    $x = $D.Raw
    $t = $D.Type
    Write-Host '--- file descriptor (layout as in the MCZ/UDOS extractor documentation) ---'
    Show-Field '0x04' (Format-Block $D.P) 'pointer block of this file (primary)'
    Show-Field '0x06' ('{0}' -f (Get-U16 $x 6)) 'record/entry number in the directory (back pointer)'
    Show-Field '0x08' ('0x{0:X4}' -f (Get-U16 $x 8)) 'first data record (FFFF = none; data via pointer sector)'
    Show-Field '0x0A' ('0x{0:X4}' -f (Get-U16 $x 10)) 'last data record'
    $tl = @(); foreach ($p in @(@(0x80, 'P'), @(0x40, 'D'), @(0x20, 'A'), @(0x10, 'B'))) { if ($t -band $p[0]) { $tl += $p[1] } }
    Show-Field '0x0C' ('0x{0:X2} = type {1}, subtype {2}' -f $t, ($tl -join ''), ($t -band 0x0F)) 'bit7 P(rogram) 6 D(irectory) 5 A(SCII) 4 B(inary), bits 0-3 subtype'
    Show-Field '0x0D' ('{0}' -f $D.Records) 'number of data records'
    Show-Field '0x0F' ('{0}' -f $D.RecLen) 'record length'
    Show-Field '0x11' ('{0}' -f $D.BlockLen) 'block length'
    $pl = ''; foreach ($p in @(@(0x80, 'W'), @(0x40, 'E'), @(0x20, 'L'), @(0x10, 'S'), @(0x08, 'R'), @(0x04, 'F'))) { if ($D.Props -band $p[0]) { $pl += $p[1] } }
    Show-Field '0x13' ('0x{0:X2} = {1}' -f $D.Props, $(if ($pl) { $pl } else { '-' })) 'W write-prot, E erase-prot, L locked attr, S secret, R random, F force load'
    Show-Field '0x14' ('0x{0:X4}' -f $D.Entry) 'entry point (type P only)'
    Show-Field '0x16' ('{0}' -f $D.LastBytes) 'bytes in last record'
    Show-Field '0x18' ('{0}  -> {1}' -f [System.Text.Encoding]::ASCII.GetString($x, 0x18, 6), (Format-RioDate $D.Date1)) ('creation date (yymmdd) raw ' + $D.DateRaw1)
    Show-Field '0x20' ('{0}  -> {1}' -f [System.Text.Encoding]::ASCII.GetString($x, 0x20, 6), (Format-RioDate $D.Date2)) ('last modification (yymmdd) raw ' + $D.DateRaw2)
    $sg = (@($D.Segments | ForEach-Object { '{0:X4}+{1}' -f $_[0], $_[1] })) -join '  '
    Show-Field '0x28' $sg 'segment list: start+length (type P only)'
    Show-Field '0x7A' ('{0:X4} / {1:X4} / {2:X4}' -f $D.Low, $D.High, $D.Stack) 'LOW / HIGH / STACK (type P only)'
    Show-Field '0x80' (Format-Block $D.Mirror) 'mirror pointer block (second copy of descriptor + pointer sector)'
    Show-Field '0x82' ('{0}' -f $D.WordB) 'unconfirmed (sector after primary pointer sector)'
    Show-Field '0x84' ('{0}' -f $D.WordC) 'unconfirmed (sector after mirror pointer sector)'
    Show-Field '0x88' ('{0} -> "{1}"' -f $x[0x88], $D.Name) 'name length + name'
    Write-Host ("  this descriptor: LSN {0}; its pointer sector: LSN {1}" -f ($D.Lsn + 1), ($D.Lsn + 2))
    $len = (($D.Records - 1) * $D.RecLen) + $D.LastBytes
    Write-Host ("  file length by descriptor formula: ({0}-1)*{1}+{2} = {3} bytes" -f $D.Records, $D.RecLen, $D.LastBytes, $len)
}

function Show-PointerDecode {
    param([byte[]]$X, [int]$L)
    Write-Host '--- pointer sector ---'
    Write-Host ("  this pointer sector: LSN {0} (belongs to the descriptor at LSN {1})" -f ($L + 1), $L)
    Show-Field '0x00' ('{0}' -f $X[0]) 'count: data entries are e3..e[count]'
    Show-Field '0x01' ('{0}' -f $X[1]) 'record type 1 = pointer sector'
    foreach ($o in 2, 4, 6, 8) {
        $w = Get-U16 $X $o
        $m = if ($w -eq 0xFFFF) { 'unused' } elseif ($o -eq 4 -or $o -eq 8) { ('EXTENSION block ' + (Format-Block $w)) } else { 'link' }
        Show-Field ('0x{0:X2}' -f $o) ('0x{0:X4}' -f $w) $m
    }
    Show-Field '0x0A' (Format-Block (Get-U16 $X 10)) 'e0 = primary block of this file (descriptor + pointer sector; the id the directory uses)'
    Show-Field '0x0C' (Format-Block (Get-U16 $X 12)) 'e1 = second copy of the block'
    Show-Field '0x0E' (Format-Block (Get-U16 $X 14)) 'e2 = primary again'
    $cnt = [int]$X[0]
    $list = @()
    for ($i = 3; $i -le [Math]::Min($cnt, 122); $i++) {
        $v = Get-U16 $X (10 + 2 * $i)
        $list += ('#{0}:{1}' -f ($i - 2), $v)
    }
    Write-Host ("  data blocks in file order (#n:block id; a block = LSN id and id+1): " + ($list -join '  '))
    $mc = [Math]::Min($cnt + 1, 122)
    if ($mc -le 122 -and $cnt -lt 122) {
        $nx = Get-U16 $X (10 + 2 * ($cnt + 1))
        if ($nx -ne 0xFFFF) { Write-Host ("  e[count+1] = {0} (overflow / next entry, normally also a data block when an extension exists)" -f $nx) }
    }
}

function Show-ExtensionDecode {
    param([byte[]]$X)
    Write-Host '--- pointer extension sector ---'
    Show-Field '0x00' ('{0}' -f $X[0]) 'count: data entries are e1..e[count]'
    Show-Field '0x01' ('{0}' -f $X[1]) 'record type 2 = extension'
    Show-Field '0x04' ('0x{0:X4}' -f (Get-U16 $X 4)) 'next extension block (FFFF = none)'
    Show-Field '0x0A' (Format-Block (Get-U16 $X 10)) 'e0 = owner pointer block'
    $list = @()
    for ($i = 1; $i -le [Math]::Min([int]$X[0], 122); $i++) { $list += ('{0}' -f (Get-U16 $X (10 + 2 * $i))) }
    Write-Host ("  data blocks (continue after the pointer sector's list): " + ($list -join ' '))
}

function Show-RecordDecode {
    param([int]$L)
    $x = Get-RioSector $img $L
    if ($null -eq $x -or $x.Length -ne 256) { return }
    $d = Test-RioDescriptor $img $L
    if ($d) { Show-DescriptorDecode $d; return }
    if ($x[1] -eq 1 -and $x[0] -ge 3 -and $x[0] -le 122 -and (Get-U16 $x 10) -ge 26 -and (Get-U16 $x 10) -lt $img.SectorCount) { Show-PointerDecode $x $L; return }
    if ($x[1] -eq 2 -and $x[0] -le 122 -and (Get-U16 $x 10) -ge 26) { Show-ExtensionDecode $x; return }
}

function Show-Sector {
    param([int]$L)   # 0-based image sector index
    $x = Get-RioSector $img $L
    if ($null -eq $x) { Write-Host "LSN $($L + 1) out of range (1..$($img.SectorCount))"; return }
    $script:cur = $L
    $t = [int][Math]::Floor($L / 26)
    $off = if ($L -lt 26) { $L * 128 } else { 0xD00 + ($L - 26) * 256 }
    $first = if ($L % 2 -eq 0) { $L + 1 } else { $L }
    Write-Host ("LSN {0} (0x{0:X})  track {1} sector {2} (base {3})  cyl {4} side {5}  file offset 0x{6:X}  block {7} (LSN {7}+{8}, {9} sector of the block)" -f ($L + 1), $t, (($L % 26) + $script:secBase), $script:secBase, [Math]::Floor($t / 2), ($t % 2), $off, $first, ($first + 1), $(if ($L % 2 -eq 0) { 'first' } else { 'second' }))
    Write-Host ("  => " + (Get-SectorKind $L))
    Show-HexDump $x
    Show-RecordDecode $L
}

function Show-Dir {
    $dir = Get-RioDirectory $img (Get-Index)
    Write-Host ("{0,-28} {1,6} {2,5}  {3}" -f 'Name', 'LSN', 'Exec', 'Type/Dates')
    foreach ($e in $dir.Entries) {
        $d = $null
        if ((Get-Index).ContainsKey([int]$e.P)) { $d = Test-RioDescriptor $img (Get-Index)[[int]$e.P][0] }
        $ti = ''
        if ($d) { $ti = ('0x{0:X2} {1} {2} {3}' -f $d.Type, (Get-RioTypeName $d.Type), (Format-RioDate $d.Date1), (Format-RioDate $d.Date2)) }
        Write-Host ("{0,-28} {1,6} {2,5}  {3}" -f $e.Name, $e.P, $(if ($e.Executable) { 'x' } else { '' }), $ti)
    }
}

function Show-File {
    param([string]$Name)
    $dir = Get-RioDirectory $img (Get-Index)
    $e = $dir.Entries | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if (-not $e) { Write-Host "not in directory: $Name"; return }
    $pi = Get-RioPointerInfo $img $e.P
    Write-Host ("{0}: pointer block {1}, mirror {2}, {3} data blocks, extension sectors (LSN) {4}" -f $e.Name, $e.P, $pi.Secondary, $pi.Blocks.Count, ((@($pi.Extensions | ForEach-Object { $_ + 1 })) -join ','))
    if ((Get-Index).ContainsKey([int]$e.P)) {
        foreach ($l in (Get-Index)[[int]$e.P]) { Write-Host "descriptor sector: LSN $($l + 1)" }
        $d = Test-RioDescriptor $img (Get-Index)[[int]$e.P][0]
        Write-Host ("type 0x{0:X2}  dates {1} / {2}  attr [{3}]  desc blocks {4}  len@2A {5}" -f $d.Type, $d.Date1, $d.Date2, $d.Attr, $d.BlockCount, $d.Length2A)
    }
    Write-Host ("blocks (LSN of the first sector of each 2-sector block): " + ($pi.Blocks -join ' '))
    foreach ($pr in $pi.Problems) { Write-Host "problem: $pr" -ForegroundColor Yellow }
}

function Get-BlockOwners {
    # key = track*13 + block index in track -> index of the owning directory entry
    $dir = Get-RioDirectory $img (Get-Index)
    $owners = @{}
    $names = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($e in $dir.Entries) {
        [void]$names.Add($e.Name)
        $blocks = New-Object 'System.Collections.Generic.List[int]'
        $blocks.Add([int]$e.P)
        $pi = Get-RioPointerInfo $img ([int]$e.P)
        if ($pi.Secondary -gt 0) { $blocks.Add($pi.Secondary) }
        foreach ($ex in $pi.Extensions) { $blocks.Add($ex + 1) }
        foreach ($b in $pi.Blocks) { $blocks.Add($b) }
        foreach ($b in $blocks) {
            $i0 = $b - 1
            if ($i0 -lt 0) { continue }
            $key = [int][Math]::Floor($i0 / 26) * 13 + [int][Math]::Floor(($i0 % 26) / 2)
            $owners[$key] = $i
        }
        $i++
    }
    return [pscustomobject]@{ Owners = $owners; Names = $names }
}

function Show-Map {
    param([string]$Mode = '')
    $m = Get-RioAllocMap $img
    if (-not $m) { Write-Host 'allocation map not found'; return }
    if ($Mode -ieq 'owner') { Show-OwnerMap; return }
    $own = $null; $hl = -1
    if ($Mode) {
        $own = Get-BlockOwners
        if ($Mode -ine 'owner') {
            for ($k = 0; $k -lt $own.Names.Count; $k++) { if ($own.Names[$k] -ieq $Mode) { $hl = $k; break } }
            if ($hl -lt 0) { Write-Host "not in directory: $Mode"; return }
        }
    }
    $sym = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    Write-Host ("map at LSN {0}; disk id '{1}'; used sectors {2}, free {3}, type 0x{4:X2}" -f ($m.Lsn + 1), $m.DiskId, $m.UsedSectors, $m.FreeSectors, $m.DiskType)
    if (-not $Mode) { Write-Host 'cyl  side0          side1        (X = block allocated, . = free; 13 blocks per track)' }
    elseif ($hl -ge 0) { Write-Host ("cyl  side0          side1        (X = blocks of {0}, o = other allocated, . = free)" -f $own.Names[$hl]) }
    else { Write-Host 'cyl  side0          side1        (F = file, D = DIRECTORY, ? = allocated, no directory file owns it (system area / deleted files), ! = owned but marked free, . = free)' }
    for ($c = 0; $c -lt 77; $c++) {
        $line = ''
        foreach ($s in 0, 1) {
            $t = 2 * $c + $s
            $w = $m.Words[$t]
            for ($b = 0; $b -lt 13; $b++) {
                $alloc = (($w -band (1 -shl $b)) -ne 0)
                $o = -1
                if ($own -and $own.Owners.ContainsKey($t * 13 + $b)) { $o = $own.Owners[$t * 13 + $b] }
                if (-not $Mode) { $ch = $(if ($alloc) { 'X' } else { '.' }) }
                elseif ($hl -ge 0) { $ch = $(if ($o -eq $hl) { 'X' } elseif ($alloc) { 'o' } else { '.' }) }
                else { $ch = $(if ($o -ge 0) { if (-not $alloc) { '!' } elseif ($own.Names[$o] -ieq 'DIRECTORY') { 'D' } else { 'F' } } elseif ($alloc) { '?' } else { '.' }) }
                $line += $ch
            }
            $line += '  '
        }
        Write-Host ('{0,3}  {1}' -f $c, $line)
    }
}

function Write-MapChars {
    param([string]$Text)
    # colored output, one run of identical characters at a time
    $i = 0
    while ($i -lt $Text.Length) {
        $ch = $Text[$i]; $j = $i
        while ($j -lt $Text.Length -and $Text[$j] -ceq $ch) { $j++ }
        $run = $Text.Substring($i, $j - $i)
        switch -CaseSensitive ([string]$ch) {
            'd' { Write-Host $run -NoNewline -ForegroundColor Cyan }
            'p' { Write-Host $run -NoNewline -ForegroundColor DarkCyan }
            'e' { Write-Host $run -NoNewline -ForegroundColor Magenta }
            'f' { Write-Host $run -NoNewline -ForegroundColor Green }
            'R' { Write-Host $run -NoNewline -ForegroundColor Yellow }
            'A' { Write-Host $run -NoNewline -ForegroundColor White -BackgroundColor DarkRed }
            '#' { Write-Host $run -NoNewline -ForegroundColor Black -BackgroundColor DarkYellow }
            '!' { Write-Host $run -NoNewline -ForegroundColor White -BackgroundColor Red }
            'x' { Write-Host $run -NoNewline -ForegroundColor White -BackgroundColor Red }
            '.' { Write-Host $run -NoNewline -ForegroundColor DarkGray }
            default { Write-Host $run -NoNewline }
        }
        $i = $j
    }
}

function Show-OwnerMap {
    # one character per sector, one line per cylinder (side 0 | side 1)
    $m = Get-RioAllocMap $img
    if (-not $m) { Write-Host 'allocation map not found'; return }
    $dir = Get-RioDirectory $img (Get-Index)
    $cls = @{}
    $bad = New-Object System.Collections.ArrayList
    foreach ($e in $dir.Entries) {
        $isDir = ($e.Name -ieq 'DIRECTORY')
        $pi = Get-RioPointerInfo $img ([int]$e.P)
        $dc = if ($isDir) { 'R' } else { 'f' }
        $damaged = ($pi.Problems.Count -gt 0)
        if ($damaged) { [void]$bad.Add(('{0}: {1}' -f $e.Name, ($pi.Problems -join '; '))) }
        foreach ($b in @([int]$e.P, [int]$pi.Secondary)) {
            if ($b -le 0) { continue }
            $cls[$b - 1] = $(if ($damaged) { 'x' } else { 'd' })
            $cls[$b]     = $(if ($damaged) { 'x' } else { 'p' })
        }
        foreach ($ex in $pi.Extensions) { $cls[[int]$ex] = 'e'; $cls[[int]$ex + 1] = 'e' }
        foreach ($b in $pi.Blocks) { $cls[$b - 1] = $dc; $cls[$b] = $dc }
    }
    $cls[$m.Lsn] = 'A'; $cls[$m.Lsn + 1] = 'A'
    Write-Host ("map at LSN {0}; disk id '{1}'; used sectors {2}, free {3}" -f ($m.Lsn + 1), $m.DiskId, $m.UsedSectors, $m.FreeSectors)
    if ($bad.Count -gt 0) { Write-Host 'damaged:'; foreach ($x in $bad) { Write-Host ('  ' + $x) } }
    Write-Host ('      ' + ('01234567890123456789012345' + '  used   ' + '01234567890123456789012345' + '  used'))
    for ($c = 0; $c -lt 77; $c++) {
        Write-Host ('{0,3}   ' -f $c) -NoNewline
        foreach ($sd in 0, 1) {
            $t = 2 * $c + $sd
            $w = $m.Words[$t]
            $row = ''; $used = 0
            for ($k = 0; $k -lt 26; $k++) {
                $idx = $t * 26 + $k
                $alloc = (($w -band (1 -shl [int][Math]::Floor($k / 2))) -ne 0)
                if ($alloc) { $used++ }
                if ($cls.ContainsKey($idx)) { $ch = $(if ($alloc -or $cls[$idx] -ceq 'A') { [string]$cls[$idx] } else { '!' }) }
                else { $ch = $(if ($alloc) { '#' } else { '.' }) }
                $row += $ch
            }
            Write-MapChars $row
            Write-Host ('  {0,4}   ' -f $used) -NoNewline
        }
        Write-Host ''
    }
    Write-Host 'Legend: ' -NoNewline
    foreach ($it in @(@('d', 'descriptor'), @('p', 'pointer sector'), @('e', 'pointer extension'), @('f', 'file data'), @('R', 'directory data'), @('A', 'allocation map'), @('#', 'used, no owner found'), @('!', 'owned but marked free'), @('x', 'damaged file'), @('.', 'free'))) {
        Write-MapChars $it[0]; Write-Host (' ' + $it[1] + '   ') -NoNewline
    }
    Write-Host ''
}

function Find-Bytes {
    param([string]$Pattern)
    if ($Pattern -match '^0x([0-9A-Fa-f]+)$') {
        $h = $Matches[1]; $pat = New-Object byte[] ($h.Length / 2)
        for ($i = 0; $i -lt $pat.Length; $i++) { $pat[$i] = [Convert]::ToByte($h.Substring(2 * $i, 2), 16) }
    } else { $pat = [System.Text.Encoding]::ASCII.GetBytes($Pattern) }
    $hits = 0
    for ($l = 26; $l -lt $img.SectorCount; $l++) {
        $x = Get-RioSector $img $l
        for ($i = 0; $i -le $x.Length - $pat.Length; $i++) {
            $ok = $true
            for ($j = 0; $j -lt $pat.Length; $j++) { if ($x[$i + $j] -ne $pat[$j]) { $ok = $false; break } }
            if ($ok) { Write-Host ("LSN {0} offset 0x{1:X2}" -f ($l + 1), $i); $hits++; if ($hits -ge 200) { Write-Host '... (200 hits shown)'; return } }
        }
    }
    Write-Host "$hits hit(s)"
}

if ($Lsn -ge 1) { Show-Sector ($Lsn - 1); return }
if ($Track -ge 0 -and $Sector -ge 0) { Show-Sector (To-Lsn $Track $Sector); return }

Write-Host "MCZ2 sector explorer - $($img.SectorCount) sectors. Type '?' for help, 'q' to quit."
while ($true) {
    $line = Read-Host 'mcz2'
    if ($null -eq $line) { break }
    $parts = $line.Trim() -split '\s+', 2
    $cmd = $parts[0].ToLowerInvariant()
    $arg = if ($parts.Count -gt 1) { $parts[1] } else { '' }
    try {
        switch ($cmd) {
            'q' { return }
            '?' { Get-Help $PSCommandPath -Full | Out-String | Write-Host }
            's' { Show-Sector (Resolve-Lsn $arg) }
            'ts' { $a = $arg -split '\s+'; Show-Sector (To-Lsn ([int]$a[0]) ([int]$a[1])) }
            'cs' { $a = $arg -split '\s+'; Show-Sector (To-Lsn (2 * [int]$a[0] + [int]$a[1]) ([int]$a[2])) }
            'base' { $script:secBase = [int]$arg; Write-Host "sector numbering starts at $($script:secBase)" }
            'n' { Show-Sector ($script:cur + 1) }
            'p' { Show-Sector ($script:cur - 1) }
            't' { Show-Sector (To-Lsn ([int]$arg) $script:secBase) }
            'dir' { Show-Dir }
            'f' { Show-File $arg }
            'map' { Show-Map $arg }
            'find' { Find-Bytes $arg }
            'go' {
                $pi = Get-RioPointerInfo $img $script:cur
                Write-Host ("blocks: " + ($pi.Blocks -join ' '))
            }
            '' { }
            default { Write-Host "unknown command '$cmd'" }
        }
    } catch { Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red }
}
