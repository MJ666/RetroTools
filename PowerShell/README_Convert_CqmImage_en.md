# Convert-CqmImage.ps1

A PowerShell script that converts floppy disk images between the
**CopyQM format (.cqm)** and an uncompressed **RAW sector image**
(.img, .dsk, ...) — in both directions.

The read/write logic was ported 1:1 from the MAME emulator driver
`cqm_image.c` (derived from LIBDSK, © John Elliott / Matt Knoth) into
PowerShell, including CopyQM's (slightly buggy) CRC calculation, so that
generated files stay compatible with real CQM tools.

## Requirements

- PowerShell 5.1 (Windows) or PowerShell 7.x (cross-platform)
- No external modules required

## The CQM format in a nutshell

A CQM file consists of:

1. a **133-byte header** (magic `CQ`, sector size, geometry, description,
   volume label, CRC, header checksum, ...)
2. an optional **comment block**
3. the **sector data**, run-length encoded (RLE):

   ```
   int16 length
     length > 0 : followed by "length" bytes of literal data
     length < 0 : followed by 1 byte, repeated "-length" times
     length = 0 : no effect (ignored)
   ```

CopyQM also has a well-known bug in its CRC32 calculation: when indexing
the table, only 6 bits of the index are used instead of 8 (`& 0x3F`
instead of `& 0xFF`). This script intentionally reproduces that bug
exactly — otherwise the computed CRC would not match real CQM files.

## Usage

### Unpack CQM → RAW

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img
```

The source file format is auto-detected from the `CQ` magic bytes
(`-Mode Auto`, the default).

### Pack RAW → CQM

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.img -OutputFile udossys.cqm `
    -SectorSize 256 -SectorsPerTrack 16 -Heads 2
```

The number of tracks (`-Tracks`) is automatically calculated from the
file size if not given explicitly. If the file size is not evenly
divisible by `SectorSize × SectorsPerTrack × Heads`, `-Tracks` must be
set manually.

### Show the header only

```powershell
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -ShowHeader
```

Prints all information contained in the header: sector size,
sectors/track, heads, used/total tracks, description, volume label,
sector base (`secbase`), interleave, skew, blind/density flags, comment
length, header checksum, and the CRC stored in the header compared to the
CRC actually computed while unpacking. `-ShowHeader` can also be combined
with `-OutputFile` to get header info and conversion in a single step.

## Parameter overview

| Parameter            | Description                                                                  | Default          |
|-----------------------|--------------------------------------------------------------------------------|------------------|
| `-InputFile`          | Path to the source file (required)                                            | —                |
| `-OutputFile`          | Path to the destination file (required unless using `-ShowHeader` alone)      | —                |
| `-Mode`                | `Auto`, `ToRaw`, or `ToCqm` — forces the conversion direction                 | `Auto`           |
| `-ShowHeader`          | Displays all CQM header information                                          | off              |
| `-Force`               | Overwrites an existing destination file                                      | off              |
| `-SectorSize`          | Sector size in bytes (RAW → CQM only)                                        | `256`            |
| `-SectorsPerTrack`     | Sectors per track (RAW → CQM only)                                           | `16`             |
| `-Heads`               | Number of heads/sides (RAW → CQM only)                                       | `2`              |
| `-Tracks`              | Number of tracks; `0` = calculate automatically from file size               | `0` (auto)       |
| `-SecBase`             | Sector base value in the header                                              | `0`              |
| `-Interleave`          | Interleave value in the header                                               | `0`              |
| `-Skew`                | Skew value in the header                                                     | `0`              |
| `-Density`             | Density flag (0 = DD, 1 = HD)                                                | `0`              |
| `-Blind`               | Blind transfer flag                                                          | `0`              |
| `-Description`         | Free-text description in the header                                          | auto-generated   |
| `-VolumeLabel`          | Volume label in the header                                                   | `** NONE **`     |

## Examples

```powershell
# Standard round trip for a 640K double-sided image (256B/sector, 16 sec/track, 2 heads)
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img
.\Convert-CqmImage.ps1 -InputFile udossys.img -OutputFile udossys_new.cqm

# Overwrite an existing file
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img -Force

# Just view header info, without converting
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -ShowHeader

# Show the header AND unpack at the same time
.\Convert-CqmImage.ps1 -InputFile udossys.cqm -OutputFile udossys.img -ShowHeader

# Custom geometry and explicit track count
.\Convert-CqmImage.ps1 -InputFile image.raw -OutputFile image.cqm `
    -SectorSize 512 -SectorsPerTrack 9 -Heads 2 -Tracks 80 `
    -Description "My 720K DOS image" -VolumeLabel "MYDISK"
```

## CRC verification

When unpacking (CQM → RAW), the CRC stored in the header is compared
against the CRC computed while unpacking, and the result is shown
(`CRC check passed` / a warning on mismatch). If the header CRC is
`0`, this is a very old CQM image for which no check is possible — that
is normal and not an error.

When packing (RAW → CQM), the CRC is computed over the raw data and
written correctly into the new header, so the resulting file works with
other CQM-compatible tools.

## Note on relative paths

The script explicitly resolves `-OutputFile` against the PowerShell
location (`$PWD`). This avoids a known PowerShell issue where relative
paths, in some consoles (e.g. when the process was started in
`C:\WINDOWS\system32`), get written to the wrong location and cause
"Access denied" errors.

## Compression strategy

The disk data is compressed as **one continuous RLE stream over the
entire image** (not reset at every 256-byte sector boundary). This
matches the strategy used by real CQM files produced by the DOS program
CopyQM.EXE — the CQM decoder is completely sector-agnostic anyway, so RLE
runs are free to span sector boundaries.

**Minimum run length for RLE runs:** a RUN chunk always costs a fixed 3
bytes (2-byte length + 1-byte value), and breaking it out of an open
literal chunk forces a new literal chunk afterward with its own 2-byte
header that would not otherwise be needed — 5 bytes of overhead,
regardless of the run length L. If those L bytes had simply stayed
literal instead, they would cost exactly L bytes (no extra header, since
they're part of an already-open literal chunk). At L=5 this is an exact
wash (5 vs. 5 bytes) — there is **no causal benefit** to splitting here,
only a purely data-dependent coincidence in how it happens to shift the
read position for whatever text follows. A real, guaranteed saving only
appears from L=6 upward (6 bytes literal vs. 5 bytes split = 1 byte
saved). The original CopyQM/MAME algorithm uses a fixed threshold of L=4
and wastes space on short runs as a result (an isolated 4-byte run like
the "0000" in `"LD HL,0000H"` costs 5 bytes instead of 4). This script
uses **L=6** as its threshold — the only value at which splitting only
ever happens when it provably helps — which in practice still produces
files even slightly **smaller** than the original tool's output on
real-world data.

## Known limitations

- No comment blocks are written into newly created CQM files (comment
  length is always set to 0). Existing comments in source files are
  correctly skipped when unpacking.
- For very large images, processing (CRC calculation and RLE compression,
  done byte-by-byte in pure PowerShell code) can take a few seconds to a
  few minutes.

## Source / License note

This port is based on `cqm_image.c` from the MAME project (© 2008 Matt
Knoth, derived from LIBDSK © 2001–2005 John Elliott, GNU LGPL v2+). This
script itself does not contain the original code, but a functional
reimplementation of the same logic in PowerShell.
