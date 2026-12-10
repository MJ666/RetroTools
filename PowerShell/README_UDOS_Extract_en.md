# UDOS/NDOS Disk Format and Tools

Documentation for `Extract-UDOS.ps1` (version 2.0) and `Sektor-Explorer.ps1`, and for the
underlying file system of the Robotron P8000 (operating system UDOS, file management system NDOS).

Sources: *UDOS System Manual* (EAW, edition 12/86, sect. 5), the document `UDOS.TEXT` (disk layout,
allocation map, directory, descriptor, pointer sectors) and the handbook of the k1520DiskTool
(project k1520emu).

## 1. Disk Geometry

| Parameter | Value |
|---|---|
| Sector size | 256 bytes |
| Sectors/track | 32 (double-sided; sectors 0–15 head 0, 16–31 head 1) |
| Tracks | 80 (0–79) |
| Bytes/track | 8192 |
| Image size | 655,360 bytes |

```
Offset(Record, Track) = Track × 8192 + Record × 256        Record 0–31, Track 0–79
```

A **disk address** always consists of two bytes: `(record/sector, track)`. Track and sector
numbers are given in hexadecimal in the documents (track `16H` = 22, `17H` = 23).

## 2. Fixed Locations on Every Formatted Disk

| Address (Record, Track) | Offset | Content |
|---|---|---|
| (0, 22) | `0x2C000` | Descriptor of the DIRECTORY |
| (2, 22) | `0x2C200` | First pointer sector of the DIRECTORY |
| (0, 23) and (1, 23) | `0x2E000` | Disk allocation map (180H bytes) |

## 3. File Structure: Four Stages

```
Directory entry → Descriptor → Pointer sector(s) → Data records
 (name + pointer)  (metadata)   (address list)      (content)
```

The directory entry does **not** point to the data but to the descriptor. The descriptor refers to
the first pointer sector, which holds the (possibly non-contiguous) list of all data records.

### 3.1 Directory

The directory is itself a file (type D). It is read via its descriptor at (0, 22) and that
descriptor's pointer sector chain; each data record (256 bytes) holds entries, terminated by `0xFF`:

| Field | Size | Content |
|---|---|---|
| Length byte | 1 | Bits 0–6 name length (1–32), bit 7 = secret flag |
| Name | 1–32 bytes | ASCII |
| Pointer | 2 bytes | Address `(record, track)` of the **descriptor** |

An entry never spans two records; a record whose first byte is `0xFF` is empty.

### 3.2 Descriptor (always 256 bytes)

| Offset | Field |
|---|---|
| 06/07 | Back pointer to the directory record |
| 08/09 | Pointer to the first data record (`FF FF` = none) |
| 0A/0B | Pointer to the last data record |
| 0C | Type/subtype (bit 4 = B, 5 = A, 6 = D, 7 = P; bits 0–3 = subtype) |
| 0D/0E | Number of data records (16-bit little endian) |
| 0F/10 | Record length (80H … 1000H, usually 100H) |
| 11/12 | Block length |
| 13 | Properties (bit 7 = W, 6 = E, 5 = L, 4 = S, 3 = R, 2 = F) |
| 14/15 | Entry point (type P only) |
| 16/17 | Byte count in last record |
| 18–1F | Creation date (ASCII `YYMMDD` + 2 bytes) |
| 20–27 | Date of last modification |
| 28–77 | Segment list (type P only): 4 bytes each, start + length, terminated by `00 00 00 00` |
| 7A/7B | Low address (type P only) |
| 7C/7D | High address (type P only) |
| 7E/7F | Stack size (type P only) |
| 80/81 | Pointer to the **first pointer sector** |

Notes:
- **Byte count in last record = 0** (or larger than the record length) is treated by the script as
  "last record full" (`effective_byte_count_last_record`).
- Dates: a year ≥ 70 is read as 19xx, otherwise as 20xx (`*_iso` fields in the JSON).
- Plausibility check (`corrupt`): record count larger than the number of sectors on the disk, or
  record length 0 or > 4096.

### 3.3 Pointer Sector (always 256 bytes)

Bytes `00H`–`F9H` form **125 address slots** of 2 bytes each:

| Offset | Content |
|---|---|
| 00H–F9H | Addresses `(record, track)` of the data records in actual order |
| FA/FB | ADRCTR – byte offset of the last entry |
| FC/FD | BCKZGR – address of the previous pointer sector (or of the descriptor) |
| FE/FF | FORZGR – address of the next pointer sector, `FFFF` = end of chain |

- In the **first** pointer sector, slot 0 (bytes 00/01) holds the **address of the descriptor**; the
  data addresses start at `02H` (max. 124).
- In all **continuation blocks** the data addresses already start at `00H` (max. 125). Bytes 00/01
  are *not* a back pointer there.

A data record occupies `record length / 256` consecutive sectors (at least one).

File size = `(record count − 1) × record length + byte count in last record`.

## 4. Disk Allocation Map (track 23, sectors 0–1)

| Offset | Content |
|---|---|
| 000–017 | Disk name (24 bytes, padded with `0D`) |
| 018–157 | 4 bytes per track, 1 bit per sector (1 = used); bit 7 of the first byte = sector 0 |
| 158–176 | Fill bytes (see 4.2) |
| 177/178 | Number of used sectors (little endian) |
| 179 | unused (00H) |
| 17A | Sectors per track (20H or 10H) |
| 17B | Number of formatted tracks (50H or 28H) |
| 17C/17D | Number of free sectors |

### 4.1 Checks performed by Extract-UDOS.ps1

The script repeats the two checks of the UDOS `STATUS` command and additionally compares the map
with all files:

| Code | Severity | Meaning |
|---|---|---|
| `STATS_SUM` | Warning | used + free is not a multiple of 32 or exceeds 2560 (*DISK STATISTICS ARE INCONSISTENT*) |
| `STATS_ALLOC` | Warning | stored counters ≠ bits counted in the map (*ALLOCATION IS INCONSISTENT*) |
| `UNALLOCATED_REF` | Error | a sector used by a descriptor, pointer sector, data record or the directory is marked **free** in the map – data may be overwritten |
| `CROSS_LINK` | Error | a sector is used by more than one file |
| `INVALID_REF` | Error | address outside the disk |
| `STATS_COVERAGE` | Info | the statistics cover fewer than 80 tracks |
| `ORPHAN` | Info | marked used, but not used by any file |

### 4.2 Characteristics of P8000 Disks

- The counters cover **77 tracks (2464 sectors)**, not 2560. Tracks 77–79 are not part of the
  statistics; tracks 78 and 79 carry a fill pattern (16 of 32 sectors each marked used).
- Fields 17A/17B contain `00` and `4A`/`4B` instead of sectors/track and tracks (`20H`/`50H`) as in
  UDOS.TEXT; they are only reported as a raw value (`trailer_bytes_0x179_0x17F`).
- According to the k1520DiskTool handbook, the origin of a disk can be told from the fill bytes
  158H–176H: `00` = PC 1715, `77` = P8000, `FF` = A5120 (UDOS 5.0). The script reports the profile
  `udos1715_ds80_16x256`, `udos_p8000_ds80_16x256` or `udos50_ds80_16x256` as
  `image.filesystem_profile`.
- According to the manual, a system disk additionally occupies 38 sectors (4 sectors bootstrap
  loader, 34 sectors GET/SAVE package); these show up as `ORPHAN`. Further isolated sectors without
  a file are usually marked bad during formatting, or lost.

### 4.3 System areas of a system disk

A system disk has 38 additional sectors in use (according to the manual 4 for the bootstrap loader and 34 for the
GET/SAVE program package). They do not belong to any file:

| Area | Sectors | Content |
|---|---|---|
| Bootstrap loader | Track 0 sector 0; track 16H (22) sectors 7, 8, 9 | 80H bytes bootstrap, 300H bytes second-stage loader |
| GET/SAVE package | Track 21 sectors 0–15; track 22 sectors 12–15; track 23 sectors 2–15 | 34 sectors |

The manual names "track 16" for the second-stage loader; the track number is hexadecimal (16H = 22). The GET/SAVE
sector assignment follows from the used sectors that belong to no file on system disks. An area counts as present
when all its sectors are marked used in the allocation map and none of them belongs to a file.

## 5. Extract-UDOS.ps1

```powershell
# Analyze, write JSON, extract nothing:
.\Extract-UDOS.ps1 -Path .\Image.img -DryRun

# Extract, write JSON, one .fileinfo per file:
.\Extract-UDOS.ps1 -Path .\Image.img -OutputDir .\extracted -FileInfo
```

| Parameter | Meaning |
|---|---|
| `-Path` (required) | Path to the `.img` file |
| `-OutputDir` | Destination folder (default `.\extrahiert`) |
| `-JsonPath` | Alternate path for `metadata.json` |
| `-DryRun` | Analysis and JSON only, no files |
| `-FileInfo` | Write `<name>.fileinfo` for every extracted file |
| `-UnderscoreDots` | Replace dots in the host file name by `_` |
| `-ExtractSystem` | Write the system areas as `UDOS_BOOTLOADER.bin` (1024 bytes) and `UDOS_GETSAVE.bin` (8704 bytes) if present (section 4.3) |
| `-TrimAtEof` | Cut ASCII files (type A) at the first FFH byte (END OF FILE); leftovers after it are dropped |
| `-LegacyDirectoryScan` | Reconstruct the directory heuristically from the whole image (only for a damaged directory) |
| `-NoAllocationCheck` | Do not check the allocation map |

**Directory:** It is read deterministically via the descriptor at (0, 22) and the pointer chain. The
heuristic scan (`-LegacyDirectoryScan`) can miss files or return stale entries from freed directory
sectors.

**Table columns:** `Sec` = secret, `Frag` = fragmented, `Mism` = record count in the descriptor ≠
addresses found, `Corr` = implausible descriptor (not extracted), `Alloc` = problem with the
allocation map (not marked used, or cross-linked).

**Output names:** Windows is case-insensitive, UDOS is not; on a collision `~2`, `~3` … is appended.
Reserved names (`CON`, `NUL` …) get a leading `_`, names ending in a dot or space get a trailing
`_`. The actual name is stored in `output_name`.

### 5.1 .fileinfo (k1520DiskTool format)

With `-FileInfo`, a text file `<name>.fileinfo` in the k1520DiskTool format (ASCII, LF line endings)
is written next to every extracted file. The DiskTool reads it again on insert (`put`); without it a
program would turn into a non-runnable binary file. Example (values chosen freely):

```
# k1520DiskTool - Angaben zu 'PROGRAM'.
# Sie stehen NICHT in der Datei selbst.  Beim Einfuegen (`put`) werden sie
# wieder uebernommen.
# Ohne sie kann das Werkzeug nicht wissen, was fuer eine Datei das ist -
# aus einem Programm wuerde eine Binaerdatei, die nicht laeuft.
# Loeschen schadet nur dieser einen Datei; die Zeilenform ist dieselbe wie in
# udos-dateiangaben.txt bzw. cpm-dateiangaben.txt.
fs=udos
name=PROGRAM
typ=P
eig=-
start=4000
satz=256
block=0
rest=256
segment=4000:1024
mem=4000:43FF:0080
zusatz=0
erst=860101
geaend=860315
```

| Key | Content | Source in descriptor |
|---|---|---|
| `fs` | file system, always `udos` | – |
| `name` | UDOS file name (the host file name may differ) | directory |
| `typ` | `A`, `B`, `D` or `P`; with a non-zero subtype followed by the decimal subtype, e.g. `P1` | 0C |
| `eig` | properties (`W E L S R F`), `-` if none | 13 |
| `start` | entry point, hexadecimal | 14/15 |
| `satz` | record length, decimal | 0F/10 |
| `block` | block length, decimal | 11/12 |
| `rest` | byte count in last record, **raw** (also 0) | 16/17 |
| `segment` | **first segment slot** `START:LENGTH` (start hex, length decimal), raw | 28–2B |
| `mem` | `LOW:HIGH:STACK`, hexadecimal | 7A–7F |
| `zusatz` | **second segment slot** (4 bytes) as a 32-bit number in hex, no leading zeros, `0` if empty; raw, for all file types | 2C–2F |
| `segs` | all segments `START+LENGTH` (both hex), comma-separated; **only for programs (type P) with more than one segment** (written after `zusatz`); from the third segment on they appear only here | from 28 |
| `erst`, `geaend` | date `YYMMDD` | 18–1D, 20–25 |

All values are the raw descriptor values so that the DiskTool can restore the file exactly when
writing it back. That is why `start`, `segment`, `zusatz` and `mem` are present for text files too,
with whatever UDOS left in the descriptor there; `segs` exists only for type P.

Example for a program with two segments (`4000+0400` and `5000+0080`):

```
segment=4000:1024
zusatz=805000
segs=4000+0400,5000+0080
```

`zusatz` is the number formed by the bytes `00 50 80 00` of the second slot (`0x00805000`), written
without leading zeros. With three or more segments, the third and every further one appear only in
`segs`.

**File names:** By default the host file is named like the UDOS file (`PROG.S` and
`PROG.S.fileinfo`). With `-UnderscoreDots` dots become underscores (`PROG.OBJ` → `PROG_OBJ` and
`PROG_OBJ.fileinfo`); the real name stays in `name=`.

**Note:** The letter order in `eig=` when several properties are set is not documented; the script
writes `W E L S R F` in that order.

### 5.2 metadata.json

```
{
  "generator": "Extract-UDOS.ps1 2.0",
  "image":          { file, size_bytes, tracks, sectors_per_track, sector_size, disk_name, filesystem_profile },
  "directory":      { source, entry_count, record_count_descriptor, record_count_chain,
                      format_errors, duplicate_names, record_addresses },
  "allocation_map": { location, disk_name, stored_statistics, bitmap_counts,
                      allocation_consistent, referenced_sectors, trailer_bytes_0x179_0x17F,
                      unallocated_references, cross_links, invalid_references,
                      orphan_sectors, issues, tracks },
  "system_area":    [ { name, present, file, sectors: [ { record, track } ] } ],
  "files": [ … ]
}
```

Per file in `files`:

- `name`, `secret`, `output_name`
- **`descriptor`** – all fields from 3.2, flat (`record`, `track`, `offset`, pointers, `type`,
  `subtype`, `properties`, `record_count`, `record_length`, `block_length`, `entry_point`,
  `byte_count_last_record`, `effective_byte_count_last_record`, date fields incl. `*_iso`,
  `first_pointer_sector_*`, `segments`, `low_address`, `high_address`, `stack_size`)
- **`pointer_records`** – every pointer sector in the chain: `record`, `track`, `offset`,
  `first_block`, `entries_start_offset`, `descriptor_pointer_*` (first block only), `addresses`,
  `adrctr`, `bckzgr_*`, `forzgr_*`
- derived values: `size_bytes`, `effective_record_count`, `count_mismatch`, `fragmented`, `corrupt`
- `allocation`: `ok`, `sectors_used`, `unallocated_sectors`, `cross_linked_sectors`

`count_mismatch = true` means: the pointer chain yields fewer addresses than the descriptor's
`record_count` states; the number actually found (`effective_record_count`) is used.
`corrupt = true` means: the descriptor is implausible (see 3.2); such files are not extracted.
`allocation_map.tracks` holds 32 characters per track (character *n* = sector *n*, `1` = used).

## 6. Sektor-Explorer.ps1

A tool for manual inspection, e.g. to check an entry reported as `corrupt`.

```powershell
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22                      # raw sector
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22 -DecodeDescriptor    # as descriptor
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 2 -Track 22 -DecodePointerBlock  # as pointer sector
.\Sektor-Explorer.ps1 -Path .\Image.img -DecodeAllocationMap                     # allocation map
.\Sektor-Explorer.ps1 -Path .\Image.img -Offset 0x2c000                          # byte offset
.\Sektor-Explorer.ps1 -Path .\Image.img -FindPattern "4A5B"                      # hex pattern
.\Sektor-Explorer.ps1 -Path .\Image.img -FindText "DELETE"                       # text
.\Sektor-Explorer.ps1 -Path .\Image.img -ShowEmptyRanges                         # empty regions
```

- `-DecodeDescriptor` additionally shows the plausibility check (same as `corrupt`).
- `-DecodePointerBlock` detects by itself whether it is a first pointer sector (bytes 00/01 =
  BCKZGR) or a continuation block, and reads the addresses from `02H` or `00H` accordingly.
- `-DecodeAllocationMap` shows the disk name, stored counters, the fields 179H–17BH (with validity check),
  the raw bytes 17EH/17FH and the allocation per track.

## 7. Notes and Limitations

- The descriptor of the DIRECTORY may state a record count that is 1 larger than the pointer chain;
  the first and last pointers still agree. This is reported as `count_mismatch`.
- A file can have a record count > 0 with an empty pointer sector (first pointer `FF FF`); it is
  output as an empty file with `count_mismatch`.
- Record lengths > 256 bytes are mapped to `record length / 256` consecutive sectors; this is
  consistent with the allocation map.
- The `corrupt` detection is a plausibility check, not a checksum.
- The directory is expected at the fixed location (0, 22); for images with a different layout,
  `-LegacyDirectoryScan` can help.
