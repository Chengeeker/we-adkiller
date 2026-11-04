param([string]$PackagePath)
$ErrorActionPreference = 'Stop'
Add-Type -Path (Join-Path $PSScriptRoot '..\tools\SubscriptionResource.cs')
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
function Make-Package([string]$Html) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Html)
    $output = New-Object IO.MemoryStream
    $gzip = New-Object IO.Compression.GZipStream $output, ([IO.Compression.CompressionMode]::Compress), $true
    $gzip.Write($bytes, 0, $bytes.Length)
    $gzip.Dispose()
    $compressed = $output.ToArray()
    $output.Dispose()
    $stream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter $stream
    $writer.Write([uint32]5)
    $writer.Write([uint32]1)
    $writer.Write([uint16]2)
    $writer.Write([uint16]0)
    $writer.Write([uint16]3)
    $writer.Write([uint32]30)
    $writer.Write([uint16]44165)
    $writer.Write([uint32]34)
    $writer.Write([uint16]0)
    $writer.Write([uint32](34 + $compressed.Length))
    $writer.Write([byte[]]@(1,2,3,4))
    $writer.Write($compressed)
    $result = $stream.ToArray()
    $writer.Dispose()
    $stream.Dispose()
    return ,$result
}
$html = '<html><head></head><body><!-- "data-title":"广告"; 4===e.msg_view_type; horizon-msg-card-wrap js_msg_card_item --><article>normal content</article></body></html>'
$original = Make-Package $html
$patched = [AdFilter.SubscriptionResource]::Patch($original)
Assert ([AdFilter.SubscriptionResource]::IsPatchOf($original, $patched)) 'only intended HTML resource changed'
$after = [AdFilter.SubscriptionResource]::Decode([AdFilter.SubscriptionResource]::Read($patched,44165))
Assert ($after -ceq $html.Replace('</head>',[AdFilter.SubscriptionResource]::Style + '</head>')) 'all original HTML and scripts preserved'
Assert ([AdFilter.SubscriptionResource]::Style.Contains('[data-viewtype="4"][data-title="广告"]')) 'selector requires both ad markers and card classes'
Assert (([BitConverter]::ToString([AdFilter.SubscriptionResource]::Read($patched,3))) -eq '01-02-03-04') 'unrelated resource bytes preserved'
Reject { [AdFilter.SubscriptionResource]::Patch($patched) } 'duplicate injection refused'
Reject { [AdFilter.SubscriptionResource]::Patch((Make-Package '<html><head></head><body>ordinary page</body></html>')) } 'unrecognized page refused'
Reject { [AdFilter.SubscriptionResource]::Patch((Make-Package ($html.Replace('</head>','</head></head>')))) } 'ambiguous injection point refused'
$broken = [byte[]]$original.Clone()
$broken[0] = 0
Reject { [AdFilter.SubscriptionResource]::Read($broken,44165) } 'invalid package format refused'
$broken = [byte[]]$original.Clone()
[Array]::Copy([BitConverter]::GetBytes([uint32]1),0,$broken,20,4)
Reject { [AdFilter.SubscriptionResource]::Read($broken,44165) } 'overlapping resource index refused'
$changed = [byte[]]$patched.Clone()
$changed[30] = 99
Assert (-not [AdFilter.SubscriptionResource]::IsPatchOf($original,$changed)) 'restore rejects unrelated package changes'
Reject { [AdFilter.SubscriptionResource]::Read($original,999) } 'missing resource refused'
if ($PackagePath) {
    $real = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $PackagePath).Path)
    $result = [AdFilter.SubscriptionResource]::Patch($real)
    Assert ([AdFilter.SubscriptionResource]::IsPatchOf($real,$result)) 'installed package transforms and restores exactly in memory'
    $project = Split-Path -Parent $PSScriptRoot
    $harness = Join-Path $project ('.local\subscription-test-' + [guid]::NewGuid().ToString('N'))
    $scripts = Join-Path $harness 'tools'
    [void][IO.Directory]::CreateDirectory($scripts)
    foreach ($name in @('PatchSubscription.ps1','PatchProfile.ps1','LocalState.ps1','SubscriptionResource.cs')) {
        Copy-Item -LiteralPath (Join-Path $project "tools\$name") -Destination $scripts
    }
    $target = Join-Path $harness 'extracted\runtime\wmpf_resources.pak'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    [IO.File]::WriteAllBytes($target, $real)
    [IO.File]::SetAttributes($target, ([IO.File]::GetAttributes($target) -bor [IO.FileAttributes]::ReadOnly))
    $runner = Join-Path $scripts 'PatchSubscription.ps1'
    # Only the isolated copy sees a simulated stopped-client process list.
    & {
        function Get-Process { }
        & $runner -Mode Apply -PackagePath $target | Out-Null
        & $runner -Mode Apply -PackagePath $target | Out-Null
        & $runner -Mode Restore -PackagePath $target | Out-Null
    }
    . (Join-Path $scripts 'PatchProfile.ps1')
    Assert ((Get-Sha256 $target) -eq (Get-Sha256 $PackagePath)) 'Apply, repeated Apply, and Restore script round trip'
    Assert (([IO.File]::GetAttributes($target) -band [IO.FileAttributes]::ReadOnly) -ne 0) 'read-only attribute preserved across deployment and restore'
    $state = Get-Content (Join-Path $harness '.local\subscription\state.json') -Raw | ConvertFrom-Json
    Assert ((Get-Sha256 $state.BackupPath) -eq (Get-Sha256 $PackagePath)) 'complete original backup retained'
    [IO.File]::WriteAllText((Join-Path $harness 'extracted\file_component.xml'), '<file_component signature="test"><file>runtime\wmpf_resources.pak</file></file_component>')
    Reject { & $runner -Mode Apply -PackagePath $target } 'signed component package deployment blocked'
    Assert ((Get-Sha256 $target) -eq (Get-Sha256 $PackagePath)) 'blocked deployment preserves original resource'
}
Write-Host "ALL PASSED: $script:checks checks; no installed files written."
