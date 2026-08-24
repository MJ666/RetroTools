<#
.SYNOPSIS
    Converts WordStar 3.x documents (.WS) to RTF files.

.DESCRIPTION
    WordStar 3.x stores text as 8-bit ASCII, where the high bit (0x80) is
    used for several different purposes:
      - High bit set on CR (0x8D) = "soft" line break from automatic word
        wrap (not a real paragraph break)
      - Plain CR+LF (0x0D 0x0A) = "hard" line break / paragraph end
      - Control characters such as Ctrl-B (0x02) and Ctrl-S (0x13) toggle
        bold/underline on and off
      - Lines starting with "." are WordStar dot commands (page layout
        etc.) and are stripped out by default

    This script reads the raw bytes, interprets the most important
    formatting codes, and writes a valid RTF file.

    NOTE ON ACCURACY:
    Not all WordStar versions/configurations use exactly the same control
    codes, and this script's German-umlaut mapping and page-layout maths
    were empirically calibrated against a handful of real documents (see
    the accompanying documentation). For plain text (bold/underline/
    paragraphs) the result should be reliable; for more exotic formatting
    (super-/subscript, double underline, etc.) you may need to extend the
    code below and verify the result. Page pagination (line count per
    page, margins, line height) is an approximation of the original
    printer's layout and may need a manual nudge for documents very
    different from the ones this script was tested against.

.PARAMETER Path
    Path to a WordStar file, or a folder containing WordStar files.

.PARAMETER OutputPath
    Destination folder for the generated .rtf files. Default: same folder
    as the source file(s).

.PARAMETER Filter
    File pattern when -Path is a folder. Default: *.ws, *.wsd

.PARAMETER Recurse
    Include subfolders when -Path is a folder.

.PARAMETER KeepDotCommands
    Do not strip WordStar dot commands (lines starting with "."); keep
    them as plain text instead.

.PARAMETER DiagnoseEncoding
    Instead of converting, print a report of every unusual byte (high-bit
    bytes, backspace overstrike) found in the file, with surrounding
    context, to help identify an unknown character encoding.

.PARAMETER PaperSize
    Physical paper size for the generated RTF: 'A4' (default) or 'Letter'.

.PARAMETER LinesPerPage
    Lines of body text per page, used to insert automatic page breaks.
    0 (default) = derive automatically from .pl/.mt/.mb/.he/.fo. Only
    override this if you know your document needs a different value than
    what the automatic calibration produces.

.EXAMPLE
    .\Convert-WordStarToRtf.ps1 -Path "C:\Old Documents\LETTER.WS"

.EXAMPLE
    .\Convert-WordStarToRtf.ps1 -Path "C:\Old Documents" -OutputPath "C:\RTF" -Recurse
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [string]$OutputPath,

    [string]$Filter = "*.ws;*.wsd",

    [switch]$Recurse,

    [switch]$KeepDotCommands,

    [switch]$DiagnoseEncoding,

    [ValidateSet('A4', 'Letter')]
    [string]$PaperSize = 'A4',

    [int]$LinesPerPage = 0   # 0 = derive automatically from .pl/.mt/.mb/.he/.fo
)

# German umlauts - byte mapping EMPIRICALLY confirmed from real source files
# (not a standard code page; the source files use the old German 7-bit
# ASCII variant, DIN 66003 "German reference version" - no high-bit scheme
# at all). Keys are the 7-bit base values AFTER stripping the high bit, so
# word-wrap-marked occurrences (e.g. 0xFE) are matched correctly too.
$script:CP437German = @{
    0x5B = "\'c4"  # [ -> Ä
    0x5C = "\'d6"  # \ -> Ö
    0x5D = "\'dc"  # ] -> Ü
    0x7B = "\'e4"  # { -> ä  (confirmed)
    0x7C = "\'f6"  # | -> ö  (confirmed)
    0x7D = "\'fc"  # } -> ü  (confirmed)
    0x7E = "\'df"  # ~ -> ß  (confirmed)
}

function Show-HighBitByteReport {
    param([string]$InputFile)

    $bytes = [System.IO.File]::ReadAllBytes($InputFile)
    $len = $bytes.Length

    # Helper: return the context around a position as a readable string.
    # Known line-ending/control bytes are hidden, unknown high-bit bytes
    # are marked as [xx], backspace as [BS].
    function Get-Context([int]$Center, [int]$Radius = 10) {
        $start = [Math]::Max(0, $Center - $Radius)
        $endEx = [Math]::Min($len, $Center + $Radius + 1)
        $out = New-Object System.Text.StringBuilder
        for ($j = $start; $j -lt $endEx; $j++) {
            $bb = $bytes[$j]
            $marker = if ($j -eq $Center) { '»' } else { '' }
            if ($bb -eq 0x0D -or $bb -eq 0x8D -or $bb -eq 0x0A) { [void]$out.Append(' ') }
            elseif ($bb -eq 0x08) { [void]$out.Append('[BS]') }
            elseif ($bb -ge 0x20 -and $bb -le 0x7E) { [void]$out.Append([char]$bb) }
            else { [void]$out.Append("$marker[0x$('{0:X2}' -f $bb)]$marker") }
        }
        return $out.ToString()
    }

    $seen = @{}
    $backspaceCount = 0

    for ($i = 0; $i -lt $len; $i++) {
        $b = $bytes[$i]

        if ($b -eq 0x08) { $backspaceCount++ }

        if ($b -ge 0x80 -and $b -ne 0x8D) {
            if (-not $seen.ContainsKey($b)) { $seen[$b] = @() }
            if ($seen[$b].Count -lt 3) {
                $seen[$b] += (Get-Context -Center $i)
            }
        }
    }

    if ($backspaceCount -gt 0) {
        Write-Host "Backspace (0x08) occurs $backspaceCount times -> possibly overstrike composition (letter+backspace+accent) instead of a high-bit character." -ForegroundColor Yellow
        Write-Host ""
    }

    if ($seen.Count -eq 0) {
        Write-Host "No high-bit bytes (other than soft-CR 0x8D) found in this file."
        return
    }

    Write-Host "High-bit bytes found (byte -> frequency, example context):"
    foreach ($key in ($seen.Keys | Sort-Object)) {
        $hex = '0x{0:X2}' -f $key
        Write-Host ""
        Write-Host "  $hex" -ForegroundColor Cyan
        foreach ($ctx in $seen[$key]) {
            Write-Host "    ...$ctx..."
        }
    }
}

function ConvertTo-RtfCharString {
    param([int]$CharByte)

    if ($script:CP437German.ContainsKey($CharByte)) {
        return $script:CP437German[$CharByte]
    }
    $ch = [char]$CharByte
    switch ($ch) {
        '\' { return '\\' }
        '{' { return '\{' }
        '}' { return '\}' }
        default { return [string]$ch }
    }
}

function Get-WordStarPageSettings {
    <#
        First pass: reads the page-layout dot commands (.pl .mt .mb .hm .fm
        .po .he .fo) so that Convert-WordStarBytesToRtf can turn them into
        real RTF page settings and header/footer text, instead of simply
        discarding them as before. Also measures the longest line in the
        document (in characters), used later to size the right margin so
        Word does not re-wrap lines that WordStar already wrapped.
    #>
    param([byte[]]$Bytes)

    $settings = @{
        PageLengthLines   = $null
        TopMarginLines    = $null
        BottomMarginLines = $null
        HeaderMarginLines = $null
        FooterMarginLines = $null
        PageOffsetChars   = $null
        HeaderText        = $null
        FooterText        = $null
        MaxLineLength     = 0
    }

    $len = $Bytes.Length
    $atLineStart = $true
    $i = 0
    $curLineLength = 0

    while ($i -lt $len) {
        $b = $Bytes[$i]

        if ($b -eq 0x0D -or $b -eq 0x8D) {
            if (($i + 1) -lt $len -and $Bytes[$i + 1] -eq 0x0A) { $i++ }
            if ($curLineLength -gt $settings.MaxLineLength) { $settings.MaxLineLength = $curLineLength }
            $curLineLength = 0
            $atLineStart = $true
            $i++
            continue
        }
        if ($b -eq 0x0A -or $b -eq 0x8A) {
            # 0x8A: WordStar-internal "new page" marker (often appears right
            # after .pa) - treat like a line boundary so that a dot command
            # immediately following it is still recognized.
            $i++; continue
        }

        if ($atLineStart -and $b -eq 0x2E) {
            $cmdStart = $i + 1
            $c1 = if ($cmdStart -lt $len) { $Bytes[$cmdStart] -band 0x7F } else { 0 }
            $c2 = if (($cmdStart + 1) -lt $len) { $Bytes[$cmdStart + 1] -band 0x7F } else { 0 }
            $cmd = (([char]$c1) + ([char]$c2)).ToString().ToLower()

            $restStart = $cmdStart + 2
            $lineEnd = $restStart
            while ($lineEnd -lt $len -and $Bytes[$lineEnd] -ne 0x0D -and $Bytes[$lineEnd] -ne 0x8D -and $Bytes[$lineEnd] -ne 0x0A) {
                $lineEnd++
            }

            $restText = Get-DecodedDotCommandText -Bytes $Bytes -RestStart $restStart -LineEnd $lineEnd

            switch ($cmd) {
                'pl' { $settings.PageLengthLines   = ($restText.Trim() -as [int]) }
                'mt' { $settings.TopMarginLines    = ($restText.Trim() -as [int]) }
                'mb' { $settings.BottomMarginLines = ($restText.Trim() -as [int]) }
                'hm' { $settings.HeaderMarginLines = ($restText.Trim() -as [int]) }
                'fm' { $settings.FooterMarginLines = ($restText.Trim() -as [int]) }
                'po' { $settings.PageOffsetChars   = ($restText.Trim() -as [int]) }
                'he' { if ($restText.Trim()) { $settings.HeaderText = $restText.TrimEnd() } }
                'fo' { if ($restText.Trim()) { $settings.FooterText = $restText.TrimEnd() } }
            }

            $i = $lineEnd
            continue
        }

        # Count printable characters for the longest-line measurement
        # (control codes/bold toggles etc. have no visible width).
        if (($b -band 0x7F) -ge 0x20) {
            $curLineLength++
        }

        $atLineStart = $false
        $i++
    }
    if ($curLineLength -gt $settings.MaxLineLength) { $settings.MaxLineLength = $curLineLength }

    return $settings
}

function Get-DecodedDotCommandText {
    # Decodes the text portion of a dot command (e.g. the message after
    # ".he ") into plain characters (umlauts resolved to literal ä/ö/ü/...),
    # for comparison and for later RTF-escaping via ConvertTo-RtfHeaderFooterText.
    param([byte[]]$Bytes, [int]$RestStart, [int]$LineEnd)

    if ($LineEnd -le $RestStart) { return '' }
    $restBytes = $Bytes[$RestStart..($LineEnd - 1)]
    $chars = foreach ($rb in $restBytes) {
        $mb = $rb -band 0x7F
        if ($script:CP437German.ContainsKey($mb)) {
            switch ($script:CP437German[$mb]) {
                "\'c4" { 'Ä' } "\'d6" { 'Ö' } "\'dc" { 'Ü' }
                "\'e4" { 'ä' } "\'f6" { 'ö' } "\'fc" { 'ü' } "\'df" { 'ß' }
            }
        } else {
            [char]$mb
        }
    }
    return (-join $chars).TrimEnd()
}

function ConvertTo-RtfHeaderFooterText {
    # Converts already-decoded plain text (from Get-WordStarPageSettings)
    # to RTF: umlauts as hex escapes, "#" (WordStar's page-number
    # placeholder) becomes the RTF page-number field \chpgn.
    param([string]$Text)

    $map = @{
        '\' = '\\'; '{' = '\{'; '}' = '\}'
        'Ä' = "\'c4"; 'Ö' = "\'d6"; 'Ü' = "\'dc"
        'ä' = "\'e4"; 'ö' = "\'f6"; 'ü' = "\'fc"; 'ß' = "\'df"
        '#' = '\chpgn '
    }
    $out = New-Object System.Text.StringBuilder
    foreach ($c in $Text.ToCharArray()) {
        $s = [string]$c
        if ($map.ContainsKey($s)) { [void]$out.Append($map[$s]) }
        else { [void]$out.Append($s) }
    }
    return $out.ToString()
}

function Convert-WordStarBytesToRtf {
    param(
        [byte[]]$Bytes,
        [bool]$KeepDotCommands,
        [hashtable]$PageSettings,
        [string]$PaperSize = 'A4',
        [int]$LinesPerPage = 32
    )

    # --- Convert page settings to twips ---
    # WordStar thinks in characters/lines, RTF in twips (1 inch = 1440
    # twips).
    #
    # Line height: .pl states how many lines fit on ONE full physical page.
    # Since the page is fixed to a real paper size (see PaperSize), the
    # actual line height can be derived directly from it: page height /
    # .pl. A fixed assumption (e.g. 240 twips = 6 lines/inch) did not match
    # the test documents (the originals used a taller line spacing) and
    # made pages look only about 60% full. Without a .pl value, 240 is used
    # as a fallback.
    #
    # Character width: 12 characters/inch (elite pitch) - this was common
    # for WordStar body text; 10 characters/inch was, in the test
    # documents, mathematically too wide for the line lengths actually
    # present and caused Word to wrap lines a second time.
    $twipsPerChar = 120

    switch ($PaperSize) {
        'A4'     { $paperWidth = 11907; $paperHeight = 16840 }
        'Letter' { $paperWidth = 12240; $paperHeight = 15840 }
    }

    $twipsPerLine = if ($PageSettings.PageLengthLines) {
        # Floor (not round/ceiling): rounding up can make the derived line
        # height a hair too tall, which - combined with small margins -
        # causes content to just barely exceed the physical page height and
        # makes Word insert its own extra page break (shifting every page
        # number after it). Flooring always leaves a small safety buffer.
        [Math]::Floor($paperHeight / $PageSettings.PageLengthLines)
    } else {
        240
    }

    $marginTop    = if ($PageSettings.TopMarginLines)    { $PageSettings.TopMarginLines * $twipsPerLine }    else { 1440 }
    $marginBottom = if ($PageSettings.BottomMarginLines) { $PageSettings.BottomMarginLines * $twipsPerLine } else { 1440 }
    $marginLeft   = if ($PageSettings.PageOffsetChars)   { $PageSettings.PageOffsetChars * $twipsPerChar }   else { 1440 }
    $headerY      = if ($PageSettings.HeaderMarginLines) { $PageSettings.HeaderMarginLines * $twipsPerLine } else { 720 }
    $footerY      = if ($PageSettings.FooterMarginLines) { $PageSettings.FooterMarginLines * $twipsPerLine } else { 720 }

    # Enforce a minimum margin (0.5") so that, e.g., a very small .mt/.po
    # value doesn't produce an unrealistically tight margin.
    if ($marginTop -lt 720)  { $marginTop = 720 }
    if ($marginBottom -lt 720) { $marginBottom = 720 }
    if ($marginLeft -lt 720) { $marginLeft = 720 }

    # Compute the right margin dynamically so the longest original line is
    # guaranteed to fit within the page width and Word does not wrap it a
    # second time (which would push the last word - already wrapped once by
    # WordStar - onto the following line).
    $marginRight = 1440
    if ($PageSettings.MaxLineLength -gt 0) {
        $neededTextWidth = $PageSettings.MaxLineLength * $twipsPerChar + 60  # small safety buffer
        $maxAllowedMarginRight = $paperWidth - $marginLeft - $neededTextWidth
        if ($maxAllowedMarginRight -lt $marginRight) {
            $marginRight = [Math]::Max(200, $maxAllowedMarginRight)
        }
    }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0\fmodern Courier New;}}\f0\fs24' + "`r`n")
    [void]$sb.Append("\paperw$paperWidth\paperh$paperHeight\margl$marginLeft\margr$marginRight\margt$marginTop\margb$marginBottom\headery$headerY\footery$footerY" + "`r`n")
    # Set the line spacing explicitly (exact, not "at least") - otherwise
    # Word just uses the font's own default line height, which can differ
    # from the original line height computed above.
    [void]$sb.Append("\sl$twipsPerLine\slmult0" + "`r`n")

    if ($PageSettings.HeaderText) {
        [void]$sb.Append('{\header\pard ' + (ConvertTo-RtfHeaderFooterText $PageSettings.HeaderText) + '\par}' + "`r`n")
    }
    if ($PageSettings.FooterText) {
        [void]$sb.Append('{\footer\pard ' + (ConvertTo-RtfHeaderFooterText $PageSettings.FooterText) + '\par}' + "`r`n")
    }

    $bold = $false
    $underline = $false
    $atLineStart = $true
    $pageLineCount = 0        # lines counted since the last page break (for automatic breaks)
    $justAutoBroke = $false   # true right after an automatic/estimated break with no content yet
    $currentHeaderText = $PageSettings.HeaderText   # tracks the header/footer active in the CURRENT
    $currentFooterText = $PageSettings.FooterText   # RTF section, so later .he/.fo changes can be detected

    $len = $Bytes.Length
    $i = 0

    while ($i -lt $len) {
        $b = $Bytes[$i]

        # --- Hard line break: CR (0x0D), optionally followed by LF ---
        if ($b -eq 0x0D) {
            if (($i + 1) -lt $len -and $Bytes[$i + 1] -eq 0x0A) { $i++ }
            [void]$sb.Append('\par' + "`r`n")
            $atLineStart = $true
            $pageLineCount++
            if ($pageLineCount -ge $LinesPerPage) {
                [void]$sb.Append('\page' + "`r`n")
                $pageLineCount = 0
                $justAutoBroke = $true
            }
            $i++
            continue
        }

        # --- Soft line break (word wrap): CR with the high bit set (0x8D) ---
        if ($b -eq 0x8D) {
            if (($i + 1) -lt $len -and $Bytes[$i + 1] -eq 0x0A) { $i++ }
            [void]$sb.Append('\line' + "`r`n")
            $atLineStart = $true
            $pageLineCount++
            if ($pageLineCount -ge $LinesPerPage) {
                [void]$sb.Append('\page' + "`r`n")
                $pageLineCount = 0
                $justAutoBroke = $true
            }
            $i++
            continue
        }

        # Stray LF with no preceding CR -> ignore
        # (0x8A: WordStar-internal "new page" marker, often appears right
        # after .pa - ignore the same way, otherwise the dot command right
        # after it would wrongly no longer be recognized as a line start)
        if ($b -eq 0x0A -or $b -eq 0x8A) { $i++; continue }

        # --- Page break (form feed) ---
        if ($b -eq 0x0C) {
            [void]$sb.Append('\page' + "`r`n")
            $atLineStart = $true
            $pageLineCount = 0
            $i++
            continue
        }

        # --- Tab ---
        if ($b -eq 0x09) {
            [void]$sb.Append('\tab ')
            $atLineStart = $false
            $justAutoBroke = $false
            $i++
            continue
        }

        # --- Dot commands (lines starting with "." at the start of a line) ---
        if ($atLineStart -and $b -eq 0x2E -and -not $KeepDotCommands) {
            $cmdStart = $i + 1
            $c1 = if ($cmdStart -lt $len) { $Bytes[$cmdStart] -band 0x7F } else { 0 }
            $c2 = if (($cmdStart + 1) -lt $len) { $Bytes[$cmdStart + 1] -band 0x7F } else { 0 }
            $cmd = (([char]$c1) + ([char]$c2)).ToString().ToLower()

            $restStart = $cmdStart + 2
            $lineEnd = $restStart
            while ($lineEnd -lt $len -and $Bytes[$lineEnd] -ne 0x0D -and $Bytes[$lineEnd] -ne 0x8D -and $Bytes[$lineEnd] -ne 0x0A) {
                $lineEnd++
            }

            # Position right after THIS dot command's own line ending, used
            # both to swallow it (below) and to peek at what follows.
            $afterThisLine = $lineEnd
            if ($afterThisLine -lt $len -and ($Bytes[$afterThisLine] -eq 0x0D -or $Bytes[$afterThisLine] -eq 0x8D)) {
                if (($afterThisLine + 1) -lt $len -and $Bytes[$afterThisLine + 1] -eq 0x0A) { $afterThisLine++ }
                $afterThisLine++
            }

            if ($cmd -eq 'pa') {
                # Look ahead: if a .he/.fo command follows immediately (only
                # the 0x8A/0x0A markers in between, no real content), let
                # that section change provide the page transition instead of
                # firing our own \page here. Emitting \page and \sect back to
                # back with nothing in between made some RTF readers count
                # it as two separate breaks (an extra blank page).
                $peek = $afterThisLine
                while ($peek -lt $len -and ($Bytes[$peek] -eq 0x0A -or $Bytes[$peek] -eq 0x8A)) { $peek++ }
                $nextIsHeaderFooterChange = $false
                if ($peek -lt $len -and $Bytes[$peek] -eq 0x2E) {
                    $pc1 = if (($peek + 1) -lt $len) { $Bytes[$peek + 1] -band 0x7F } else { 0 }
                    $pc2 = if (($peek + 2) -lt $len) { $Bytes[$peek + 2] -band 0x7F } else { 0 }
                    $peekCmd = (([char]$pc1) + ([char]$pc2)).ToString().ToLower()
                    if ($peekCmd -eq 'he' -or $peekCmd -eq 'fo') { $nextIsHeaderFooterChange = $true }
                }

                # An explicit .pa is skipped if it comes right after our OWN
                # estimated (automatic) break with no real content between
                # them - that combination means our line-count estimate was
                # a little early, not that the original really had a blank
                # page there. Two explicit .pa's in a row (no estimate
                # involved) are NOT collapsed - real documents do use that
                # to create genuine blank pages.
                if ($justAutoBroke) {
                    $justAutoBroke = $false
                }
                elseif ($nextIsHeaderFooterChange) {
                    # Defer the actual page break to the header/footer
                    # section change that follows right after.
                    $atLineStart = $true
                    $pageLineCount = 0
                }
                else {
                    [void]$sb.Append('\page' + "`r`n")
                    $atLineStart = $true
                    $pageLineCount = 0
                }
            }
            elseif ($cmd -eq 'cp' -and $lineEnd -gt $restStart) {
                # .cp N = "Conditional Page": break now if fewer than N lines
                # remain on the current page. Explains pages that end early
                # (not fully filled) in the original.
                $cpRaw = -join (($Bytes[$restStart..($lineEnd - 1)]) | ForEach-Object { [char]($_ -band 0x7F) })
                $cpValue = $cpRaw.Trim() -as [int]
                if ($cpValue -and ($LinesPerPage - $pageLineCount) -lt $cpValue) {
                    [void]$sb.Append('\page' + "`r`n")
                    $pageLineCount = 0
                    $justAutoBroke = $true
                }
            }
            elseif ($cmd -eq 'he' -or $cmd -eq 'fo') {
                # The header/footer text can change partway through a
                # document (e.g. page numbering turned off for an appendix).
                # RTF represents that as a new section with its own header/
                # footer, so start one here whenever the text actually
                # changes. \sectd resets ALL section properties, so both
                # header and footer (and the page setup) must be re-stated
                # even if only one of them changed. This section break is
                # the SOLE page transition for this point - see the .pa
                # look-ahead above, which defers to this instead of also
                # emitting its own \page right before it.
                $newText = Get-DecodedDotCommandText -Bytes $Bytes -RestStart $restStart -LineEnd $lineEnd
                $changed = $false
                if ($cmd -eq 'he' -and $newText -ne $currentHeaderText) { $currentHeaderText = $newText; $changed = $true }
                if ($cmd -eq 'fo' -and $newText -ne $currentFooterText) { $currentFooterText = $newText; $changed = $true }

                if ($changed) {
                    [void]$sb.Append('\sect\sectd' + "`r`n")
                    [void]$sb.Append("\paperw$paperWidth\paperh$paperHeight\margl$marginLeft\margr$marginRight\margt$marginTop\margb$marginBottom\headery$headerY\footery$footerY" + "`r`n")
                    [void]$sb.Append("\sl$twipsPerLine\slmult0" + "`r`n")
                    if ($currentHeaderText) {
                        [void]$sb.Append('{\header\pard ' + (ConvertTo-RtfHeaderFooterText $currentHeaderText) + '\par}' + "`r`n")
                    } else {
                        [void]$sb.Append('{\header\pard\par}' + "`r`n")
                    }
                    if ($currentFooterText) {
                        [void]$sb.Append('{\footer\pard ' + (ConvertTo-RtfHeaderFooterText $currentFooterText) + '\par}' + "`r`n")
                    } else {
                        [void]$sb.Append('{\footer\pard\par}' + "`r`n")
                    }
                    $atLineStart = $true
                    $pageLineCount = 0
                    $justAutoBroke = $false
                }
            }

            # Swallow this dot-command line's own line ending here - it does
            # not count as a content line, otherwise the next .pa would
            # falsely look like it already "has content" and the blank-page
            # detection above would not work reliably.
            $lineEnd = $afterThisLine
            $atLineStart = $true
            $i = $lineEnd
            continue
        }

        # --- Control code Ctrl-B (0x02): bold on/off ---
        # The masked value is checked because control codes, just like
        # normal characters, can end up marked with the high bit by
        # WordStar's word-wrap mechanism (e.g. 0x82 instead of 0x02) -
        # otherwise bold can end up unbalanced ("stuck on") and leak
        # through to the end of the document.
        if (($b -band 0x7F) -eq 0x02) {
            $bold = -not $bold
            [void]$sb.Append($(if ($bold) { '\b ' } else { '\b0 ' }))
            $atLineStart = $false
            $i++
            continue
        }

        # --- Control code Ctrl-S (0x13): underline on/off ---
        if (($b -band 0x7F) -eq 0x13) {
            $underline = -not $underline
            [void]$sb.Append($(if ($underline) { '\ul ' } else { '\ulnone ' }))
            $atLineStart = $false
            $i++
            continue
        }

        # --- Soft hyphen (hyphenation marker, usually 0x1F): ---
        # WordStar inserts this control character where a word was
        # automatically hyphenated. Since we break the line at exactly the
        # same spot as the original anyway, we output a visible hyphen here
        # instead of discarding it like other control characters.
        if (($b -band 0x7F) -eq 0x1F) {
            [void]$sb.Append('-')
            $atLineStart = $false
            $justAutoBroke = $false
            $i++
            continue
        }

        # --- Other control characters (0x00-0x1F, not handled above) -> skip ---
        if ($b -lt 0x20) {
            $i++
            continue
        }

        # --- Normal character: always strip the high bit (word-wrap ---
        # --- marker) first, then look it up in the umlaut table. This ---
        # --- also correctly recognizes word-wrap-marked umlaut ---
        # --- substitute characters (e.g. 0xFE instead of 0x7E for ss).
        $charByte = $b -band 0x7F
        [void]$sb.Append((ConvertTo-RtfCharString -CharByte $charByte))
        $atLineStart = $false
        $justAutoBroke = $false
        $i++
    }

    [void]$sb.Append('}')
    return $sb.ToString()
}

function Convert-WordStarFile {
    param(
        [string]$InputFile,
        [string]$OutFile,
        [bool]$KeepDotCommands,
        [string]$PaperSize,
        [int]$LinesPerPage
    )

    Write-Host "Converting: $InputFile -> $OutFile"
    $bytes = [System.IO.File]::ReadAllBytes($InputFile)
    $pageSettings = Get-WordStarPageSettings -Bytes $bytes

    $effectiveLinesPerPage = $LinesPerPage
    if ($effectiveLinesPerPage -le 0) {
        # Derive automatically from the page settings:
        # lines/page = .pl - .mt - .mb + 1 - (1 if header) - (1 if footer)
        # (formula calibrated empirically against table-of-contents page numbers)
        if ($pageSettings.PageLengthLines) {
            $pl = $pageSettings.PageLengthLines
            $mt = if ($pageSettings.TopMarginLines) { $pageSettings.TopMarginLines } else { 0 }
            $mb = if ($pageSettings.BottomMarginLines) { $pageSettings.BottomMarginLines } else { 0 }
            $hOverhead = if ($pageSettings.HeaderText) { 1 } else { 0 }
            $fOverhead = if ($pageSettings.FooterText) { 1 } else { 0 }
            $effectiveLinesPerPage = $pl - $mt - $mb + 1 - $hOverhead - $fOverhead
            Write-Host "  Automatically computed lines/page: $effectiveLinesPerPage (from .pl=$pl .mt=$mt .mb=$mb)"
        }
        else {
            $effectiveLinesPerPage = 32
            Write-Host "  No .pl value found, using default: $effectiveLinesPerPage"
        }
    }

    $rtf = Convert-WordStarBytesToRtf -Bytes $bytes -KeepDotCommands $KeepDotCommands -PageSettings $pageSettings -PaperSize $PaperSize -LinesPerPage $effectiveLinesPerPage

    # RTF is plain 7-bit ASCII -> write without a BOM, as ASCII
    [System.IO.File]::WriteAllText($OutFile, $rtf, [System.Text.Encoding]::ASCII)
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

$item = Get-Item -LiteralPath $Path -ErrorAction Stop

$filesToConvert = @()

if ($item.PSIsContainer) {
    $patterns = $Filter -split ';'
    foreach ($pattern in $patterns) {
        $filesToConvert += Get-ChildItem -LiteralPath $item.FullName -Filter $pattern.Trim() -Recurse:$Recurse -File
    }
    $filesToConvert = $filesToConvert | Sort-Object FullName -Unique
}
else {
    $filesToConvert = @($item)
}

if (-not $filesToConvert -or $filesToConvert.Count -eq 0) {
    Write-Warning "No matching files found."
    return
}

if ($DiagnoseEncoding) {
    foreach ($file in $filesToConvert) {
        Write-Host "=== $($file.FullName) ===" -ForegroundColor Green
        Show-HighBitByteReport -InputFile $file.FullName
        Write-Host ""
    }
    return
}

foreach ($file in $filesToConvert) {
    $targetDir = if ($OutputPath) { $OutputPath } else { $file.DirectoryName }
    if (-not (Test-Path -LiteralPath $targetDir)) {
        New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
    }
    $outFile = Join-Path $targetDir ([System.IO.Path]::GetFileNameWithoutExtension($file.Name) + '.rtf')
    Convert-WordStarFile -InputFile $file.FullName -OutFile $outFile -KeepDotCommands $KeepDotCommands.IsPresent -PaperSize $PaperSize -LinesPerPage $LinesPerPage
}

Write-Host "Done. $($filesToConvert.Count) file(s) processed."
