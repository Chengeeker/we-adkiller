# Shared patch profile detection. This file is dot-sourced by the command scripts.

$script:KnownOriginalHash = '8F7406A8A465E851EE10EAECCCB572D0E5B4E00D480C770938C714C396097B74'
$script:KnownPrimaryPatchedHash = 'E83A63EB167F77BC2A3EDF8F5E0E7669DDFA0603240F0740F04BB27BD48E7789'
$script:KnownExtendedPatchedHash = '0DD1EAC8610D2A9CF8A14E1F892A806E38A6F008731F056C33AA8147F527E2CC'
$script:OriginalPatchBytes = [byte[]](0x85, 0xF6, 0x0F, 0x95, 0xC0)
$script:PatchedPatchBytes = [byte[]](0x31, 0xC0, 0x90, 0x90, 0x90)
$script:KnownPrimaryPatchOffsets = [int64[]](0x5619AEA, 0x561A41A)
$script:KnownPagePatchOffset = [int64]0x3C079DA
$script:KnownAllPatchOffsets = [int64[]]($script:KnownPrimaryPatchOffsets + $script:KnownPagePatchOffset)

function Get-Sha256([string]$Path) {
    $stream = [System.IO.File]::OpenRead($Path)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha256.ComputeHash($stream))).Replace('-', '').ToUpperInvariant()
    }
    finally {
        $sha256.Dispose()
        $stream.Dispose()
    }
}

function Test-BytesEqual([byte[]]$Left, [byte[]]$Right) {
    if ($null -eq $Left -or $null -eq $Right -or $Left.Length -ne $Right.Length) {
        return $false
    }
    for ($i = 0; $i -lt $Left.Length; $i++) {
        if ($Left[$i] -ne $Right[$i]) {
            return $false
        }
    }
    return $true
}

function Read-BytesAt([string]$Path, [int64]$Offset, [int]$Length = 5) {
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $result = New-Object byte[] $Length
        $read = $stream.Read($result, 0, $result.Length)
        if ($read -ne $result.Length) {
            throw "无法读取文件偏移 0x$('{0:X}' -f $Offset)。"
        }
        return $result
    }
    finally {
        $stream.Dispose()
    }
}

function Write-BytesAt([string]$Path, [int64]$Offset, [byte[]]$Bytes) {
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::Read)
    try {
        [void]$stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
        $stream.Write($Bytes, 0, $Bytes.Length)
        $stream.Flush()
    }
    finally {
        $stream.Dispose()
    }
}

function Convert-ToHex([byte[]]$Bytes) {
    return ($Bytes | ForEach-Object { '{0:X2}' -f $_ }) -join ' '
}

function Get-NormalizedHash([string]$Path, [int64[]]$Offsets) {
    $data = [System.IO.File]::ReadAllBytes($Path)
    foreach ($offset in $Offsets) {
        if ($offset -lt 0 -or $offset + 5 -gt $data.LongLength) { throw '补丁偏移超出文件范围。' }
        [Array]::Copy($script:OriginalPatchBytes, 0, $data, $offset, 5)
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($data))).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Copy-VerifiedBackup([string]$Source, [string]$Destination, [string]$Hash) {
    $Destination = [System.IO.Path]::GetFullPath($Destination)
    [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Destination))
    # Never overwrite an existing rollback copy.
    [System.IO.File]::Copy($Source, $Destination, $false)
    if ((Get-Sha256 $Destination) -ne $Hash) { throw "备份校验失败: $Destination" }
}

function Publish-VerifiedFile([string]$Temporary, [string]$Target, [string]$BeforeHash, [string]$AfterHash) {
    if ((Get-Sha256 $Temporary) -ne $AfterHash -or (Get-Sha256 $Target) -ne $BeforeHash) {
        throw '文件在操作期间发生变化，拒绝替换。'
    }
    # Same-volume replacement; unsupported filesystems fail without an in-place write fallback.
    $attributes = [System.IO.File]::GetAttributes($Target)
    try {
        [System.IO.File]::SetAttributes($Temporary, ([System.IO.File]::GetAttributes($Temporary) -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        if ($attributes -band [System.IO.FileAttributes]::ReadOnly) {
            [System.IO.File]::SetAttributes($Target, ($attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
        }
        [System.IO.File]::Replace($Temporary, $Target, [NullString]::Value)
    }
    finally {
        if ([System.IO.File]::Exists($Target)) { [System.IO.File]::SetAttributes($Target, $attributes) }
    }
    if ((Get-Sha256 $Target) -ne $AfterHash) { throw '替换后校验失败，请使用保留的备份恢复。' }
}

function Get-X64Sections([byte[]]$Data) {
    if ($Data.Length -lt 0x100 -or $Data[0] -ne 0x4d -or $Data[1] -ne 0x5a) { throw '不是有效 PE 文件。' }
    $pe = [int][BitConverter]::ToUInt32($Data, 0x3c)
    if ($pe -gt $Data.Length - 24 -or [BitConverter]::ToUInt32($Data, $pe) -ne 0x4550 -or
        [BitConverter]::ToUInt16($Data, $pe + 4) -ne 0x8664) { throw '仅支持结构有效的 x64 PE 文件。' }
    $count = [BitConverter]::ToUInt16($Data, $pe + 6)
    $table = $pe + 24 + [BitConverter]::ToUInt16($Data, $pe + 20)
    if ($count -lt 1 -or $table -gt $Data.Length - $count * 40) { throw 'PE 节表越界。' }
    for ($i = 0; $i -lt $count; $i++) {
        $q = $table + $i * 40
        $raw = [int][BitConverter]::ToUInt32($Data, $q + 20)
        $size = [int][BitConverter]::ToUInt32($Data, $q + 16)
        if ($raw -gt $Data.Length - $size) { throw 'PE 节超出文件范围。' }
        [pscustomobject]@{
            Name = [Text.Encoding]::ASCII.GetString($Data, $q, 8).TrimEnd([char]0)
            Rva = [long][BitConverter]::ToUInt32($Data, $q + 12)
            Raw = $raw
            End = $raw + $size
        }
    }
}

function Find-SemanticOffsets([byte[]]$Data, [string[]]$Keys) {
    $sections = @(Get-X64Sections $Data)
    $text = @($sections | Where-Object Name -CEQ '.text')
    $pdata = @($sections | Where-Object Name -CEQ '.pdata')
    if ($text.Count -ne 1 -or $pdata.Count -ne 1) { throw '缺少唯一的 x64 代码节或异常函数表。' }
    $text = $text[0]
    $pdata = $pdata[0]

    # Latin-1 is a reversible byte-to-char mapping. Ordinal searches run inside
    # .NET, with bounded chunks and enough overlap for a key crossing a boundary.
    $encoding = [Text.Encoding]::GetEncoding(28591)
    $markers = @('TimelineAdBaseCardCell', 'SnsAdComponentBase')
    $terms = $markers + $Keys + @($encoding.GetString($script:OriginalPatchBytes), $encoding.GetString($script:PatchedPatchBytes))
    $overlap = ($terms | ForEach-Object { $_.Length } | Measure-Object -Maximum).Maximum - 1
    $found = @{}
    $references = @{}
    $candidates = [Collections.Generic.List[int]]::new()
    $chunk = 32768
    for ($start = 0; $start -lt $Data.Length; $start += $chunk) {
        $length = [Math]::Min([int]($chunk + $overlap), $Data.Length - $start)
        $block = $encoding.GetString($Data, $start, $length)
        foreach ($term in $terms) {
            $p = -1
            while (($p = $block.IndexOf($term, $p + 1, [StringComparison]::Ordinal)) -ge 0 -and $p -lt $chunk) {
                $raw = $start + $p
                $end = $raw + $term.Length
                if ($term -cin $markers) { $found[$term] = $true; break }
                if ($term -cnotin $Keys) {
                    if ($raw -ge $text.Raw -and $end -le $text.End) { $candidates.Add($raw) }
                    continue
                }
                # A longer identifier such as ..._supported_freshness is a different key.
                if (($raw -gt 0 -and [char]$Data[$raw - 1] -cmatch '[a-zA-Z0-9_]') -or
                    ($end -lt $Data.Length -and [char]$Data[$end] -cmatch '[a-zA-Z0-9_]')) { continue }
                foreach ($section in $sections) {
                    if ($raw -ge $section.Raw -and $end -le $section.End) {
                        $references[($section.Rva + $raw - $section.Raw)] = $term
                        $found[$term] = $true
                        break
                    }
                }
            }
        }
    }
    foreach ($term in ($markers + $Keys)) {
        if (-not $found[$term]) { throw "缺少自适应语义锚点: $term" }
    }

    # IMAGE_RUNTIME_FUNCTION_ENTRY records are sorted by begin RVA. Look up
    # the function for each decision instead of walking all code for every key.
    $offsets = @{}
    $delta = $text.Rva - $text.Raw
    $entries = [int][Math]::Floor(($pdata.End - $pdata.Raw) / 12)
    $rip = [regex]'(?=(?:\x0f\x10|[\x48\x4c][\x8b\x8d])[\x05\x0d\x15\x1d\x25\x2d\x35\x3d])'
    foreach ($offset in $candidates) {
        $lo = 0
        $hi = $entries
        while ($lo -lt $hi) {
            $mid = ($lo + $hi) -shr 1
            $q = $pdata.Raw + 12 * $mid
            $begin = [BitConverter]::ToUInt32($Data, $q)
            $finish = [BitConverter]::ToUInt32($Data, $q + 4)
            if ($begin -eq 0 -or $offset + $delta -lt $begin) { $hi = $mid; continue }
            if ($offset + $delta -ge $finish) { $lo = $mid + 1; continue }
            $first = $begin - $delta
            $last = $finish - $delta
            if ($first -lt $text.Raw -or $last -gt $text.End -or $offset + 5 -gt $last) { break }
            $body = $encoding.GetString($Data, $first, $last - $first)
            foreach ($instruction in $rip.Matches($body)) {
                $pos = $first + $instruction.Index
                if ($pos + 7 -gt $last) { continue }
                $target = [long]($pos + $delta + 7 + [BitConverter]::ToInt32($Data, $pos + 3))
                $key = $references[$target]
                if (-not $key) { continue }
                if ($offsets.ContainsKey($key) -and $offsets[$key] -ne $offset) {
                    throw "语义锚点 '$key' 定位到多个补丁点，拒绝修改。"
                }
                $offsets[$key] = $offset
            }
            break
        }
    }
    foreach ($key in $Keys) {
        if (-not $offsets.ContainsKey($key)) { throw "语义锚点 '$key' 未定位到补丁点，拒绝修改。" }
        $offsets[$key]
    }
}

function Get-PatchState([byte[]]$PrimaryA, [byte[]]$PrimaryB, [byte[]]$Page) {
    $primaryAState = if (Test-BytesEqual $PrimaryA $script:OriginalPatchBytes) { 'Original' } elseif (Test-BytesEqual $PrimaryA $script:PatchedPatchBytes) { 'Patched' } else { 'Unknown' }
    $primaryBState = if (Test-BytesEqual $PrimaryB $script:OriginalPatchBytes) { 'Original' } elseif (Test-BytesEqual $PrimaryB $script:PatchedPatchBytes) { 'Patched' } else { 'Unknown' }
    $pageState = if (Test-BytesEqual $Page $script:OriginalPatchBytes) { 'Original' } elseif (Test-BytesEqual $Page $script:PatchedPatchBytes) { 'Patched' } else { 'Unknown' }

    if ($primaryAState -eq 'Unknown' -or $primaryBState -eq 'Unknown' -or $pageState -eq 'Unknown') {
        throw '检测到无法识别的补丁字节状态。'
    }
    if ($primaryAState -ne $primaryBState) {
        throw '两处主补丁状态不一致，拒绝继续。'
    }
    if ($primaryAState -eq 'Original' -and $pageState -eq 'Original') { return 'Original' }
    if ($primaryAState -eq 'Patched' -and $pageState -eq 'Original') { return 'PrimaryPatched' }
    if ($primaryAState -eq 'Patched' -and $pageState -eq 'Patched') { return 'ExtendedPatched' }
    throw '检测到不支持的混合补丁状态。'
}

function New-PatchProfile(
    [string]$Name,
    [string]$CurrentHash,
    [int64[]]$PrimaryOffsets,
    [int64]$PageOffset,
    [string]$CurrentState,
    [string]$Confidence,
    [string]$OriginalHash
) {
    return [pscustomobject]@{
        Name = $Name
        CurrentHash = $CurrentHash
        OriginalHash = $OriginalHash
        PrimaryPatchOffsets = [int64[]]$PrimaryOffsets
        PagePatchOffset = [int64]$PageOffset
        AllPatchOffsets = [int64[]]($PrimaryOffsets + $PageOffset)
        CurrentState = $CurrentState
        Confidence = $Confidence
    }
}

function Get-AdaptiveProfile([string]$Path, [string]$CurrentHash, [string]$ExpectedOriginalHash) {
    $data = [System.IO.File]::ReadAllBytes($Path)
    $keys = @('clicfg_unified_pc_sns_ad_supported', 'clicfg_unified_pc_sns_ad_card_ad_supported',
        'clicfg_unified_pc_ad_vangogh_page_supported')
    $locations = @(Find-SemanticOffsets $data $keys)
    $primaryOffsets = [int64[]]$locations[0..1]
    $pageOffset = [int64]$locations[2]
    if (@($primaryOffsets + $pageOffset | Sort-Object -Unique).Count -ne 3) { throw '语义锚点映射到重复补丁点，拒绝修改。' }
    $state = Get-PatchState (Read-BytesAt $Path $primaryOffsets[0]) (Read-BytesAt $Path $primaryOffsets[1]) (Read-BytesAt $Path $pageOffset)
    $originalHash = if ($state -eq 'Original') { $CurrentHash } else { Get-NormalizedHash $Path ([int64[]]($primaryOffsets + $pageOffset)) }
    return New-PatchProfile 'Adaptive-semantic' $CurrentHash $primaryOffsets $pageOffset $state '3 semantic anchors + unique x64 function patch points' $originalHash
}

function Get-PatchProfile([string]$Path, [string]$ExpectedOriginalHash) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "找不到 DLL: $Path"
    }
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    $currentHash = Get-Sha256 $resolved

    if ($currentHash -eq $script:KnownOriginalHash) {
        return New-PatchProfile 'Known-4.1.13.65' $currentHash $script:KnownPrimaryPatchOffsets $script:KnownPagePatchOffset 'Original' 'exact SHA-256' $currentHash
    }
    if ($currentHash -eq $script:KnownPrimaryPatchedHash) {
        return New-PatchProfile 'Known-4.1.13.65' $currentHash $script:KnownPrimaryPatchOffsets $script:KnownPagePatchOffset 'PrimaryPatched' 'exact SHA-256' $script:KnownOriginalHash
    }
    if ($currentHash -eq $script:KnownExtendedPatchedHash) {
        return New-PatchProfile 'Known-4.1.13.65' $currentHash $script:KnownPrimaryPatchOffsets $script:KnownPagePatchOffset 'ExtendedPatched' 'exact SHA-256' $script:KnownOriginalHash
    }

    return Get-AdaptiveProfile $resolved $currentHash $ExpectedOriginalHash
}

function Test-ProfileOffsetsEqual($Left, $Right) {
    if ($Left.PagePatchOffset -ne $Right.PagePatchOffset -or $Left.PrimaryPatchOffsets.Count -ne $Right.PrimaryPatchOffsets.Count) {
        return $false
    }
    for ($i = 0; $i -lt $Left.PrimaryPatchOffsets.Count; $i++) {
        if ($Left.PrimaryPatchOffsets[$i] -ne $Right.PrimaryPatchOffsets[$i]) {
            return $false
        }
    }
    return $true
}

function Test-OriginalBackup([string]$BackupPath, $TargetProfile, [string]$ExpectedOriginalHash) {
    if ([string]::IsNullOrWhiteSpace($BackupPath) -or
        -not (Test-Path -LiteralPath $BackupPath -PathType Leaf)) {
        return $false
    }
    try {
        # A backup must be byte-identical to the normalized original. Reject other
        # versions before running the more expensive semantic checks.
        if ($ExpectedOriginalHash -and $ExpectedOriginalHash -ne $TargetProfile.OriginalHash) { return $false }
        if ((Get-Sha256 $BackupPath) -ne $TargetProfile.OriginalHash) { return $false }
        $backupProfile = Get-PatchProfile $BackupPath $ExpectedOriginalHash
        return ($backupProfile.CurrentState -eq 'Original' -and
            $backupProfile.CurrentHash -eq $TargetProfile.OriginalHash -and
            (Test-ProfileOffsetsEqual $backupProfile $TargetProfile))
    }
    catch {
        return $false
    }
}
