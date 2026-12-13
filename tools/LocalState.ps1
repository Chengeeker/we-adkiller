# Shared local preferences and recovery helpers.
function Read-LocalJson([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
    catch { Write-Warning "本机记录无法读取，将重新选择并校验: $Path"; return $null }
}

function Write-LocalJson([string]$Path, $Value) {
    [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        $Value | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $temp -Encoding UTF8
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($temp, $Path) }
    }
    finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp } }
}

function Get-InstalledRoots {
    foreach ($key in @('HKCU:\Software\Tencent\Weixin', 'HKCU:\Software\Tencent\WeChat',
        'HKLM:\Software\Tencent\Weixin', 'HKLM:\Software\WOW6432Node\Tencent\Weixin')) {
        $entry = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($entry -and $entry.InstallPath -and (Test-Path -LiteralPath $entry.InstallPath -PathType Container)) {
            [string]$entry.InstallPath
        }
    }
}

function Get-SuggestedDll([string]$LastPath) {
    $roots = @()
    $fileName = 'Weixin.dll'
    if ($LastPath) {
        $fileName = [System.IO.Path]::GetFileName($LastPath)
        $directory = Split-Path -Parent $LastPath
        $version = $null
        if ([version]::TryParse((Split-Path -Leaf $directory), [ref]$version)) {
            $roots += Split-Path -Parent $directory
        } else { $roots += $directory }
    }
    $roots += @(Get-InstalledRoots)
    foreach ($root in ($roots | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $versions = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object {
            $v = $null
            [version]::TryParse($_.Name, [ref]$v) -and (Test-Path -LiteralPath (Join-Path $_.FullName $fileName))
        } | Sort-Object { [version]$_.Name } -Descending)
        if ($versions.Count) { return Join-Path $versions[0].FullName $fileName }
        if (Test-Path -LiteralPath (Join-Path $root $fileName)) { return Join-Path $root $fileName }
    }
    return $LastPath
}

function Select-LocalFile([string]$Title, [string]$Filter, [string]$SuggestedPath) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = $Title
        $dialog.Filter = $Filter
        $dialog.RestoreDirectory = $true
        if ($SuggestedPath) {
            $directory = Split-Path -Parent $SuggestedPath
            while ($directory -and -not (Test-Path -LiteralPath $directory -PathType Container)) {
                $directory = Split-Path -Parent $directory
            }
            if ($directory) { $dialog.InitialDirectory = $directory }
            if (Test-Path -LiteralPath $SuggestedPath -PathType Leaf) { $dialog.FileName = $SuggestedPath }
        }
        if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { throw '操作已取消。' }
        return $dialog.FileName
    }
    finally { $dialog.Dispose() }
}

function Resolve-LocalDll([string]$RequestedPath, $State, [string]$LocalDirectory, [switch]$Deploy) {
    $preferencePath = Join-Path $LocalDirectory 'selection.json'
    $preference = Read-LocalJson $preferencePath
    $last = if ($preference) { [string]$preference.DllPath } elseif ($State) { [string]$State.DllPath } else { '' }
    $candidate = $RequestedPath
    if (-not $candidate) {
        $candidate = if ($State) { [string]$State.DllPath } else { $last }
        $suggestion = Get-SuggestedDll $last
        if (-not $candidate -or -not (Test-Path -LiteralPath $candidate) -or
            ($Deploy -and $suggestion -and $suggestion -ine $candidate)) {
            $candidate = Select-LocalFile '选择目标版本 DLL（请核对版本）' '动态库 (*.dll)|*.dll' $suggestion
        }
    }
    $resolved = (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path
    if ([System.IO.Path]::GetExtension($resolved) -ine '.dll') { throw '所选文件不是 DLL。' }
    Write-LocalJson $preferencePath @{ DllPath = $resolved }
    Write-Host "目标文件: $resolved"
    Write-Host "文件版本: $((Get-Item -LiteralPath $resolved).VersionInfo.FileVersion)"
    return $resolved
}

function Get-BoundState($State, [string]$Path, $Profile) {
    if ($State -and ([string]$State.DllPath -ieq $Path) -and
        ([string]$State.OriginalHash -eq $Profile.OriginalHash)) { return $State }
    return $null
}

function New-LocalBackupPath([string]$LocalDirectory, [string]$Kind) {
    return Join-Path $LocalDirectory ("backups\{0}-{1}\target.dll.{2}" -f
        (Get-Date -Format 'yyyyMMdd-HHmmss'), [guid]::NewGuid().ToString('N'), $Kind)
}

function Find-OriginalBackup([string]$ProjectRoot, $Profile, [string]$TargetPath) {
    $length = if ($TargetPath) { (Get-Item -LiteralPath $TargetPath -ErrorAction Stop).Length }
    foreach ($root in @((Join-Path $ProjectRoot '.local\backups'), (Join-Path $ProjectRoot 'backups'))) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($file in (Get-ChildItem -LiteralPath $root -Filter '*.original' -File -Recurse | Sort-Object LastWriteTime -Descending)) {
            if ($null -ne $length -and $file.Length -ne $length) { continue }
            if (Test-OriginalBackup $file.FullName $Profile '') { return $file.FullName }
        }
    }
    return $null
}

function New-RecoveredBackup([string]$Source, $Profile, [string]$LocalDirectory) {
    $backup = New-LocalBackupPath $LocalDirectory 'original'
    Copy-VerifiedBackup $Source $backup $Profile.CurrentHash
    foreach ($offset in $Profile.AllPatchOffsets) { Write-BytesAt $backup $offset $script:OriginalPatchBytes }
    if (-not (Test-OriginalBackup $backup $Profile $Profile.OriginalHash)) { throw '重建备份校验失败。' }
    return $backup
}
