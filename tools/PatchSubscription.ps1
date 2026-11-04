[CmdletBinding()]
param(
    [ValidateSet('Plan','Status','Apply','Restore')][string]$Mode = 'Plan',
    [string]$PackagePath,
    [string]$BackupPath
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PatchProfile.ps1')
. (Join-Path $PSScriptRoot 'LocalState.ps1')
if (-not ('AdFilter.SubscriptionResource' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'SubscriptionResource.cs')
}
$knownHash = 'F4B8AF35AE21740E6B0E70FE440764684E1F97B930B4D6D5B5460EC7D2C4730A'
$local = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\.local\subscription'))
$statePath = Join-Path $local 'state.json'
$state = Read-LocalJson $statePath
$temp = $null
$lock = $null
function Assert-SubscriptionStopped {
    if (@(Get-Process -Name Weixin,WeChat,WeChatAppEx -ErrorAction SilentlyContinue).Count) {
        throw '请先从托盘完全退出客户端，等待所有相关进程结束，再运行公众号模块。'
    }
}
function Test-ProtectedSubscriptionPackage([string]$Path) {
    $manifest = Join-Path (Split-Path -Parent (Split-Path -Parent $Path)) 'file_component.xml'
    if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { return $false }
    $settings = New-Object Xml.XmlReaderSettings
    $settings.DtdProcessing = [Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [Xml.XmlReader]::Create($manifest, $settings)
    try {
        $document = New-Object Xml.XmlDocument
        $document.XmlResolver = $null
        $document.Load($reader)
        $component = $document.DocumentElement
        return ($component.HasAttribute('signature') -and @($component.SelectNodes('file') | Where-Object {
            $_.InnerText -ieq 'runtime\wmpf_resources.pak'
        }).Count -gt 0)
    }
    finally { $reader.Dispose() }
}
try {
    if (-not $PackagePath) {
        if ($Mode -eq 'Restore' -and $state) { $PackagePath = [string]$state.PackagePath }
        else {
            $root = Join-Path $env:APPDATA 'Tencent\xwechat\xplugin\plugins\RadiumWMPF'
            $versions = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object {
                $_.Name -match '^\d+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'extracted\runtime\wmpf_resources.pak'))
            } | Sort-Object { [int64]$_.Name } -Descending)
            if (-not $versions.Count) { throw '未找到运行时资源，请使用 -PackagePath 指定文件。' }
            $PackagePath = Join-Path $versions[0].FullName 'extracted\runtime\wmpf_resources.pak'
        }
    }
    $PackagePath = (Resolve-Path -LiteralPath $PackagePath).Path
    $protected = Test-ProtectedSubscriptionPackage $PackagePath
    if ($Mode -eq 'Apply' -and $protected) {
        throw '该资源受带签名的组件清单保护，现场测试已确认启动后会恢复原版。此部署路线不可用，已停止；不会修改完整性检查。'
    }
    if ($Mode -in @('Apply','Restore')) {
        Assert-SubscriptionStopped
        $lock = New-Object IO.FileStream ($PackagePath + '.adfilter.lock'), ([IO.FileMode]::OpenOrCreate),
            ([IO.FileAccess]::ReadWrite), ([IO.FileShare]::None), 4096, ([IO.FileOptions]::DeleteOnClose)
    }
    $hash = Get-Sha256 $PackagePath
    if ($Mode -eq 'Status') {
        $status = if ($hash -eq $knownHash) {
            if ($state -and [string]$state.PackagePath -ieq $PackagePath -and $state.PatchedHash) { 'RevertedToOriginal' } else { 'Original' }
        } elseif ($state -and [string]$state.PackagePath -ieq $PackagePath -and $hash -eq $state.PatchedHash) { 'PatchedOnDisk' } else { 'Unknown' }
        Write-Output "State: $status"
        Write-Output "ProtectedByComponentManifest: $protected"
        Write-Output '磁盘状态不代表页面已经生效。'
        return
    }
    $data = [IO.File]::ReadAllBytes($PackagePath)
    if ($Mode -eq 'Restore') {
        if (-not $BackupPath -and $state -and [string]$state.PackagePath -ieq $PackagePath) { $BackupPath = [string]$state.BackupPath }
        if (-not $BackupPath -or (Get-Sha256 $BackupPath) -ne $knownHash) { throw '需要此版本经过校验的完整原版资源备份。' }
        if ($hash -eq $knownHash) { Write-Host '资源已经是原版。'; return }
        $original = [IO.File]::ReadAllBytes($BackupPath)
        if (-not [AdFilter.SubscriptionResource]::IsPatchOf($original, $data)) { throw '资源还有其他变化，拒绝覆盖。' }
        Copy-VerifiedBackup $PackagePath ($BackupPath + '.before-restore-' + [guid]::NewGuid().ToString('N')) $hash
        $temp = $PackagePath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        Copy-VerifiedBackup $BackupPath $temp $knownHash
        Assert-SubscriptionStopped
        Publish-VerifiedFile $temp $PackagePath $hash $knownHash
        Write-Host '公众号列表实验模块已恢复原版。'
        return
    }
    if ($hash -ne $knownHash) {
        if ($state -and [string]$state.PackagePath -ieq $PackagePath -and $hash -eq [string]$state.PatchedHash -and
            (Get-Sha256 ([string]$state.BackupPath)) -eq $knownHash -and
            [AdFilter.SubscriptionResource]::IsPatchOf([IO.File]::ReadAllBytes([string]$state.BackupPath), $data)) {
            Write-Host '公众号列表实验模块已经部署。'; return
        }
        throw '资源包版本不在已验证范围（当前仅验证运行时 26073）；拒绝修改。'
    }
    $patched = [AdFilter.SubscriptionResource]::Patch($data)
    if (-not [AdFilter.SubscriptionResource]::IsPatchOf($data, $patched)) { throw '资源往返检查失败。' }
    if ($Mode -eq 'Plan') {
        if ($protected) {
            Write-Warning 'RESOURCE_FOUND_BUT_PROTECTED: 已找到列表资源，但启动后修改会被恢复。此路线不能作为有效过滤方案。'
            return
        }
        Write-Host 'PLAN_OK: 公众号列表资源已定位；仅新增精确广告卡片隐藏样式，其他资源逐字节一致。尚未验证客户端效果。'
        return
    }
    if (-not $BackupPath) { $BackupPath = Join-Path $local ('backups\' + [guid]::NewGuid().ToString('N') + '\resources.pak.original') }
    Copy-VerifiedBackup $PackagePath $BackupPath $knownHash
    $temp = $PackagePath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    [IO.File]::WriteAllBytes($temp, $patched)
    $afterHash = Get-Sha256 $temp
    Write-LocalJson $statePath @{ PackagePath=$PackagePath; BackupPath=$BackupPath; OriginalHash=$knownHash; PatchedHash=$afterHash }
    Assert-SubscriptionStopped
    Publish-VerifiedFile $temp $PackagePath $hash $afterHash
    Write-Host "公众号列表实验模块已部署。原版备份: $BackupPath"
    Write-Host '请重新启动客户端验证；若页面异常，退出后运行 RestoreSubscriptions.cmd。'
}
finally {
    try { if ($temp -and (Test-Path -LiteralPath $temp)) { Remove-Item -LiteralPath $temp } }
    finally { if ($lock) { $lock.Dispose() } }
}
