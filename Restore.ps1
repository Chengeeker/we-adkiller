[CmdletBinding()]
param([string]$DllPath, [string]$BackupPath)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools\PatchProfile.ps1')
. (Join-Path $PSScriptRoot 'tools\LocalState.ps1')
$localDirectory = Join-Path $PSScriptRoot '.local'
$statePath = Join-Path $localDirectory 'state.json'
try {
    $state = Read-LocalJson $statePath
    $target = Resolve-LocalDll $DllPath $state $localDirectory
    $profile = $null
    try { $profile = Get-PatchProfile $target '' } catch { Write-Warning '当前状态无法识别，将仅尝试通过完整备份校验恢复。' }
    if ($profile -and $profile.CurrentState -eq 'Original') { Write-Host '当前已经是未补丁状态。'; return }
    if (-not $BackupPath) {
        if ($profile) {
            $BackupPath = Find-OriginalBackup $PSScriptRoot $profile
            if (-not $BackupPath) { $BackupPath = New-RecoveredBackup $target $profile $localDirectory }
        } elseif ($state -and [string]$state.DllPath -ieq $target -and $state.OriginalBackupPath -and
            (Test-Path -LiteralPath ([string]$state.OriginalBackupPath) -PathType Leaf)) {
            $BackupPath = [string]$state.OriginalBackupPath
        } else {
            $BackupPath = Select-LocalFile '选择本次部署前的原版备份' '原版备份 (*.original)|*.original' (Join-Path $localDirectory 'backups\target.dll.original')
        }
    }
    & (Join-Path $PSScriptRoot 'tools\PatchAds.ps1') -Mode Restore -DllPath $target -BackupPath $BackupPath
    Write-LocalJson $statePath @{
        SchemaVersion = 2; DllPath = $target; OriginalHash = (Get-Sha256 $target)
        OriginalBackupPath = $BackupPath; LastAction = 'restored'
    }
    Write-Host '已恢复，替换前文件也已保留在备份旁，可用于回退。'
}
catch { Write-Error $_; exit 1 }
