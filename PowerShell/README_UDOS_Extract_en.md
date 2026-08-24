# UDOS/NDOS Disk Format & Extraction Script

Short documentation for `Extract-UDOS.ps1` and the underlying file system
of the Robotron P8000 (operating system UDOS, file management system
NDOS). Source: *UDOS System Manual*, EAW, edition 12/86, sections 5–5.2.4.

## 1. Disk Geometry

| Parameter | Value |
|---|---|
| Sector size | 256 bytes |
| Sectors/track | 32 (double-sided 80-track format) |
| Tracks | 80 (0–79) |
| Bytes/track | 8192 |
| Total size | 655,360 bytes |

**Address calculation:**
```
Offset(Record, Track) = Track × 8192 + Record × 256
```
`Record` ranges 0–31, `Track` 0–79. An "address" on the disk is always
this byte pair `(Record, Track)`.

## 2. Three-Stage File Structure

```
Directory Entry  →  Descriptor  →  Pointer Sector(s)  →  Data Records
  (Name+Pointer)     (Metadata)     (Address list)         (Content)
```

The directory entry does **not** point directly to the data, but to the
descriptor. The descriptor in turn references the first pointer sector,
which contains the actual (possibly non-sequential) list of all data
record addresses. This is what allows fragmented files.

### 2.1 Directory (Sect. 5.2.2)

One entry per file, sectors terminated with `0xFF`:

| Field | Size | Content |
|---|---|---|
| Length byte | 1 | Bits 0–6 = name length (1–32), Bit 7 = secret flag |
| Name | 1–32 bytes | ASCII |
| Pointer | 2 bytes | Address `(Record, Track)` of the **descriptor** |

### 2.2 Descriptor (Sect. 5.2.3, always 256 bytes)

| Offset | Field |
|---|---|
| 06/07 | Backward pointer to the directory sector |
| 08/09 | Pointer to the first data record |
| 0A/0B | Pointer to the last data record |
| 0C | Type/subtype (Bit4=B, Bit5=A, Bit6=D, Bit7=P; Bits0–3=subtype) |
| 0D/0E | Number of data records (16-bit LE) |
| 0F/10 | Record length (usually 256) |
| 11/12 | Block length |
| 13 | Properties (Bit7=W, 6=E, 5=L, 4=S, 3=R, 2=F) |
| 14/15 | Entry point (type P only) |
| 16/17 | Byte count in last record |
| 18–1F | Creation date (ASCII YYMMDD + 2 bytes) |
| 20–27 | Date of last modification |
| 28–67 | Up to 16 segments (type P only; 4 bytes each: start+length) |
| 7A/7B | Low address (type P only) |
| 7C/7D | High address (type P only) |
| 7E/7F | Stack size (type P only) |
| 80/81 | Pointer to the **first pointer sector** |

A segment is considered unused as soon as start **and** length are both
`0x0000` or both `0xFFFF`.

### 2.3 Pointer Sector (Sect. 5.2.4, always 256 bytes)

| Offset | Field |
|---|---|
| 00/01 | Backward pointer (to the previous block, or to the descriptor for the first block) |
| 02–F9 | Up to 124 addresses `(Record, Track)` of the data records, in actual order |
| FA/FB | ADRCTR – byte offset of the last valid entry |
| FC/FD | BCKZGR – address of the previous pointer sector |
| FE/FF | FORZGR – address of the next pointer sector, `0xFFFF` = end |

File size = `(data record count − 1) × record length + byte count in the
last record`.

## 3. Extract-UDOS.ps1 – Usage

```powershell
# Just display + write JSON, don't extract any files:
.\Extract-UDOS.ps1 -Path .\Image.img -DryRun

# Extract + write JSON metadata:
.\Extract-UDOS.ps1 -Path .\Image.img -OutputDir .\extracted
```

Parameters:
- `-Path` (required): path to the `.img` file
- `-OutputDir`: destination folder (default `.\extrahiert`)
- `-JsonPath`: alternate path for `metadata.json`
- `-DryRun`: analysis only, no files written

## 4. JSON Structure (`metadata.json`)

One object per file, with three sections:

- **`descriptor`** – all fields from 2.2, flat (incl. `segments`,
  `low_address`, `high_address`, `stack_size` for type P)
- **`pointer_records`** – list of all pointer sectors in the chain, each
  with all fields from 2.3 (`addresses`, `adrctr`, `bckzgr_*`, `forzgr_*`)
- **derived values** – `size_bytes`, `effective_record_count`,
  `count_mismatch`, `fragmented`, `corrupt`

`count_mismatch = true` means: the pointer sector chain yields fewer
addresses than the descriptor's `record_count` states – a real, rare
inconsistency on the original disk, not a script bug. In this case the
actually-found count (`effective_record_count`) is used.

`corrupt = true` means: the descriptor itself contains implausible values
(`record_count` larger than the disk could physically hold, or an
implausible record length) – typically a deleted/damaged directory entry
whose pointer leads into empty space or into an `0xFF`-filled area. Such
files are not extracted (no wrong/empty files are written), but skipped;
the raw descriptor values remain available in the JSON.

## 5. Sektor-Explorer.ps1 – Usage

A tool for manually inspecting the image – e.g. to check an entry that
`Extract-UDOS.ps1` flagged as `corrupt`, or to explore a new/unknown disk
layout.

```powershell
# Show a raw sector:
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22

# Decode the same sector as a descriptor (plain-text rendering of all
# fields from 2.2):
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 0 -Track 22 -DecodeDescriptor

# Decode a pointer sector (plain-text rendering of all fields from 2.3):
.\Sektor-Explorer.ps1 -Path .\Image.img -Record 2 -Track 22 -DecodePointerBlock

# Byte offset instead of (Record,Track):
.\Sektor-Explorer.ps1 -Path .\Image.img -Offset 0x2c000

# Search for a hex pattern / text:
.\Sektor-Explorer.ps1 -Path .\Image.img -FindPattern "0F16"
.\Sektor-Explorer.ps1 -Path .\Image.img -FindText "DELETE"

# List empty/deleted regions (0xE5- or 0xFF-filled):
.\Sektor-Explorer.ps1 -Path .\Image.img -ShowEmptyRanges
```

`-DecodeDescriptor` additionally shows a **plausibility check** (the same
logic as the `corrupt` flag in `Extract-UDOS.ps1`) – making it possible to
see directly why a file was classified as damaged.

## 6. Known Limitations

- The format has been verified against a real disk, but not tested
  against every conceivable NDOS variant.
- `count_mismatch` cases mostly affect the `DIRECTORY` file itself or
  very large files.
- Record lengths other than 256 bytes (80H, 200H, 400H, 800H, 1000H per
  the manual) have not been verified against a real example.
- The `corrupt` detection is heuristic (plausibility thresholds), not a
  checksum comparison – in rare edge cases a heavily fragmented but
  genuine file could theoretically be misclassified as damaged. When in
  doubt, verify manually with `Sektor-Explorer.ps1 -DecodeDescriptor`.
