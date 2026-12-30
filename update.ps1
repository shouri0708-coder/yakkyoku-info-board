#Requires -Version 5.1
<#
  update.ps1 - Yakkyoku Info Board data collector

  Reads sources.json, fetches every RSS feed / web page listed there,
  classifies the items, merges them with data/items.json (history) and
  writes data/items.js for index.html.

  NOTE: this file is intentionally ASCII-only (all Japanese strings live in
  sources.json) so Windows PowerShell 5.1 reads it correctly without a BOM.

  Usage:
    powershell -NoProfile -ExecutionPolicy Bypass -File update.ps1 [-Open] [-Public] [-KeepDays 730] [-TimeoutSec 30]
    -Public : build for the public GitHub Pages site (sources flagged publicNoSummary keep title + link only)
#>
[CmdletBinding()]
param(
    [switch]$Open,
    [switch]$Public,
    [int]$KeepDays = 730,
    [int]$TimeoutSec = 30
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]'Tls12,Tls13' } catch { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }

$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $Root 'sources.json'
$DataDir    = Join-Path $Root 'data'
$ItemsJson  = Join-Path $DataDir 'items.json'
$ItemsJs    = Join-Path $DataDir 'items.js'
$IndexHtml  = Join-Path $Root 'index.html'
$UserAgent  = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36 YakkyokuInfoBoard/1.0'
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
$Inv        = [Globalization.CultureInfo]::InvariantCulture

# ---------------------------------------------------------------- helpers

function Read-JsonFile([string]$Path) {
    $text = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    return ($text | ConvertFrom-Json)
}

function Write-TextFile([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

function ConvertTo-Hashtable($obj) {
    $h = [ordered]@{}
    if ($null -eq $obj) { return $h }
    foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
    return $h
}

function Get-Prop($obj, [string]$Name, $Default = $null) {
    if ($null -eq $obj) { return $Default }
    if ($obj -is [System.Collections.IDictionary]) {
        if ($obj.Contains($Name) -and $null -ne $obj[$Name]) { return $obj[$Name] }
        return $Default
    }
    $p = $obj.PSObject.Properties[$Name]
    if ($null -ne $p -and $null -ne $p.Value) { return $p.Value }
    return $Default
}

function ConvertTo-DecodedText([byte[]]$Bytes, [string]$ContentType) {
    $charset = $null
    if ($ContentType -and $ContentType -match 'charset\s*=\s*"?([\w\-]+)') { $charset = $Matches[1] }
    if (-not $charset) {
        $head = [Text.Encoding]::ASCII.GetString($Bytes, 0, [Math]::Min(2048, $Bytes.Length))
        if ($head -match '(?i)encoding\s*=\s*["'']([\w\-]+)') { $charset = $Matches[1] }
        elseif ($head -match '(?i)charset\s*=\s*["'']?([\w\-]+)') { $charset = $Matches[1] }
    }
    $enc = [Text.Encoding]::UTF8
    if ($charset) {
        $c = $charset.ToLowerInvariant()
        if ($c -match '^(shift[_-]?jis|sjis|x-sjis|windows-31j|cp932|ms932)$') { $enc = [Text.Encoding]::GetEncoding(932) }
        elseif ($c -match '^(euc[_-]?jp|x-euc-jp)$') { $enc = [Text.Encoding]::GetEncoding(51932) }
        elseif ($c -eq 'iso-2022-jp') { $enc = [Text.Encoding]::GetEncoding(50220) }
        elseif ($c -match '^utf-?8$') { $enc = [Text.Encoding]::UTF8 }
        else { try { $enc = [Text.Encoding]::GetEncoding($charset) } catch { $enc = [Text.Encoding]::UTF8 } }
    }
    $text = $enc.GetString($Bytes)
    if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    return $text
}

function Invoke-Fetch([string]$Url) {
    $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec -UserAgent $UserAgent -Headers @{ 'Accept-Language' = 'ja,en;q=0.8' }
    $bytes = $resp.RawContentStream.ToArray()
    $ct = ''
    try { $ct = [string]$resp.Headers['Content-Type'] } catch { }
    return (ConvertTo-DecodedText -Bytes $bytes -ContentType $ct)
}

function Remove-Html([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return '' }
    $x = [regex]::Replace($s, '(?is)<(script|style)[^>]*>.*?</\1>', ' ')
    $x = [regex]::Replace($x, '(?i)<br\s*/?>', ' ')
    $x = [regex]::Replace($x, '<[^>]+>', ' ')
    $x = [Net.WebUtility]::HtmlDecode($x)
    $x = [regex]::Replace($x, '[\s\u00A0\u3000]+', ' ')
    return $x.Trim()
}

$script:DigitEvaluator = [System.Text.RegularExpressions.MatchEvaluator] { param($m) [string][char]([int][char]$m.Value[0] - 0xFEE0) }
function ConvertTo-HalfWidthDigits([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return '' }
    return [regex]::Replace($s, '[\uFF10-\uFF19]', $script:DigitEvaluator)
}

function Remove-SizeSuffix([string]$t) {
    if ([string]::IsNullOrEmpty($t)) { return '' }
    # "[PDF 519KB]", "(PDF,77KB)", "[PDF keishiki: 5,671KB]" and a trailing "new"/"NEW!" marker
    $p = '(?i)\s*[\[\(\uFF3B\uFF08]\s*(?:PDF|EXCEL|WORD|POWERPOINT|ZIP|XLSX?|DOCX?|PPTX?)?\s*(?:\u5F62\u5F0F)?\s*[,:\uFF0C\uFF1A]?\s*[\d.,]+\s*[KMG]?B\s*[\]\)\uFF3D\uFF09]\s*$'
    # the same note in the middle of a feed title: "...about the restriction[233KB] (2026-12-23)"
    $mid = '(?i)\s*[\[\(\uFF3B\uFF08]\s*(?:PDF|EXCEL|WORD|POWERPOINT|ZIP|XLSX?|DOCX?|PPTX?)?\s*(?:\u5F62\u5F0F)?\s*[,:\uFF0C\uFF1A]?\s*[\d.,]+\s*[KMG]B\s*[\]\)\uFF3D\uFF09]'
    $x = [regex]::Replace($t, '(?i)\s*\uFF1C?new!?\s*$', '')
    for ($i = 0; $i -lt 2; $i++) { $x = [regex]::Replace($x, $p, '') }
    $x = [regex]::Replace($x, '(?i)\s*\uFF1C?new!?\s*$', '')
    $x = [regex]::Replace($x, $mid, '')
    return $x.Trim()
}

function Resolve-Link([string]$Base, [string]$Href) {
    $h = [Net.WebUtility]::HtmlDecode($Href).Trim()
    try { return (New-Object System.Uri((New-Object System.Uri($Base)), $h)).AbsoluteUri } catch { return $h }
}

function Get-ShortHash([string]$s) {
    $md5 = [Security.Cryptography.MD5]::Create()
    try {
        $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$s))
        return ([BitConverter]::ToString($bytes)).Replace('-', '').Substring(0, 10).ToLowerInvariant()
    } finally { $md5.Dispose() }
}

function New-DateSafe([int]$y, [int]$mo, [int]$d) {
    try { return (New-Object DateTime($y, $mo, $d, 0, 0, 0, [DateTimeKind]::Local)) } catch { return $null }
}

# Parses Japanese dates (Reiwa/Heisei era dates, "yyyy nen m gatsu d nichi", yyyy.mm.dd ...). Returns [DateTime] or $null.
function ConvertFrom-JapaneseDate([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $t = ConvertTo-HalfWidthDigits $Text
    $m = [regex]::Match($t, '(\u4EE4\u548C|\u5E73\u6210)\s*(\d{1,2}|\u5143)\s*\u5E74\s*(\d{1,2})\s*\u6708\s*(\d{1,2})\s*\u65E5')
    if ($m.Success) {
        $era = $m.Groups[1].Value
        $y = $m.Groups[2].Value
        if ($y -eq [string][char]0x5143) { $n = 1 } else { $n = [int]$y }
        if ($era -eq ([string][char]0x4EE4 + [string][char]0x548C)) { $year = 2018 + $n } else { $year = 1988 + $n }
        return (New-DateSafe $year ([int]$m.Groups[3].Value) ([int]$m.Groups[4].Value))
    }
    $m = [regex]::Match($t, '(\d{4})\s*\u5E74\s*(\d{1,2})\s*\u6708\s*(\d{1,2})\s*\u65E5')
    if ($m.Success) { return (New-DateSafe ([int]$m.Groups[1].Value) ([int]$m.Groups[2].Value) ([int]$m.Groups[3].Value)) }
    $m = [regex]::Match($t, '(?<!\d)(\d{4})[./-](\d{1,2})[./-](\d{1,2})(?!\d)')
    if ($m.Success) { return (New-DateSafe ([int]$m.Groups[1].Value) ([int]$m.Groups[2].Value) ([int]$m.Groups[3].Value)) }
    return $null
}

$script:JpDateAny = '(?:\u4EE4\u548C|\u5E73\u6210)\s*(?:\d{1,2}|\u5143)\s*\u5E74\s*\d{1,2}\s*\u6708\s*\d{1,2}\s*\u65E5|\d{4}\s*\u5E74\s*\d{1,2}\s*\u6708\s*\d{1,2}\s*\u65E5|(?<!\d)\d{4}[./-]\d{1,2}[./-]\d{1,2}(?!\d)'
# Picks the most plausible publication date in a text: the last date that is not in the
# future (notice titles end with "(Reiwa 7.10.30 ...hatsu No.2)"), otherwise the earliest one.
function Get-BestJapaneseDate([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $t = ConvertTo-HalfWidthDigits $Text
    $ms = [regex]::Matches($t, $script:JpDateAny)
    if ($ms.Count -eq 0) { return $null }
    $limit = (Get-Date).Date.AddDays(1)
    $dates = @()
    foreach ($mm in $ms) { $d = ConvertFrom-JapaneseDate $mm.Value; if ($d) { $dates += $d } }
    if ($dates.Count -eq 0) { return $null }
    $past = @($dates | Where-Object { $_ -le $limit })
    if ($past.Count -gt 0) { return $past[$past.Count - 1] }
    return @($dates | Sort-Object)[0]
}

# Year+month only ("Reiwa 8 nen 11 gatsu") -> first day of that month, or $null.
function ConvertFrom-JapaneseMonth([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $null }
    $t = ConvertTo-HalfWidthDigits $Text
    $m = [regex]::Match($t, '(\u4EE4\u548C|\u5E73\u6210)\s*(\d{1,2}|\u5143)\s*\u5E74\s*(\d{1,2})\s*\u6708')
    if ($m.Success) {
        if ($m.Groups[2].Value -eq [string][char]0x5143) { $n = 1 } else { $n = [int]$m.Groups[2].Value }
        if ($m.Groups[1].Value -eq ([string][char]0x4EE4 + [string][char]0x548C)) { $year = 2018 + $n } else { $year = 1988 + $n }
        return (New-DateSafe $year ([int]$m.Groups[3].Value) 1)
    }
    $m = [regex]::Match($t, '(\d{4})\s*\u5E74\s*(\d{1,2})\s*\u6708')
    if ($m.Success) { return (New-DateSafe ([int]$m.Groups[1].Value) ([int]$m.Groups[2].Value) 1) }
    return $null
}

# Parses RSS/Atom dates. Returns [DateTimeOffset] or $null.
function ConvertFrom-FeedDate([string]$s) {
    if ([string]::IsNullOrWhiteSpace($s)) { return $null }
    $x = $s.Trim()
    $x = [regex]::Replace($x, 'T(\d{2}):(\d{2}):Z$', 'T$1:$2:00Z')
    $x = [regex]::Replace($x, '\s+(UT|GMT)$', ' +00:00')
    $x = [regex]::Replace($x, '([+-]\d{2})(\d{2})$', '$1:$2')
    $styles = [Globalization.DateTimeStyles]::AssumeLocal -bor [Globalization.DateTimeStyles]::AllowWhiteSpaces
    try { return [DateTimeOffset]::Parse($x, $Inv, $styles) } catch { }
    $d = ConvertFrom-JapaneseDate $s
    if ($d) { return (New-Object DateTimeOffset($d)) }
    return $null
}

function New-InfoItem {
    param(
        [string]$Link, [string]$Title, [string]$Summary, $Date, [string]$SourceKey,
        [string]$Section = '', [string]$Label = '', [string[]]$Tags = @(), [string]$Id = ''
    )
    $dateStr = $null; $dtStr = $null
    if ($Date -is [DateTimeOffset]) {
        $loc = $Date.ToLocalTime()
        $dateStr = $loc.ToString('yyyy-MM-dd', $Inv)
        $dtStr = $loc.ToString('yyyy-MM-ddTHH:mm:sszzz', $Inv)
    } elseif ($Date -is [DateTime]) {
        $dateStr = $Date.ToString('yyyy-MM-dd', $Inv)
    }
    if (-not $Id) { $Id = $Link }
    if ($Summary -and $Summary.Length -gt 240) { $Summary = $Summary.Substring(0, 240) + '...' }
    return [ordered]@{
        id = $Id; link = $Link; title = $Title; summary = $Summary; date = $dateStr; dateTime = $dtStr
        source = $SourceKey; section = $Section; label = $Label; tags = @($Tags | Where-Object { $_ })
    }
}

# ---------------------------------------------------------------- parsers

function Get-ChildText($node, [string[]]$Names) {
    foreach ($n in $Names) {
        foreach ($c in $node.ChildNodes) {
            if ($c.NodeType -ne 'Element') { continue }
            if ($c.LocalName -eq $n) {
                $v = $c.InnerText
                if (-not [string]::IsNullOrWhiteSpace($v)) { return $v.Trim() }
            }
        }
    }
    return $null
}

function Get-FeedLink($node) {
    $alt = $null; $any = $null
    foreach ($c in $node.ChildNodes) {
        if ($c.NodeType -ne 'Element' -or $c.LocalName -ne 'link') { continue }
        $href = $null
        if ($c.Attributes -and $c.Attributes['href']) { $href = $c.Attributes['href'].Value }
        if (-not $href) { $href = $c.InnerText }
        if ([string]::IsNullOrWhiteSpace($href)) { continue }
        $rel = ''
        if ($c.Attributes -and $c.Attributes['rel']) { $rel = $c.Attributes['rel'].Value }
        if (-not $any) { $any = $href.Trim() }
        if (($rel -eq '' -or $rel -eq 'alternate') -and -not $alt) { $alt = $href.Trim() }
    }
    if ($alt) { return $alt }
    if ($any) { return $any }
    if ($node.Attributes -and $node.Attributes['rdf:about']) { return $node.Attributes['rdf:about'].Value }
    return $null
}

function Read-FeedItems($Source, [string]$Text) {
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    try { $doc.LoadXml($Text) }
    catch {
        $clean = [regex]::Replace($Text, '[^\x09\x0A\x0D\x20-\uD7FF\uE000-\uFFFD]', '')
        $doc.LoadXml($clean)
    }
    $nodes = @()
    $nodes += @($doc.GetElementsByTagName('item'))
    $nodes += @($doc.GetElementsByTagName('entry'))
    if ($nodes.Count -eq 0) { throw 'no <item>/<entry> elements found' }
    $items = @()
    foreach ($n in $nodes) {
        $title = Remove-SizeSuffix (Remove-Html (Get-ChildText $n @('title')))
        $link = Get-FeedLink $n
        if (-not $title -or -not $link) { continue }
        $link = [Net.WebUtility]::HtmlDecode($link)
        $desc = Get-ChildText $n @('description', 'summary', 'encoded', 'content')
        $summary = ''
        if ($desc) { $summary = Remove-Html $desc }
        $dateRaw = Get-ChildText $n @('date', 'pubDate', 'updated', 'published', 'issued', 'modified')
        $date = ConvertFrom-FeedDate $dateRaw
        $tags = @()
        foreach ($c in $n.ChildNodes) {
            if ($c.NodeType -ne 'Element') { continue }
            if ($c.LocalName -eq 'category' -or $c.LocalName -eq 'subject') {
                $v = Remove-Html $c.InnerText
                if (-not $v -and $c.Attributes -and $c.Attributes['term']) { $v = $c.Attributes['term'].Value }
                if ($v -and $tags.Count -lt 3 -and $tags -notcontains $v) { $tags += $v }
            }
        }
        # PMDA-style "[category]" prefix in titles -> tag
        $m = [regex]::Match($title, '^\s*[\[\uFF3B]([^\]\uFF3D]{1,12})[\]\uFF3D]\s*')
        if ($m.Success) { $tags = @($m.Groups[1].Value) + $tags; $title = $title.Substring($m.Length).Trim() }
        $items += New-InfoItem -Link $link -Title $title -Summary $summary -Date $date -SourceKey $Source.key -Tags $tags
    }
    return $items
}

# Generic parser for MHLW content pages: every link to a document (pdf/xlsx/...) or sub page.
function Read-PageLinks($Source, [string]$Html, [string]$Url) {
    $body = $Html
    $start = $body.IndexOf('<h1')
    if ($start -gt 0) { $body = $body.Substring($start) }
    $end = -1
    foreach ($marker in @('<footer', 'id="footer"', 'class="l-footer', 'id="l-footer', 'class="footer')) {
        $i = $body.IndexOf($marker)
        if ($i -gt 0 -and ($end -lt 0 -or $i -lt $end)) { $end = $i }
    }
    if ($end -gt 0) { $body = $body.Substring(0, $end) }
    $extraPattern = [string](Get-Prop $Source 'linkPattern' '')
    $rx = '(?is)<h(?<lvl>[1-4])[^>]*>(?<h>.*?)</h\k<lvl>>|<a\s[^>]*?href="(?<href>[^"]+)"[^>]*>(?<a>.*?)</a>'
    # generic link captions such as "summary", "full version", "attachment" (Japanese) that need context
    $genericTitle = '^(\u6982\u8981\u7248?|\u5168\u4F53\u7248|\u672C\u6587|\u5225\u7D19|\u5225\u6DFB|\u5168\u6587|\u65B0\u65E7\u5BFE\u7167\u8868|\u65B0\u65E7\u5BFE\u7167\u6761\u6587|\u8CC7\u6599|\u53C2\u8003\u8CC7\u6599|\u69D8\u5F0F|\u8A73\u7D30|\u6982\u8981)$'
    $leadingBullets = '^[\s\u25C6\u25CB\u25CF\u25A0\u30FB\u203B\uFF1C\u3008\u3010\u3011\u25B6\u2605\u2606\-\*>]+'
    $section = ''
    $items = @()
    $seen = @{}
    $lastEnd = 0
    $prevCtxDate = $null
    $prevCtxLabel = ''
    $tomorrow = (Get-Date).Date.AddDays(1)
    foreach ($m in [regex]::Matches($body, $rx)) {
        # text between the previous token (heading/anchor) and this one = context of the link
        $winHtml = ''
        if ($m.Index -gt $lastEnd) { $winHtml = $body.Substring($lastEnd, $m.Index - $lastEnd) }
        $lastEnd = $m.Index + $m.Length
        if ($m.Groups['h'].Success) {
            if ($m.Groups['lvl'].Value -ne '1') {
                $section = Remove-Html $m.Groups['h'].Value
                if ($section.Length -gt 60) { $section = $section.Substring(0, 60) }
            }
            $prevCtxDate = $null; $prevCtxLabel = ''
            continue
        }
        $href = $m.Groups['href'].Value
        if ($href -match '^(#|javascript:|mailto:)') { continue }
        $isFile = $href -match '(?i)\.(pdf|xlsx?|docx?|pptx?|zip|csv)(\?|#|$)'
        $isPage = $href -match '(?i)/stf/newpage_\d+\.html|/content/|/stf/houdou/|/stf/shingi/'
        if (-not $isFile -and -not $isPage -and $extraPattern -and ($href -match $extraPattern)) { $isPage = $true }
        if (-not $isFile -and -not $isPage) { continue }
        $inner = $m.Groups['a'].Value
        # a category label inside the anchor (MHLW news list: <em class="m-listNews__label"><span>..</span></em>)
        $anchorLabel = ''
        $alm = [regex]::Match($inner, '(?is)<(em|span)[^>]*class="[^"]*label[^"]*"[^>]*>(.*?)</\1>')
        if ($alm.Success) { $anchorLabel = (Remove-Html $alm.Groups[2].Value).Trim(); $inner = $inner.Remove($alm.Index, $alm.Length) }
        $inner = [regex]::Replace($inner, '(?is)<em[^>]*class="[^"]*icnNew[^"]*"[^>]*>.*?</em>', '')
        $title = Remove-SizeSuffix (Remove-Html $inner)
        if ($title.Length -lt 2) { continue }
        if ($title -match '^(?i)(\u3053\u3061\u3089|PDF|Excel|Word|\u5225\u7D19)$') { continue }
        $link = Resolve-Link $Url $href
        if ($link -match '^https?://[^/.]+/?$') { continue }
        if ($seen.ContainsKey($link)) { continue }
        $seen[$link] = $true

        $winText = Remove-Html $winHtml
        $ctxDate = $null; $ctxLabel = ''
        if (([regex]::Replace($winText, $leadingBullets, '')).Trim().Length -lt 3) {
            # same line / same list item as the previous link ("summary | full version") -> inherit its context
            $ctxDate = $prevCtxDate; $ctxLabel = $prevCtxLabel
        } else {
            $ctxDate = Get-BestJapaneseDate $winText
            $parts = @([regex]::Split($winText, '[\u3002\uFF0E\uFF61\u3011\uFF1E\n]') | ForEach-Object { ([regex]::Replace($_, $leadingBullets, '')).Trim() } | Where-Object { $_ })
            if ($parts.Count -gt 0) { $ctxLabel = $parts[$parts.Count - 1] }
            if ($ctxLabel.Length -gt 60) { $ctxLabel = $ctxLabel.Substring($ctxLabel.Length - 60) }
        }
        $prevCtxDate = $ctxDate; $prevCtxLabel = $ctxLabel

        # date: a dated section heading ("2026-12-28 posted") wins; then the title, unless it only names a
        # future event date; then the surrounding text; then a month-only label
        $date = $null
        if ($section) { $date = ConvertFrom-JapaneseDate $section }
        if (-not $date) {
            $date = Get-BestJapaneseDate $title
            if ($date -and $date -gt $tomorrow -and $ctxDate) { $date = $ctxDate }
        }
        if (-not $date) { $date = $ctxDate }
        if (-not $date -and $ctxLabel) { $date = ConvertFrom-JapaneseMonth $ctxLabel }

        if ($title.Length -le 3 -or $title -match $genericTitle) {
            # context label minus "posted"/"NEW" markers and file-size notes like "[PDF:214KB]" that
            # belong to the previous link; fall back to the section heading when nothing useful is left
            $lab = ''
            if ($ctxLabel) {
                $lab = [regex]::Replace($ctxLabel, '(?i)(\u63B2\u8F09|\uFF1C?NEW!?)', '')
                $lab = [regex]::Replace($lab, '(?i)[\[\(\uFF3B\uFF08]\s*(?:PDF|EXCEL|WORD|POWERPOINT|ZIP|XLSX?|DOCX?|PPTX?)?\s*(?:\u5F62\u5F0F)?\s*[,:\uFF0C\uFF1A]?\s*[\d.,]+\s*[KMG]?B\s*[\]\)\uFF3D\uFF09]', '')
                $lab = ([regex]::Replace($lab, '^[\s\p{P}]+|[\s\p{P}]+$', '')).Trim()
            }
            if (-not $lab -and $section) { $lab = (Remove-SizeSuffix $section).Trim() }
            if ($lab) { $title = $lab + ' ' + $title }
        }
        $items += New-InfoItem -Link $link -Title $title -Summary '' -Date $date -SourceKey $Source.key -Section $section -Label $anchorLabel
    }
    if ($items.Count -eq 0) { throw 'no document links found on page' }
    return $items
}

function Read-NichiyakuNews($Source, [string]$Html, [string]$Url) {
    $items = @()
    foreach ($b in [regex]::Matches($Html, '(?is)<li class="newsList_item">(.*?)</li>')) {
        $blk = $b.Groups[1].Value
        $am = [regex]::Match($blk, '(?is)<a\s+href="([^"]+)"[^>]*class="newsList_title"[^>]*>(.*?)</a>')
        if (-not $am.Success) { continue }
        $href = [Net.WebUtility]::HtmlDecode($am.Groups[1].Value)
        $href = [regex]::Replace($href, '&(page|t)=\d+', '')
        $link = Resolve-Link $Url $href
        $title = Remove-Html $am.Groups[2].Value
        $label = ''
        $lm = [regex]::Match($blk, '(?is)<span class="badge[^"]*">(.*?)</span>')
        if ($lm.Success) { $label = Remove-Html $lm.Groups[1].Value }
        $date = $null
        $dm = [regex]::Match($blk, '(?is)<time class="date">\s*([\d.]+)\s*</time>')
        if ($dm.Success) { $date = ConvertFrom-JapaneseDate $dm.Groups[1].Value }
        $items += New-InfoItem -Link $link -Title $title -Summary '' -Date $date -SourceKey $Source.key -Label $label
    }
    if ($items.Count -eq 0) { throw 'no news items parsed' }
    return $items
}

function Read-HiyariNews($Source, [string]$Html, [string]$Url) {
    $items = @()
    foreach ($b in [regex]::Matches($Html, '(?is)<div class="info_box">(.*?)</div>')) {
        $blk = $b.Groups[1].Value
        $dm = [regex]::Match($blk, '(?is)<strong[^>]*>\s*([\d.]+)\s*</strong>')
        $date = $null
        if ($dm.Success) { $date = ConvertFrom-JapaneseDate $dm.Groups[1].Value }
        $rest = [regex]::Replace($blk, '(?is)<strong[^>]*>.*?</strong>', '')
        $text = Remove-Html ([regex]::Replace($rest, '(?is)<a[^>]*>\s*PDF\s*</a>', ''))
        if (-not $text) { continue }
        $title = $text
        if ($title.Length -gt 90) { $title = $title.Substring(0, 90) + '...' }
        $hm = [regex]::Match($rest, '(?i)href="([^"]+)"')
        $dateKey = 'nodate'
        if ($dm.Success) { $dateKey = $dm.Groups[1].Value }
        if ($hm.Success) { $link = Resolve-Link $Url $hm.Groups[1].Value } else { $link = $Url }
        $id = $link
        if (-not $hm.Success) { $id = $Url + '#' + $dateKey + '-' + (Get-ShortHash $text) }
        $items += New-InfoItem -Link $link -Title $title -Summary $text -Date $date -SourceKey $Source.key -Id $id
    }
    if ($items.Count -eq 0) { throw 'no notice blocks parsed' }
    return $items
}

function Read-SskUpdates($Source, [string]$Html, [string]$Url) {
    $items = @()
    $rx = '(?is)<span class="top_koshin_date">(.*?)</span>\s*<span class="top_koshin_tag">(.*?)</span>\s*</span>\s*<span class="link_txt">\s*<a[^>]*href="([^"]+)"[^>]*>(.*?)</a>'
    foreach ($m in [regex]::Matches($Html, $rx)) {
        $dateText = Remove-Html $m.Groups[1].Value
        $date = ConvertFrom-JapaneseDate $dateText
        $tag = Remove-Html $m.Groups[2].Value
        $link = Resolve-Link $Url $m.Groups[3].Value
        $title = Remove-Html $m.Groups[4].Value
        $id = $link + '#' + (Get-ShortHash ($dateText + '|' + $title))
        $items += New-InfoItem -Link $link -Title $title -Summary '' -Date $date -SourceKey $Source.key -Label $tag -Tags @($tag) -Id $id
    }
    if ($items.Count -eq 0) { throw 'no update entries parsed' }
    return $items
}

function Read-ChuikyoList($Source, [string]$Html, [string]$Url) {
    $items = @()
    $fmt = [string](Get-Prop $Source 'titleFormat' '{0} {1}')
    $joiner = [string](Get-Prop $Source 'joiner' ' / ')
    foreach ($row in [regex]::Matches($Html, '(?is)<tr>(.*?)</tr>')) {
        $r = $row.Groups[1].Value
        $rm = [regex]::Match($r, '\u7B2C\s*(\d+)\s*\u56DE')
        if (-not $rm.Success) { continue }
        $date = ConvertFrom-JapaneseDate (Remove-Html $r)
        if (-not $date) { continue }
        $agenda = @()
        foreach ($li in [regex]::Matches($r, '(?is)<li[^>]*>(.*?)</li>')) {
            $t = Remove-Html $li.Groups[1].Value
            if ($t) { $agenda += $t }
        }
        $lm = [regex]::Match($r, '(?i)href="([^"]+newpage_\d+\.html)"')
        if ($lm.Success) { $link = Resolve-Link $Url $lm.Groups[1].Value } else { $link = $Url + '#' + $rm.Groups[1].Value }
        $full = [string]::Format($fmt, $rm.Groups[1].Value, ($agenda -join $joiner))
        $title = $full; $summary = ''
        if ($full.Length -gt 160) { $title = $full.Substring(0, 160) + '...'; $summary = $full }
        $items += New-InfoItem -Link $link -Title $title -Summary $summary -Date $date -SourceKey $Source.key
    }
    if ($items.Count -eq 0) { throw 'no meeting rows parsed' }
    return $items
}

# MHLW "hourei" database: "new notices / new laws pending registration" pages.
function Read-HoureiNew($Source, [string]$Html, [string]$Url) {
    $items = @()
    $rx = '(?is)<B>(?<bureau>[^<]*?)\s*\u65B0\u7740\u306E(?:\u901A\u77E5|\u6CD5\u4EE4)</B>|<B>(?<date>[^<]*?)\u63B2\u8F09</B>|<LI style="list-style-type:\s*circle[^"]*"[^>]*>\s*<A HREF="(?<href>[^"]+)"[^>]*>(?<title>.*?)</A>(?<rest>.*?)(?=<LI|</UL>|<PRE|<A name|$)'
    $bureau = ''
    $date = $null
    $relevantBureaus = @(Get-Prop $Source 'relevantBureaus' @())
    foreach ($m in [regex]::Matches($Html, $rx)) {
        if ($m.Groups['bureau'].Success) { $bureau = Remove-Html $m.Groups['bureau'].Value; continue }
        if ($m.Groups['date'].Success) { $date = ConvertFrom-JapaneseDate (Remove-Html $m.Groups['date'].Value); continue }
        if (-not $m.Groups['href'].Success) { continue }
        $link = Resolve-Link $Url $m.Groups['href'].Value
        $title = Remove-SizeSuffix (Remove-Html $m.Groups['title'].Value)
        if (-not $title) { continue }
        $dept = ''
        $dm = [regex]::Match($m.Groups['rest'].Value, '\u3010(.*?)\u3011')
        if ($dm.Success) { $dept = Remove-Html $dm.Groups[1].Value }
        $tags = @()
        if ($bureau) { $tags += $bureau }
        $it = New-InfoItem -Link $link -Title $title -Summary $dept -Date $date -SourceKey $Source.key -Section $bureau -Tags $tags
        if ($relevantBureaus.Count -gt 0) { $it['relevantHint'] = [bool]($relevantBureaus -contains $bureau) }
        $items += $it
    }
    if ($items.Count -eq 0) { throw 'no notices parsed' }
    return $items
}

# ---------------------------------------------------------------- classification

function Set-Classification($Item, $Source, $Rules, [string]$GlobalRelevance) {
    $text = [string]$Item['title'] + ' ' + [string]$Item['summary'] + ' ' + [string]$Item['section']
    $defaultCat = [string](Get-Prop $Source 'category' 'admin')
    $classify = [bool](Get-Prop $Source 'classify' $false)
    $lock = [bool](Get-Prop $Source 'lockCategory' $false)
    $important = [bool](Get-Prop $Source 'important' $false)
    $cat = $null
    $topics = @()
    $tags = @($Item['tags'])
    foreach ($r in $Rules) {
        $pattern = [string](Get-Prop $r 'pattern' '')
        if (-not $pattern) { continue }
        if ($text -notmatch $pattern) { continue }
        $tag = [string](Get-Prop $r 'tag' '')
        if ($tag -and ($tags -notcontains $tag)) { $tags += $tag }
        if (Get-Prop $r 'important' $false) { $important = $true }
        $rc = [string](Get-Prop $r 'category' '')
        if (-not $rc) { continue }
        $strong = [bool](Get-Prop $r 'strong' $false)
        if (-not $cat -and -not $lock -and ($classify -or $strong)) { $cat = $rc }
        if ($topics -notcontains $rc) { $topics += $rc }
    }
    if (-not $cat) { $cat = $defaultCat }
    $Item['category'] = $cat
    $Item['topics'] = @($topics | Where-Object { $_ -ne $cat })
    $Item['tags'] = @($tags | Where-Object { $_ })
    $Item['important'] = $important

    $pattern = Get-Prop $Source 'relevance' $null
    if (-not $pattern -and ([string](Get-Prop $Source 'filter' '')) -eq 'relevance') { $pattern = $GlobalRelevance }
    $relevant = $true
    if ($pattern) {
        $relevant = [bool]($text -match $pattern)
        $lp = Get-Prop $Source 'linkRelevance' $null
        if (-not $relevant -and $lp -and ([string]$Item['link'] -match $lp)) { $relevant = $true }
        if (-not $relevant -and $Item.Contains('relevantHint') -and $Item['relevantHint']) { $relevant = $true }
    }
    $Item['relevant'] = $relevant
    if ($Item.Contains('relevantHint')) { $Item.Remove('relevantHint') }
}

# ---------------------------------------------------------------- main

if (-not (Test-Path $ConfigPath)) { Write-Error "sources.json not found: $ConfigPath"; exit 1 }
$cfg = Read-JsonFile $ConfigPath
$msg = Get-Prop $cfg 'messages' $null
$rules = @(Get-Prop $cfg 'rules' @())
$globalRelevance = [string](Get-Prop $cfg 'relevance' '')
if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir | Out-Null }

$now = Get-Date
$nowIso = $now.ToString('yyyy-MM-ddTHH:mm:sszzz', $Inv)
Write-Host ("{0}  ({1})" -f [string](Get-Prop $msg 'start' 'Start'), $nowIso)

# previous data (history)
$existing = @{}
$initialRun = $true
if (Test-Path $ItemsJson) {
    try {
        $old = Read-JsonFile $ItemsJson
        foreach ($o in @(Get-Prop $old 'items' @())) {
            $h = ConvertTo-Hashtable $o
            if ($h['id']) { $existing[[string]$h['id']] = $h }
        }
        if ($existing.Count -gt 0) { $initialRun = $false }
    } catch { Write-Warning ('previous items.json could not be read: ' + $_.Exception.Message) }
}

$statusList = @()
$fetchSources = @($cfg.sources | Where-Object { $_.type -ne 'link' })
$idx = 0
foreach ($src in $fetchSources) {
    $idx++
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Write-Host ("[{0}/{1}] {2} ... " -f $idx, $fetchSources.Count, $src.name) -NoNewline
    $st = [ordered]@{ key = $src.key; ok = $false; count = 0; added = 0; error = $null; ms = 0; fetchedAt = $nowIso }
    try {
        $text = Invoke-Fetch $src.url
        $parsed = $null
        switch ($src.type) {
            'rss'        { $parsed = Read-FeedItems $src $text }
            'mhlw-page'  { $parsed = Read-PageLinks $src $text $src.url }
            'nichiyaku'  { $parsed = Read-NichiyakuNews $src $text $src.url }
            'hiyari'     { $parsed = Read-HiyariNews $src $text $src.url }
            'ssk'        { $parsed = Read-SskUpdates $src $text $src.url }
            'chuikyo'    { $parsed = Read-ChuikyoList $src $text $src.url }
            'hourei-new' { $parsed = Read-HoureiNew $src $text $src.url }
            default      { throw ('unknown source type: ' + $src.type) }
        }
        $parsed = @($parsed)
        $added = 0
        foreach ($it in $parsed) {
            Set-Classification $it $src $rules $globalRelevance
            # public site: news feeds keep headline + link only (no excerpt)
            if ($Public -and (Get-Prop $src 'publicNoSummary' $false)) { $it['summary'] = '' }
            $id = [string]$it['id']
            if ($existing.ContainsKey($id)) {
                $cur = $existing[$id]
                if ([string]$cur['source'] -ne [string]$it['source']) { continue }
                foreach ($k in @('title', 'summary', 'date', 'dateTime', 'section', 'label', 'tags', 'category', 'topics', 'important', 'relevant', 'link')) { $cur[$k] = $it[$k] }
            } else {
                $it['firstSeen'] = $nowIso
                $it['initial'] = [bool]($initialRun -and -not $it['date'])
                $existing[$id] = $it
                $added++
            }
        }
        if (Get-Prop $src 'keepLatestOnly' $false) {
            $mine = @($existing.Values | Where-Object { [string]$_['source'] -eq [string]$src.key })
            if ($mine.Count -gt 1) {
                $sorted = @($mine | Sort-Object -Property @{ Expression = { [string]$_['date'] }; Descending = $true }, @{ Expression = { [string]$_['firstSeen'] }; Descending = $true })
                $keepId = [string]$sorted[0]['id']
                foreach ($m in $mine) { if ([string]$m['id'] -ne $keepId) { $existing.Remove([string]$m['id']) } }
            }
        }
        $st.ok = $true; $st.count = $parsed.Count; $st.added = $added
        Write-Host ("OK {0} items ({1} new)" -f $parsed.Count, $added) -ForegroundColor Green
    } catch {
        $st.error = $_.Exception.Message
        Write-Host ("NG " + $st.error) -ForegroundColor Yellow
    }
    $st.ms = [int]$sw.ElapsedMilliseconds
    $statusList += $st
}

# prune + sort
$cutoff = $now.AddDays(-$KeepDays).ToString('yyyy-MM-dd', $Inv)
$all = @()
foreach ($it in $existing.Values) {
    $eff = ''
    if ($it['date']) { $eff = [string]$it['date'] }
    elseif ($it['firstSeen']) { $eff = ([string]$it['firstSeen']).Substring(0, 10) }
    if ($eff -and $eff -lt $cutoff) { continue }
    $all += $it
}
$all = @($all | Sort-Object -Property @{ Expression = { if ($_['dateTime']) { [string]$_['dateTime'] } elseif ($_['date']) { [string]$_['date'] + 'T12:00:00' } else { '0000' } }; Descending = $true }, @{ Expression = { [string]$_['firstSeen'] }; Descending = $true })

# output
$srcMeta = @()
foreach ($s in $cfg.sources) {
    $m = [ordered]@{
        key = $s.key; name = $s.name; short = [string](Get-Prop $s 'short' $s.name); group = [string](Get-Prop $s 'group' '')
        type = $s.type; url = [string](Get-Prop $s 'url' ''); home = [string](Get-Prop $s 'home' (Get-Prop $s 'url' ''))
        desc = [string](Get-Prop $s 'desc' ''); note = [string](Get-Prop $s 'note' ''); category = [string](Get-Prop $s 'category' '')
        status = $null
    }
    $stt = $statusList | Where-Object { $_.key -eq $s.key } | Select-Object -First 1
    if ($stt) { $m.status = $stt }
    $srcMeta += $m
}
$out = [ordered]@{
    generatedAt = $nowIso
    public = [bool]$Public
    siteTitle = [string](Get-Prop $cfg 'siteTitle' '')
    categories = @($cfg.categories)
    sources = @($srcMeta)
    items = @($all)
}
$json = ConvertTo-Json -InputObject $out -Depth 8 -Compress
Write-TextFile $ItemsJson $json
Write-TextFile $ItemsJs ('window.YAKKYOKU_DATA = ' + $json + ';')

$okCount = @($statusList | Where-Object { $_.ok }).Count
Write-Host ''
Write-Host ("{0}: {1}/{2} sources OK, {3} items -> {4}" -f [string](Get-Prop $msg 'done' 'Done'), $okCount, $statusList.Count, $all.Count, $ItemsJs)
foreach ($s in $statusList) { if (-not $s.ok) { Write-Host ("  NG {0}: {1}" -f $s.key, $s.error) -ForegroundColor Yellow } }

if ($Open) { Start-Process $IndexHtml }
if ($okCount -eq 0) { exit 1 } else { exit 0 }
