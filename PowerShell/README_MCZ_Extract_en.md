# MCZ image tools

Three PowerShell scripts for floppy images of the Zilog MCZ (RIO/ZDOS file system):

| Script | Purpose |
|---|---|
| `Extract-MczImage.ps1` | Extracts all files with their metadata (`manifest.csv`, `.fileinfo`, timestamps). |
| `MCZ-SectorExplorer.ps1` | Looks around in an image: allocation map, sectors, pointers, CRC, files. Read-only. |
| `Update-MczCrc.ps1` | Calculates missing sector CRCs (stored CRC `0000`) and saves the result as a new image. |

Language of all scripts: English.

## 1. Image format

- 77 tracks x 32 sectors x 136 bytes = 335104 bytes, stored in track/sector order. Some images have a 78th track (track 77, 339456 bytes); the scripts detect this from the image size. The allocation map statistics (used/free sectors) always cover tracks 0-76.
- Sector (136 bytes): sector number (`0x80 | sector`), track number, 128 data bytes, back pointer (2), forward pointer (2), CRC (2).
- Pointers are (sector, track); `FFFF` marks the end of a chain.
- CRC: CRC-16, polynomial `0x8005`, initial value 0, MSB first, stored big endian. It covers the 134 bytes before it (header, data, both pointers). A stored CRC of `0000` means "no CRC recorded" (utility disks); such a sector is treated as correct and counted separately.
- Files are doubly linked chains of records. A record is 1 to 8 physically consecutive sectors; only the first sector of a record carries meaningful pointers.
- The file `DIRECTORY` holds the entries `[length+S bit][name][sector][track]`, terminated by `FF`. Each file has a descriptor (one sector).

### Descriptor (offsets in the 128 data bytes, little endian)

| Offset | Meaning |
|---|---|
| 0x04-0x05 | file ID |
| 0x06-0x07 | directory sector that holds the entry |
| 0x08-0x09 / 0x0A-0x0B | first / last record |
| 0x0C | type: bit 7 P, bit 6 D, bit 5 A, bit 4 B, bits 0-3 subtype |
| 0x0D-0x0E | number of records |
| 0x0F-0x10 | record length in bytes |
| 0x11-0x12 | block length |
| 0x13 | properties: bit 7 W write protected, 6 E erase protected, 5 L locked attributes, 4 S secret, 3 R random access, 2 F force load, 1-0 reserved |
| 0x14-0x15 | entry point |
| 0x16-0x17 | bytes in the last record |
| 0x18-0x1D | creation date, ASCII `YYMMDD` |
| 0x20-0x25 | last modification date, ASCII `YYMMDD` |
| 0x28... | up to 16 memory segments (start, length); unused = `FFFF` |
| 0x7A / 0x7C / 0x7E | LOW / HIGH / STACK |

Bit assignments of type and properties follow the Z80-RIO manual (OPEN request). 

Directory entry: 1 byte (bits 0-6 name length, max. 32; bit 7 property S), the name, 2 bytes descriptor address (sector, track). In the manifest, `NameFlags` is `0x80` if bit 7 is set.

### Allocation map

Track 23, sectors 0-2; the 3 x 128 data bytes are read as one block of 384 bytes.

| Offset | Meaning |
|---|---|
| 0x000-0x017 | DSKID: disk name (24 bytes) |
| 0x018-0x14F | SECMAP: bitmap, 4 bytes per track (78 x 4 = 312 bytes, track 77 does not exist); set bit = sector in use |
| 0x150-0x176 | TRKMAP: 39 bytes (78 / 2), one nibble per track (high nibble = even track, low nibble = odd track); values see below |
| 0x177-0x178 | number of used sectors (little endian) |
| 0x179-0x17A | quarter tracks used (little endian) |
| 0x17B | unallocated tracks (little endian) |
| 0x17C-0x17D | number of free sectors (little endian) |

TRKMAP values (one nibble per track):

| Value | Meaning |
|---|---|
| `F` | DIRECTORY TRACK UNAVAILABLE: used for the directory track (track 22) |
| `8` | SYSTEM TRACKS UNAVAILABLE: entered for the two additional tracks occupied on a system disk (tracks 21 and 23 in the sample image) |
| `7` | UNALLOCATED SINGLE SECTOR TRACKS |
| `3` | initial value of the first 22 tracks; the source does not comment on its exact meaning |

Bit order: sector `s` of a track is byte `s / 8`, bit `7 - (s mod 8)` (byte by byte, most significant bit first). With this order every sector that belongs to a file is marked as used in the sample images. For all three sample images, used + free = 2464 and both numbers match the bitmap.

## 2. Extract-MczImage.ps1

```powershell
.\Extract-MczImage.ps1 -Image .\disk.MCZ -OutDir .\out
.\Extract-MczImage.ps1 .\disk.MCZ -LogDetail -DotsToUnderscore
```

For every directory entry the script writes the file, a `<file>.fileinfo` and one row in `manifest.csv`.

| Parameter | Meaning |
|---|---|
| `-Image` | Image file (mandatory, position 0). |
| `-OutDir` | Target folder (default: `<image name>_extract` next to the image). |
| `-ListOnly` | Only read the directory and write `manifest.csv`; extract no files. |
| `-TextCrLf` | Convert CR to CR+LF in text files (type A). |
| `-NoTimestamps` | Do not set file times from the descriptor dates. Otherwise creation time = first date, last write time = second date; the result is in the manifest column `TimestampStatus`. |
| `-NoFileInfo` | Do not write the `.fileinfo` files. |
| `-Log` | Also write all output to `<OutDir>\extract.log`. |
| `-LogDetail` | Implies `-Log`; additionally logs every sector (header, pointers, stored/calculated CRC, result) and the record chain of every file. |
| `-NoCrcCheck` | Check only the sector header, not the CRC. |
| `-NoSalvage` | A damaged sector ends the file. By default it is filled with 0x00 and the chain continues via the back pointer of the next record; the file gets the status `Partial ...`. |
| `-RecoverOrphans` | Also extract descriptors without a directory entry as `ORPHAN_<sector>_<track>` (the name is lost; descriptors of deleted files may show up too). |
| `-NoMapCheck` | Skip the allocation map check (see below). |
| `-DotsToUnderscore` | `FORLIB.OBJ` becomes `FORLIB_OBJ` (as in the k1520DiskTool examples). The original name stays in `name=`. |
| `-Tracks`, `-SectorsPerTrack` | Geometry. `-Tracks` is detected from the image size by default (335104 bytes = 77 tracks, 339456 bytes = 78 tracks); `-SectorsPerTrack` is 32. |

### Output

- **`manifest.csv`** (`;` separated, UTF-8): Name, NameFlags, Type, TypeLetter, Subtype, Properties, PropertyLetters, EntryPoint, Low, High, Stack, Segments, RecordLength, Records, Size, Created, Modified, CreatedDate, ModifiedDate, TimestampStatus, DescriptorAddress, FirstRecord, LastRecord, Status, OutputFile, DescriptorHex, UserAreaHex.
- **`.fileinfo`** in the key=value format of k1520DiskTool: `fs, name, typ, eig, start, satz, block, rest, segment, mem, zusatz, erst, geaend`. The keys are German on purpose. `eig` is `-` if no property bit is set; `segment` is empty and `mem` is `0000:0000:0000` if the descriptor holds none. Invalid dates are written as `000000` with a comment.
- **Status values:** `OK`, `Partial: damaged records (filled with 0x00): ...`, `Pointer error at record ...`, `Directory file (not extracted)`, `Damaged descriptor sector ...`.

### Allocation map check

Unless `-NoMapCheck` is given, the script decodes the allocation map (track 23, sectors 0-2) and reports in the console and in the log: disk name, used/free sectors from the statistics, and whether they agree with the bitmap. It then compares the bitmap with the sectors of all files found (descriptors, record chains, directory, the map itself): sectors of files that are marked *free* are a warning; sectors marked *used* without an owner are only counted (deleted files, reserved/system area, chains that cannot be reached because of damage). With `-LogDetail` the log lists them per track (`[MAP]` lines).

### Damaged images

Some dumps have damaged sectors (typically sector 0 of many tracks: wrong header, wrong CRC). The script then

1. finds `DIRECTORY` only through intact sectors;
2. falls back to a scan of all sectors for directory entries if the directory file is unusable;
3. replaces damaged sectors by 0x00 and finds the next record through the back pointer index (salvage);
4. reports everything as a warning and in the manifest status.

### Timestamps

The descriptor dates are two-digit years (1977-1980 in the sample images). Windows file systems that cannot store the date (for example FAT/exFAT before 1980) change or reject it; the script reads the times back and reports differences in `TimestampStatus`. A few files have an invalid creation date (`FF00FF00FF00`); no time is set for that value.

## 3. MCZ-SectorExplorer.ps1

```powershell
.\MCZ-SectorExplorer.ps1 .\disk.MCZ                          # command prompt "mcz:" (default)
.\MCZ-SectorExplorer.ps1 .\disk.MCZ -Command "info; check"   # run commands and exit
.\MCZ-SectorExplorer.ps1 .\disk.MCZ -Command "sector 0 22" -Interactive
```

| Parameter | Meaning |
|---|---|
| `-Image` | Image file (mandatory, position 0). |
| `-Command` | Commands separated by `;`. The script exits afterwards unless `-Interactive` is given. |
| `-Interactive`, `-i` | Open the command prompt. This is the default without `-Command`; only needed together with `-Command`. |
| `-MapTrack` | Optional. Track of the allocation map (default 23). `-MapTrack` alone and `-MapTrack 23` are both fine; normally omit it. |
| `-NoColor` | Plain text output. |
| `-Tracks`, `-SectorsPerTrack` | Geometry. `-Tracks` is detected from the image size by default (335104 bytes = 77 tracks, 339456 bytes = 78 tracks); `-SectorsPerTrack` is 32. |

### Commands

Sector addresses are `<s> <t>` or `<s>/<t>` (sector, track, decimal; `0x..` also works).

| Command | Meaning |
|---|---|
| `info` | Disk name, statistics versus bitmap, TRKMAP, state of the map sectors, directory state. |
| `map [alloc\|owner]` | Grid of all sectors. `alloc`: `#` used, `.` free, `x` damaged (sector/track header wrong, or stored CRC wrong and not `0000`). `owner`: `d` descriptor, `f` file data, `R` directory, `A` allocation map, `#` used but no owner, `!` owned but marked free, `x` damaged. |
| `track <t>` | All sectors of a track: header, pointers, CRC, bitmap bit, owner. |
| `sector <s> <t> [n]` | `n` consecutive sectors starting at `<s>/<t>` (default 1): header, pointers, CRC, bitmap, owner, hex dump, interpretation (descriptor or directory entries). |
| `next` / `prev` | Follow the forward / back pointer of the current sector. |
| `ls` | Directory listing (type, properties, records, size, dates, descriptor, chain state). |
| `desc <s> <t>` or `desc <name>` | Decode a descriptor record field by field: offset, raw bytes, value (type and property bits spelled out, dates, segments, LOW/HIGH/STACK), hex dump of the user area, and plausibility checks (type bit, pointers, back pointer of the first record, directory entry, dates, record chain). Also useful to test whether a sector is a descriptor at all. |
| `file <name>` | Descriptor and sector chain of a file (wildcards `*` `?`). |
| `owner <s> <t>` | Which file a sector belongs to. |
| `find <text>` | Search ASCII text in all sectors; `find hex 1A2B3C` searches bytes. Matches across two sectors are not found. |
| `check` | Cross-check: statistics versus bitmap, bitmap versus files, damaged sectors, record chains. |
| `help`, `quit` | |

### Reading the `check` result

- *Used/free differ from the bitmap*: the statistic fields and the bitmap disagree.
- *Belongs to a file but is marked free*: should not happen on a consistent disk.
- *Marked used but no owner*: not an error by itself; deleted files, reserved or system areas (for example track 21 and the rest of tracks 22 and 23 on the RIO 2.2 image), or chains that cannot be reached because of damage.
- *Damaged sectors*: header or CRC wrong; the affected files are listed.

If the `DIRECTORY` descriptor is damaged, the explorer uses the same sector scan as the extractor and says so in `info`.

## 4. Update-MczCrc.ps1

Some images (for example utility disks) have the CRC `0000` in their sectors. The script calculates the missing CRCs and saves the result as a **new** image; the source image is never changed.

```powershell
.\Update-MczCrc.ps1 .\utility.MCZ                          # writes utility_crc.MCZ
.\Update-MczCrc.ps1 .\utility.MCZ .\fixed.MCZ -ListOnly   # report only
```

| Parameter | Meaning |
|---|---|
| `-Image` | Source image (mandatory, position 0). |
| `-OutImage` | New image (position 1). Default: `<name>_crc<extension>` next to the source. Must differ from the source. |
| `-IncludeBadHeaders` | Also calculate the CRC of sectors with CRC `0000` whose sector/track header is wrong. |
| `-ListOnly` | Report only; write no file. |
| `-Force` | Overwrite an existing `-OutImage`. |
| `-Tracks`, `-SectorsPerTrack` | Geometry. `-Tracks` is detected from the image size by default (335104 bytes = 77 tracks, 339456 bytes = 78 tracks); `-SectorsPerTrack` is 32. |

Rules: stored CRC `0000` and correct header: CRC is calculated and stored. Stored CRC `0000` and wrong header: unchanged (unless `-IncludeBadHeaders`). Stored CRC not `0000`: unchanged; wrong ones are reported as a warning. The script reads the new image back and reports how many sectors still have no CRC or a wrong CRC.

## 5. Sample results

| Image | Disk name | Used / free | Files |
|---|---|---|---|
| `13-3001-03_MCZ-PDS_RIO_2-2` | `13-3001-03 MCZ RIO 2.2` | 1904 / 560 | 69 entries |
| `13-3208-02_RIO_COMMANDS_SOURCE_1_OF_2` | `13-3208-02 RIO CMD S1` | 2220 / 244 | 26 entries |
| `13-3222-02_RIO_EDIT_SOURCES_REL_2_2` | `13-3222-02 RIO EDIT SRCS` | 773 / 1691 | 21 entries (DIRECTORY descriptor damaged) |

## 6. Known limits

- The meaning of the TRKMAP value `3` is not commented in the source.
- Damaged sectors cannot be reconstructed; their content is lost (zero-filled on extraction).
- Whether k1520DiskTool accepts `.fileinfo` files for A and B files with empty `segment=` is not verified.
