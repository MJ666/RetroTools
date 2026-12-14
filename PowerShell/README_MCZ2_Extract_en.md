# MCZ2 image tools (Zilog MCZ/RIO 4.2)

PowerShell tools for raw disk images of the Zilog MCZ/RIO 4.x file system
(77 cylinders, 2 sides, 26 sectors per track, converted from IMD).

| File | Purpose |
|---|---|
| `Mcz2Common.ps1` | Shared functions. Must stay in the same folder as the two scripts. |
| `Extract-Mcz2Image.ps1` | Extracts all files with metadata. |
| `MCZ2-SectorExplorer.ps1` | Interactive sector viewer with record decoding. |

## Extract-Mcz2Image.ps1

```powershell
.\Extract-Mcz2Image.ps1 -ImagePath .\disk.img
.\Extract-Mcz2Image.ps1 -ImagePath .\disk.img -OutputPath D:\out -WriteFileInfo -IncludeOrphans
```

| Parameter | Meaning |
|---|---|
| `-ImagePath` | Raw image (expected size 1021696 bytes). |
| `-OutputPath` | Target folder. Default: `<image name>_extract` next to the image. |
| `-WriteFileInfo` | Writes `<name>.fileinfo` per file (layout of Extract-MczImage.ps1 / k1520DiskTool). |
| `-IncludeOrphans` | Also recovers descriptors that are not in the directory (deleted or stale files) into `_orphans`. |
| `-TrimFill` | Heuristic file length (strip 0xFF/0xAA fill, text up to first 0xFF) instead of the descriptor formula. |
| `-RawBlocks` | Write the complete 512-byte blocks without trimming. |

Output: the files, `_manifest.json` (disk id, allocation map, per file: pointer blocks, block list, type, dates,
attributes, size, length source, MD5, problems) and optionally `.fileinfo` files. Problems (missing descriptor,
mirror pointer sector differs, bad pointers) are reported as warnings and listed in the manifest.

### File length

Default: `(records - 1) * record length + bytes in last record` (descriptor 0x0D, 0x0F, 0x16). This is exact for text
files. Programs keep their padding up to the full last record. If the formula is
invalid the older heuristic is used (`LengthSource` in the manifest shows which rule applied).

### .fileinfo

Same layout as Extract-MczImage.ps1: `fs=udos`, `name`, `typ` (P/D/A/B), `eig` (W E L S R F or `-`), `start`
(entry point, type P only), `satz` (record length), `block` (block length), `rest` (bytes in last record),
`segment` (`start:length` decimal), `mem` (`low:high:stack`), `zusatz`, `erst`, `geaend`.
Assumptions: `zusatz` = descriptor subtype (bits 0-3); several segments are separated by a space; `start`/`mem` are `0000` for types other than P. Invalid dates are written as `000000` plus a comment line.

## MCZ2-SectorExplorer.ps1

```powershell
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img            # interactive
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img -Lsn 1145   # dump one sector (LSN counted from 1)
.\MCZ2-SectorExplorer.ps1 -ImagePath .\disk.img -Track 44 -Sector 0
```

| Command | Meaning |
|---|---|
| `s <lsn>` / `s 0x478` / `s <track>:<sec>` | Show sector (hex, ASCII, classification and decoded record). |
| `ts <track> <sec>` | By track (cyl*2+side, 0..153) and sector. |
| `cs <cyl> <side> <sec>` | By cylinder, side and sector. |
| `base 0` / `base 1` | Sector numbering 0..25 (default) or 1..26 (IMD style) for input and output. |
| `t <track>` | First sector of a track. |
| `n` / `p` | Next / previous sector. |
| `dir` | Directory listing with type and dates. |
| `f <name>` | Descriptor sectors, pointer block, extensions and block list of a file. |
| `go` | Block list of the current sector if it is a pointer sector. |
| `map` | Allocation map per cylinder (X = allocated block). |
| `map owner` | Allocation map per sector (like the MCZ explorer): `d` descriptor, `p` pointer sector, `e` extension, `f` file data, `R` directory data, `A` allocation map, `#` used but no owner, `!` owned but marked free, `x` damaged, `.` free. The output is colored. |
| `map <name>` | Allocation map highlighting the blocks of one file (X). |
| `find <text>` / `find 0x<hex>` | Search all sectors. |
| `q` | Quit. |

Decoded records: file descriptor, pointer sector, pointer extension sector.

## Disk format (derived from the images)

**Geometry.** The image is cylinder-interleaved: cyl0/side0, cyl0/side1, cyl1/side0, ... Cylinder 0 / side 0 has
26 x 128 bytes (0xD00 bytes), every other track 26 x 256 bytes. LSN = logical sector number counted
from 1 in file order (LSN 1..26 = the 128-byte sectors of track 0); offset = `0xD00 + (LSN-27)*256` for LSN >= 27.
Track = (LSN-1) div 26 (cyl*2+side), sector within the track = (LSN-1) mod 26 (counted from 0; `base 1` shows 1..26).

**Blocks.** The allocation unit is a block of 2 sectors (512 bytes) = LSN b and b+1 with odd b (even sector
numbers 0, 2, 4 ... within the track when counted from 0). All pointers name a block by the LSN of its FIRST sector.
For a file, the pointer value is the LSN of the descriptor sector; the pointer sector is the next sector (LSN+1).

**Descriptor sector** (256 bytes, stored twice: primary and mirror)

| Offset | Meaning |
|---|---|
| 0x04 | File ID = pointer block of the file |
| 0x06 | Back pointer to the directory entry |
| 0x08 / 0x0A | First / last data record (FFFF = none) |
| 0x0C | Type: bit 7 P, 6 D, 5 A, 4 B; bits 0-3 subtype |
| 0x0D | Number of records (u16) |
| 0x0F / 0x11 | Record length / block length |
| 0x13 | Properties: 7 W, 6 E, 5 L, 4 S, 3 R, 2 F |
| 0x14 | Entry point (type P) |
| 0x16 | Bytes in last record |
| 0x18 / 0x20 | Creation / modification date, ASCII YYMMDD |
| 0x28 | Segment list (start, length), type P |
| 0x7A / 0x7C / 0x7E | LOW / HIGH / STACK (type P) |
| 0x80 | Mirror pointer block |
| 0x88 | Name length, then the name |

The descriptor is not always located directly before its pointer sector (a descriptor may have been overwritten). It is found through
the word at 0x04.

**Pointer sector.** Byte 0 = count, byte 1 = 1. Entries start at 0x0A: e0 = primary pointer block, e1 = mirror,
e2 = primary, e3..e[count] = data blocks in file order. The word at offset 4 (and 8) can name an extension block.
Primary and mirror pointer sectors are identical.

**Extension sector** (large files whose block list does not fit into the pointer sector). Located at (extension block id - 1).
Byte 0 = count, byte 1 = 2, e0 = owner, e1..e[count] = further data blocks that continue the list of the pointer sector.

**Directory.** A normal file named `DIRECTORY`. Entries: `[length | 0x80 for programs][name][word: pointer block]`,
terminated by 0xFF. The first entry is the directory itself.

**Allocation map** (LSN 1253/1254). 24-byte disk id, then 154 words from 0x18, one per track: bit n = block n of
the track is allocated (13 blocks, bits 13..15 are padding set to 1). Used sectors (u32 at 0x177), disk type (byte
0x17B), free sectors (u32 at 0x17C). Used + free sectors = total number of sectors, matching the bitmap.

**Files outside the directory.** Descriptors that are not listed in the directory are leftovers of deleted files. `-IncludeOrphans` recovers them.

## Open points

* Meaning of descriptor fields 0x00, 0x02 and the words at 0x82 / 0x84 is unknown.
* Subdirectories were not found in the examined images; only the root `DIRECTORY` is evaluated.
* Images with a different size or geometry are not supported (a warning is printed for other sizes).
