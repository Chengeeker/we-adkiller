[CmdletBinding()]
param([string]$DllPath)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools\PatchProfile.ps1')
. (Join-Path $PSScriptRoot 'tools\LocalState.ps1')
$localDirectory = Join-Path $PSScriptRoot '.local'
$statePath = Join-Path $localDirectory 'state.json'
try {
    $state = Read-LocalJson $statePath
    $target = Resolve-LocalDll $DllPath $state $localDirectory -Deploy
    Write-Host '[1/3] 正在校验 DLL 并定位广告配置…'
    $profile = Get-PatchProfile $target ''
    $state = Get-BoundState $state $target $profile
    Write-Host '[2/3] 正在核对本版本的原版备份…'
    $backup = if ($state) { [string]$state.OriginalBackupPath } else { '' }
    if (-not (Test-OriginalBackup $backup $profile '')) { $backup = Find-OriginalBackup $PSScriptRoot $profile $target }
    if (-not $backup) { $backup = New-RecoveredBackup $target $profile $localDirectory }
    Write-Host "原版备份: $backup"
    $record = @{
        SchemaVersion = 2; DllPath = $target; OriginalHash = $profile.OriginalHash
        OriginalBackupPath = $backup; PatchProfile = $profile.Name; LastAction = 'prepared'
    }
    # Persist verified rollback information before installation writes.
    Write-LocalJson $statePath $record
    Write-LocalJson (Join-Path (Split-Path -Parent $backup) 'state.json') $record
    if ($profile.CurrentState -eq 'Original' -or $profile.CurrentState -eq 'PrimaryPatched') {
        Write-Host '[3/3] 正在准备并校验临时副本，校验通过后才会替换 DLL…'
        $previous = New-LocalBackupPath $localDirectory 'previous'
        & (Join-Path $PSScriptRoot 'tools\PatchAds.ps1') -Mode Deploy -DllPath $target -BackupPath $previous
        $record.PreviousBackupPath = $previous
    } elseif ($profile.CurrentState -eq 'ExtendedPatched') {
        Write-Host '[3/3] 当前版本已部署，未重复替换 DLL。'
    } else { throw '请先恢复原版再部署。' }
    $record.LastAction = 'deployed'
    Write-LocalJson $statePath $record
    Write-Host '部署完成。结构校验通过，实际过滤效果请在客户端中验证。'
}
catch { [Console]::Error.WriteLine("部署失败。$($_.Exception.Message)"); exit 1 }
