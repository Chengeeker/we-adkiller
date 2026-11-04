[CmdletBinding()]
param(
    [ValidateSet('Plan', 'Deploy', 'Apply', 'ExtendPage', 'RestorePrevious', 'Restore')]
    [string]$Mode = 'Plan',
    [Parameter(Mandatory = $true)]
    [string]$DllPath,
    [string]$BackupPath,
    [string]$ExpectedOriginalHash
)

$ErrorActionPreference = 'Stop'

$profileScript = Join-Path $PSScriptRoot 'PatchProfile.ps1'
if (-not (Test-Path -LiteralPath $profileScript -PathType Leaf)) {
    throw "找不到定位模块: $profileScript"
}
. $profileScript

function Get-TargetRoot([string]$Path) {
    $versionDirectory = [System.IO.Path]::GetDirectoryName($Path)
    if ([string]::IsNullOrWhiteSpace($versionDirectory)) {
        throw "无法从 DLL 路径确定安装目录: $Path"
    }
    $root = [System.IO.Path]::GetDirectoryName($versionDirectory)
    if ([string]::IsNullOrWhiteSpace($root)) {
        throw "无法从 DLL 路径确定安装根目录: $Path"
    }
    return $root
}

function Get-TargetProcesses([string]$Path) {
    $targetRoot = Get-TargetRoot $Path
    $normalizedRoot = [System.IO.Path]::GetFullPath($targetRoot).TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
    $matches = @()

    foreach ($process in @(Get-Process -ErrorAction SilentlyContinue)) {
        try {
            $module = $process.MainModule
            $executablePath = if ($null -eq $module) { '' } else { $module.FileName }
            if (-not [string]::IsNullOrEmpty($executablePath) -and
                $executablePath.StartsWith($normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                $matches += $process
            }
        }
        catch {
            # Some system processes deny module inspection.
        }
    }
    return $matches
}

function Assert-TargetStopped([string]$Path) {
    $running = @(Get-TargetProcesses $Path)
    if ($running.Count -gt 0) {
        $ids = ($running | ForEach-Object { $_.Id }) -join ', '
        throw "目标客户端仍在运行（PID: $ids）。请先正常退出。"
    }
}


if (-not (Test-Path -LiteralPath $DllPath -PathType Leaf)) { throw "找不到 DLL: $DllPath" }
$DllPath = (Resolve-Path -LiteralPath $DllPath).Path
$lock = $null
$temp = $null
try {
    if ($Mode -ne 'Plan') {
        Assert-TargetStopped $DllPath
        $lock = New-Object System.IO.FileStream ($DllPath + '.adfilter.lock'),
            ([System.IO.FileMode]::OpenOrCreate), ([System.IO.FileAccess]::ReadWrite),
            ([System.IO.FileShare]::None), 4096, ([System.IO.FileOptions]::DeleteOnClose)
    }
    $currentHash = Get-Sha256 $DllPath
    if ($Mode -eq 'Restore' -or $Mode -eq 'RestorePrevious') {
        if (-not $BackupPath) { throw '恢复必须提供 -BackupPath。' }
        $BackupPath = (Resolve-Path -LiteralPath $BackupPath).Path
        $backupProfile = Get-PatchProfile $BackupPath ''
        $desired = if ($Mode -eq 'Restore') { 'Original' } else { 'PrimaryPatched' }
        if ($backupProfile.CurrentState -ne $desired) { throw '备份字节状态不符合恢复模式。' }
        if ($ExpectedOriginalHash -and $backupProfile.OriginalHash -ne $ExpectedOriginalHash) {
            throw '备份与记录的原版哈希不符。'
        }
        # A damaged target need not be recognizable: only the known patch bytes may differ.
        if ((Get-NormalizedHash $DllPath $backupProfile.AllPatchOffsets) -ne $backupProfile.OriginalHash) {
            throw '目标与备份在补丁位置之外也有差异，拒绝跨版本或损坏文件恢复。'
        }
        $rollback = $BackupPath + '.before-restore-' + [guid]::NewGuid().ToString('N')
        Copy-VerifiedBackup $DllPath $rollback $currentHash
        Write-Output "ROLLBACK: $rollback"
        $temp = $DllPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        Copy-VerifiedBackup $BackupPath $temp $backupProfile.CurrentHash
        Assert-TargetStopped $DllPath
        Publish-VerifiedFile $temp $DllPath $currentHash $backupProfile.CurrentHash
        Write-Output "RESTORED: $($backupProfile.CurrentHash)"
        return
    }

    $profile = Get-PatchProfile $DllPath ''
    if ($profile.CurrentHash -ne $currentHash) { throw '文件在检查期间发生变化。' }
    Write-Output "DLL: $DllPath"
    Write-Output "Profile: $($profile.Name)"
    Write-Output "Confidence: $($profile.Confidence)"
    Write-Output "State: $($profile.CurrentState)"
    Write-Output ("Patch offsets: " + (($profile.AllPatchOffsets | ForEach-Object { '0x{0:X}' -f $_ }) -join ', '))
    if ($Mode -eq 'Plan') {
        if ($profile.CurrentState -ne 'Original') { throw 'Plan 需要未补丁状态。' }
        Write-Output 'PLAN_OK: 结构定位通过；未修改文件，尚不代表过滤效果已验证。'
        return
    }
    switch ($Mode) {
        'Apply' {
            if ($profile.CurrentState -ne 'Original') { throw 'Apply 需要未补丁状态。' }
            $offsets = $profile.PrimaryPatchOffsets
            $desired = 'PrimaryPatched'
        }
        'ExtendPage' {
            if ($profile.CurrentState -ne 'PrimaryPatched') { throw 'ExtendPage 需要主补丁状态。' }
            $offsets = @($profile.PagePatchOffset)
            $desired = 'ExtendedPatched'
        }
        'Deploy' {
            if ($profile.CurrentState -notin @('Original', 'PrimaryPatched')) { throw '当前状态不可部署。' }
            $offsets = $profile.AllPatchOffsets
            $desired = 'ExtendedPatched'
        }
    }
    if (-not $BackupPath) {
        $kind = if ($profile.CurrentState -eq 'Original') { 'original' } else { 'previous' }
        $BackupPath = Join-Path $PSScriptRoot ("..\backups\" + [guid]::NewGuid().ToString('N') + "\target.dll." + $kind)
    }
    Copy-VerifiedBackup $DllPath $BackupPath $currentHash
    Write-Output "BACKUP: $BackupPath"
    $temp = $DllPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    Copy-VerifiedBackup $DllPath $temp $currentHash
    foreach ($offset in $offsets) { Write-BytesAt $temp $offset $script:PatchedPatchBytes }
    $after = Get-PatchProfile $temp ''
    if ($after.CurrentState -ne $desired -or $after.OriginalHash -ne $profile.OriginalHash -or
        -not (Test-ProfileOffsetsEqual $profile $after)) { throw '临时副本验证失败，目标文件未替换。' }
    Assert-TargetStopped $DllPath
    Publish-VerifiedFile $temp $DllPath $currentHash $after.CurrentHash
    Write-Output "APPLIED: $($after.CurrentHash)"
}
finally {
    try { if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp } }
    finally { if ($lock) { $lock.Dispose() } }
}
