$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
. (Join-Path $project 'tools\PatchProfile.ps1')
. (Join-Path $project 'tools\LocalState.ps1')
$testRoot = Join-Path $project ('.local\regression-' + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($testRoot)
$patch = Join-Path $project 'tools\PatchAds.ps1'
$script:checks = 0
function Assert($Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:checks++
    Write-Host "PASS: $Message"
}
function Reject([scriptblock]$Action, [string]$Message) {
    $failed = $false
    try { & $Action | Out-Null } catch { $failed = $true }
    Assert $failed $Message
}
function New-Fixture([string]$Path, [int]$Count) {
    $data = New-Object byte[] 65536
    $offsets = @(256, 1024, 4096, 4880, 5664, 6448, 7248, 8032, 8816, 16384, 20480, 24576)
    $signature = New-AdaptiveSignature $script:OriginalPatchBytes
    for ($i = 0; $i -lt $Count; $i++) {
        $offset = $offsets[$i]
        for ($j = 0; $j -lt $signature.Length; $j++) {
            $data[$offset - 32 + $j] = [byte][Math]::Max(0, $signature[$j])
        }
        [Array]::Copy([BitConverter]::GetBytes([int](30000 - $offset)), 0, $data, $offset - 4, 4)
    }
    $anchors = 'clicfg_unified_pc_sns_ad_supported clicfg_unified_pc_sns_ad_card_ad_supported clicfg_unified_pc_ad_vangogh_page_supported TimelineAdBaseCardCell SnsAdComponentBase'
    $bytes = [Text.Encoding]::ASCII.GetBytes($anchors)
    [Array]::Copy($bytes, 0, $data, 32000, $bytes.Length)
    [void][System.IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [System.IO.File]::WriteAllBytes($Path, $data)
}

foreach ($count in @(10,11)) {
    $target = Join-Path $testRoot "$count\1.0.0.0\target.dll"
    New-Fixture $target $count
    $original = Get-Sha256 $target
    $backup = Join-Path $testRoot "$count\target.dll.original"
    & $patch -Mode Plan -DllPath $target | Out-Null
    Assert ((Get-Sha256 $target) -eq $original) "$count candidates: Plan is read-only"
    & $patch -Mode Apply -DllPath $target -BackupPath $backup | Out-Null
    $previous = Join-Path $testRoot "$count\target.dll.previous"
    & $patch -Mode ExtendPage -DllPath $target -BackupPath $previous | Out-Null
    Assert ((Get-PatchProfile $target '').CurrentState -eq 'ExtendedPatched') "$count candidates: Apply + ExtendPage"
    & $patch -Mode RestorePrevious -DllPath $target -BackupPath $previous | Out-Null
    Assert ((Get-PatchProfile $target '').CurrentState -eq 'PrimaryPatched') 'RestorePrevious'
    & $patch -Mode Restore -DllPath $target -BackupPath $backup | Out-Null
    Assert ((Get-Sha256 $target) -eq $original) 'exact round trip'
    & $patch -Mode Deploy -DllPath $target -BackupPath ($backup + '.deploy') | Out-Null
    $profile = Get-PatchProfile $target ''
    Assert ($profile.OriginalHash -eq $original) 'normalized identity'
    $wrong = $backup + '.wrong'
    [System.IO.File]::Copy($backup, $wrong)
    Write-BytesAt $wrong 40000 ([byte[]]@(1))
    Assert (-not (Test-OriginalBackup $wrong $profile '')) 'same offsets do not authenticate wrong backup'
    $before = Get-Sha256 $target
    Reject { & $patch -Mode Restore -DllPath $target -BackupPath $wrong } 'wrong backup refused'
    Assert ((Get-Sha256 $target) -eq $before) 'rejected restore preserves target'
    Write-BytesAt $target $profile.PrimaryPatchOffsets[0] ([byte[]]@(49,246,15,149,192))
    Reject { Get-PatchProfile $target '' } 'torn patch is not deployable'
    & $patch -Mode Restore -DllPath $target -BackupPath $backup | Out-Null
    Assert ((Get-Sha256 $target) -eq $original) 'torn patch restored using authenticated backup'
    Reject { & $patch -Mode Apply -DllPath $target -BackupPath $backup } 'existing backup never overwritten'
    Assert ((Get-Sha256 $target) -eq $original) 'backup collision preserves target'
    $temp = $target + '.test-temp'
    [System.IO.File]::Copy($target, $temp)
    Reject { Publish-VerifiedFile $temp $target 'wrong hash' $original } 'changed target refused before replacement'
    Assert ((Get-Sha256 $target) -eq $original) 'failed publication preserves target'
    $held = [System.IO.File]::Open($target, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try { Reject { Publish-VerifiedFile $temp $target $original $original } 'locked target refuses replacement' }
    finally { $held.Dispose() }
    Assert ((Get-Sha256 $target) -eq $original) 'locked replacement preserves target'
    $held = [System.IO.File]::Open($target + '.adfilter.lock', [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try { Reject { & $patch -Mode Deploy -DllPath $target -BackupPath ($backup + '.parallel') } 'concurrent tool operation refused' }
    finally { $held.Dispose() }
    Write-BytesAt $target 40001 ([byte[]]@(2))
    Reject { & $patch -Mode Restore -DllPath $target -BackupPath $backup } 'damage outside patch cannot be restored by guess'
}
$unsupported = Join-Path $testRoot 'unsupported\1.0.0.0\target.dll'
New-Fixture $unsupported 12
Reject { Get-PatchProfile $unsupported '' } '12 candidates still refused'

# Isolate registry/UI discovery so no actual dialog or installed DLL is used.
function Get-InstalledRoots { return @() }
$install = Join-Path $testRoot 'install'
$old = Join-Path $install '4.1.9.0\target.dll'
$new = Join-Path $install '4.1.10.0\target.dll'
New-Fixture $old 10
New-Fixture $new 11
Assert ((Get-SuggestedDll $old) -eq $new) 'version ordering is numeric'
function Select-LocalFile($Title, $Filter, $SuggestedPath) { $script:suggested = $SuggestedPath; return $SuggestedPath }
$local = Join-Path $testRoot 'preferences'
$state = [pscustomobject]@{ DllPath = $old; OriginalHash = 'old'; OriginalBackupPath = 'old' }
$selected = Resolve-LocalDll '' $state $local -Deploy
Assert ($selected -eq $new -and $script:suggested -eq $new) 'upgrade asks with new directory preselected'
Assert ((Read-LocalJson (Join-Path $local 'selection.json')).DllPath -eq $new) 'selection remembered before deployment'
Assert ($null -eq (Get-BoundState $state $new (Get-PatchProfile $new ''))) 'cross-version state discarded'
Assert ((Resolve-LocalDll '' $state $local) -eq $old) 'restore keeps original deployment target'

# Exercise user-facing entrypoints in a sandbox project copy.
$harness = Join-Path $testRoot 'project'
[void][System.IO.Directory]::CreateDirectory((Join-Path $harness 'tools'))
foreach ($file in @('Deploy.ps1','Restore.ps1')) { Copy-Item -LiteralPath (Join-Path $project $file) -Destination $harness }
foreach ($file in @('PatchAds.ps1','PatchProfile.ps1','LocalState.ps1')) { Copy-Item -LiteralPath (Join-Path $project "tools\$file") -Destination (Join-Path $harness 'tools') }
& (Join-Path $harness 'Deploy.ps1') -DllPath $new | Out-Null
$saved = Read-LocalJson (Join-Path $harness '.local\state.json')
Assert ((Get-Sha256 $saved.OriginalBackupPath) -eq $saved.OriginalHash) 'deploy saves verified backup'
& (Join-Path $harness 'Deploy.ps1') -DllPath $new | Out-Null
& (Join-Path $harness 'Restore.ps1') -DllPath $new | Out-Null
Assert ((Get-Sha256 $new) -eq $saved.OriginalHash) 'one-click entrypoints round trip and repeat deployment'
& (Join-Path $harness 'Deploy.ps1') -DllPath $new | Out-Null
$p = Get-PatchProfile $new ''
Write-BytesAt $new $p.PrimaryPatchOffsets[0] ([byte[]]@(49,246,15,149,192))
& (Join-Path $harness 'Restore.ps1') -DllPath $new | Out-Null
Assert ((Get-Sha256 $new) -eq $saved.OriginalHash) 'restore entrypoint handles torn patch using recorded backup'
& (Join-Path $harness 'Deploy.ps1') -DllPath $new | Out-Null
Remove-Item -LiteralPath (Join-Path $harness '.local\state.json')
& (Join-Path $harness 'Restore.ps1') -DllPath $new | Out-Null
Assert ((Get-Sha256 $new) -eq $saved.OriginalHash) 'restore works after state loss'
$badState = Join-Path $testRoot 'bad-state.json'
[System.IO.File]::WriteAllText($badState, '{broken')
Assert ($null -eq (Read-LocalJson $badState)) 'corrupted state falls back safely'
Write-Host "ALL PASSED: $script:checks checks. Fixtures retained at $testRoot"
