<#
.SYNOPSIS
    Extracts all files (with metadata) from a Zilog MCZ/RIO 4.x disk image
    (77 cylinders x 2 sides x 26 sectors, raw image converted from IMD).

.PARAMETER ImagePath
    Path of the raw image.

.PARAMETER OutputPath
    Target folder. Default: <image name>_extract next to the image.

.PARAMETER IncludeOrphans
    Also recover descriptors that are not listed in the directory (deleted / stale files)
    into the sub folder _orphans.

.PARAMETER TrimFill
    Use the heuristic length (trim 0xFF/0xAA fill, text up to first 0xFF) instead of the descriptor's record formula.

.PARAMETER WriteFileInfo
    Write a k1520DiskTool style <name>.fileinfo next to each extracted file.

.PARAMETER RawBlocks
    Do not trim files to their real length; write the complete 512-byte blocks.

.EXAMPLE
    .\Extract-Mcz2Image.ps1 -ImagePath .\disk.img
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ImagePath,
    [string]$OutputPath,
    [switch]$IncludeOrphans,
    [switch]$RawBlocks,
    [switch]$TrimFill,
    [switch]$WriteFileInfo
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Mcz2Common.ps1')

$ImagePath = (Resolve-Path -LiteralPath $ImagePath).Path
if (-not $OutputPath) {
    $OutputPath = Join-Path (Split-Path -Parent $ImagePath) ([System.IO.Path]::GetFileNameWithoutExtension($ImagePath) + '_extract')
}
if (-not (Test-Path -LiteralPath $OutputPath)) { [void](New-Item -ItemType Directory -Path $OutputPath) }

$img = Open-RioImage $ImagePath
if ($img.Bytes.Length -ne 1021696) {
    Write-Warning "Unexpected image size $($img.Bytes.Length) (expected 1021696 = 26x128 + 3978x256)."
}

Write-Host "Scanning descriptors ..."
$index = Get-RioDescriptorIndex $img
$dir = Get-RioDirectory $img $index
$map = Get-RioAllocMap $img

$md5 = [System.Security.Cryptography.MD5]::Create()
$usedNames = @{}
$files = New-Object System.Collections.ArrayList
$warnings = New-Object System.Collections.ArrayList

function Export-RioFile {
    param([string]$Name, [int]$P, [string]$Folder, [string]$Prefix, [bool]$Orphan)

    $pi = Get-RioPointerInfo $img $P
    $descLsns = @()
    if ($index.ContainsKey($P)) { $descLsns = @($index[$P]) }
    $desc = $null
    foreach ($l in $descLsns) {
        $d = Test-RioDescriptor $img $l
        if ($d -and ($d.Name -ceq $Name -or $Orphan)) { $desc = $d; break }
    }
    $problems = New-Object System.Collections.ArrayList
    foreach ($pr in $pi.Problems) { [void]$problems.Add($pr) }
    if (-not $desc) { [void]$problems.Add('no matching descriptor found') }
    if ($pi.Blocks.Count -eq 0) {
        [void]$problems.Add('no data blocks')
        return [pscustomobject]@{ Name = $Name; Problems = @($problems); Written = $false }
    }

    # the mirror pointer sector must be identical
    $mirrorOk = $null
    if ($pi.Secondary -ge 26 -and $pi.Secondary -lt $img.SectorCount -and $pi.Secondary -ne $P) {
        $a = Get-RioSector $img $P; $b = Get-RioSector $img $pi.Secondary
        $mirrorOk = ([Convert]::ToBase64String($a) -ceq [Convert]::ToBase64String($b))
        if (-not $mirrorOk) { [void]$problems.Add("mirror pointer sector $($pi.Secondary) differs") }
    }

    $data = Read-RioBlocks $img $pi.Blocks
    $len = $data.Length
    $src = 'raw-blocks'
    if (-not $RawBlocks) {
        $r = Get-RioFileLength $data $desc ([bool]$TrimFill)
        $len = $r.Length; $src = $r.Source
    }
    $out = New-Object byte[] $len
    [Array]::Copy($data, 0, $out, 0, $len)

    $safe = Get-SafeFileName ($Prefix + $Name)
    $key = (Join-Path $Folder $safe).ToLowerInvariant()
    $n = 2; $final = $safe
    while ($usedNames.ContainsKey($key)) { $final = "$safe~$n"; $key = (Join-Path $Folder $final).ToLowerInvariant(); $n++ }
    $usedNames[$key] = $true
    if (-not (Test-Path -LiteralPath $Folder)) { [void](New-Item -ItemType Directory -Path $Folder) }
    $target = Join-Path $Folder $final
    [System.IO.File]::WriteAllBytes($target, $out)

    if ($WriteFileInfo -and $desc) {
        $fi = Get-RioFileInfoText -Name $Name -Desc $desc -LastBytes $desc.LastBytes
        [System.IO.File]::WriteAllText(($target + '.fileinfo'), $fi, (New-Object System.Text.UTF8Encoding($false)))
    }
    $hash = ([BitConverter]::ToString($md5.ComputeHash($out))).Replace('-', '').ToLowerInvariant()
    $info = [ordered]@{
        Name              = $Name
        OutputFile        = $final
        Orphan            = $Orphan
        PointerBlock      = $P
        MirrorPointerBlock = $pi.Secondary
        DescriptorLsns    = @($descLsns | ForEach-Object { $_ + 1 })
        MirrorIdentical   = $mirrorOk
        TypeByte          = $(if ($desc) { '0x{0:X2}' -f $desc.Type } else { $null })
        TypeName          = $(if ($desc) { Get-RioTypeName $desc.Type } else { $null })
        Date1             = $(if ($desc) { Format-RioDate $desc.Date1 } else { $null })
        Date2             = $(if ($desc) { Format-RioDate $desc.Date2 } else { $null })
        AttributeBytes    = $(if ($desc) { $desc.Attr } else { $null })
        DescriptorRecords = $(if ($desc) { $desc.Records } else { $null })
        RecordLength      = $(if ($desc) { $desc.RecLen } else { $null })
        BytesInLastRecord = $(if ($desc) { $desc.LastBytes } else { $null })
        BlockCount        = $pi.Blocks.Count
        ExtensionSectors  = @($pi.Extensions | ForEach-Object { $_ + 1 })
        Blocks            = @($pi.Blocks)
        BlockBytes        = $data.Length
        SizeBytes         = $len
        LengthSource      = $src
        MD5               = $hash
        Problems          = @($problems)
    }
    [void]$files.Add([pscustomobject]$info)
    foreach ($pr in $problems) { [void]$warnings.Add("${Name}: $pr") }
    return [pscustomobject]@{ Name = $Name; Problems = @($problems); Written = $true }
}

$listed = @{}
$count = 0
foreach ($e in $dir.Entries) {
    $listed[[int]$e.P] = $true
    if ($e.P -eq $dir.RootP) { continue }   # the directory file itself
    $r = Export-RioFile -Name $e.Name -P $e.P -Folder $OutputPath -Prefix '' -Orphan $false
    if ($r.Written) { $count++ }
    Write-Host ("  {0,-28} {1}" -f $e.Name, $(if ($r.Problems.Count) { 'WARN: ' + ($r.Problems -join '; ') } else { 'ok' }))
}

if ($IncludeOrphans) {
    $orph = Join-Path $OutputPath '_orphans'
    foreach ($k in ($index.Keys | Sort-Object)) {
        $P = [int]$k
        if ($listed.ContainsKey($P) -or $P -eq $dir.RootP) { continue }
        $d = Test-RioDescriptor $img $index[$k][0]
        if (-not $d) { continue }
        $pi = Get-RioPointerInfo $img $P
        if (-not $pi.Ok) { continue }
        $r = Export-RioFile -Name $d.Name -P $P -Folder $orph -Prefix ("{0:0000}_" -f $d.Lsn) -Orphan $true
        if ($r.Written) { Write-Host ("  [orphan] {0}" -f $d.Name) }
    }
}

$allocInfo = $null
if ($map) {
    $allocInfo = [ordered]@{
        MapSector = $map.Lsn; DiskId = $map.DiskId; DiskType = ('0x{0:X2}' -f $map.DiskType)
        UsedSectors = $map.UsedSectors; FreeSectors = $map.FreeSectors
        TrackWords = @($map.Words | ForEach-Object { '{0:X4}' -f $_ })
    }
} else { [void]$warnings.Add('allocation map not found') }

$manifest = [ordered]@{
    Image      = [System.IO.Path]::GetFileName($ImagePath)
    ImageBytes = $img.Bytes.Length
    Geometry   = '77 cylinders x 2 sides x 26 sectors; cyl0/side0 128 byte, rest 256 byte; block = 2 sectors'
    RootDirectoryBlock = $dir.RootP
    AllocationMap = $allocInfo
    FileCount  = $files.Count
    RawBlocks  = [bool]$RawBlocks
    Warnings   = @($warnings)
    Files      = @($files)
}
$json = $manifest | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText((Join-Path $OutputPath '_manifest.json'), $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "Disk id : $(if ($map) { $map.DiskId } else { '?' })"
Write-Host "Files   : $count extracted to $OutputPath"
if ($warnings.Count) { Write-Host "Warnings: $($warnings.Count) (see _manifest.json)" -ForegroundColor Yellow }
