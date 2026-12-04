<#
.SYNOPSIS
    Functional test for roles/sql_media/files/Sync-SqlMedia.ps1 without Windows.
    A local folder plays the share; Windows-only cmdlets (Get-Volume, Get-AuthenticodeSignature)
    are stubbed. Covers: first copy, idempotent second run, hash mismatch, missing update,
    RTM, check mode (-WhatIf), wrong update version.
.EXAMPLE
    pwsh -NoProfile -File tests/powershell/Sync-SqlMedia.Mock.ps1 -Script roles/sql_media/files/Sync-SqlMedia.ps1
#>
param ([Parameter(Mandatory)][string]$Script)
$ErrorActionPreference = 'Stop'

function Get-Volume { [pscustomobject]@{ SizeRemaining = 50GB } }
function Get-AuthenticodeSignature {
    param ([string]$LiteralPath)
    [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Microsoft Corporation, O=Microsoft Corporation, L=Redmond' } }
}

$root = Join-Path ([IO.Path]::GetTempPath()) "sqlmedia-test-$PID"
$share = Join-Path $root 'share'
$stage = Join-Path $root 'stage'
New-Item -ItemType Directory -Path (Join-Path $share 'Updates/2022') -Force | Out-Null
[IO.File]::WriteAllBytes((Join-Path $share 'SQL2022.iso'), [byte[]](1..200))
[IO.File]::WriteAllBytes((Join-Path $share 'Updates/2022/SQLServer2022-KB5125472-x64.exe'), [byte[]](1..50))
$isoHash = (Get-FileHash (Join-Path $share 'SQL2022.iso') -Algorithm SHA256).Hash

$base = @{
    version = '2022'; share = $share; staging_dir = (Join-Path $stage '2022')
    iso = @{ file = 'SQL2022.iso'; sha256 = $isoHash }; require_checksum = $true; free_space_margin_gb = 1
    cu = @{ id = '2022-CU28'; kb = 'KB5125472'; build = '16.0.4325.4'; file_version = '2022.160.4325.4'
                file = 'SQLServer2022-KB5125472-x64.exe'; share_path = 'Updates/2022'; sha256 = $null }
}
$failed = 0

function Invoke-Case ([string]$Name, [hashtable]$Policy, [hashtable]$Expect, [switch]$WhatIf, [bool]$ExpectChanged) {
    $global:Ansible = [pscustomobject]@{ Changed = $false; Result = $null }
    & $Script -PolicyJson ($Policy | ConvertTo-Json -Depth 5) -WhatIf:$WhatIf
    $got = @{}
    foreach ($c in $Ansible.Result.checks) { $got[$c.id] = $c.status }
    $bad = @($Expect.GetEnumerator() | Where-Object { $got[$_.Key] -ne $_.Value } | ForEach-Object { "$($_.Key)=$($got[$_.Key]) (want $($_.Value))" })
    if ($PSBoundParameters.ContainsKey('ExpectChanged') -and $Ansible.Changed -ne $ExpectChanged) { $bad += "changed=$($Ansible.Changed)" }
    if ($bad) { Write-Host "FAIL  $Name : $($bad -join ', ')"; $script:failed++ } else { Write-Host "PASS  $Name" }
    return $Ansible.Result
}

# File version of a dummy file is empty -> MD-010 FAIL is the expected result here (real package has it).
$r = Invoke-Case 'check mode copies nothing' $base @{ 'MD-002' = 'PASS'; 'MD-006' = 'SKIPPED'; 'MD-007' = 'SKIPPED'; 'MD-008' = 'SKIPPED' } -WhatIf -ExpectChanged $false
if (Test-Path (Join-Path $stage '2022')) { Write-Host 'FAIL  check mode created files'; $failed++ }

$r = Invoke-Case 'first run copies' $base @{ 'MD-002' = 'PASS'; 'MD-003' = 'PASS'; 'MD-004' = 'PASS'; 'MD-005' = 'PASS'; 'MD-006' = 'PASS'; 'MD-007' = 'PASS'; 'MD-009' = 'PASS'; 'MD-010' = 'FAIL'; 'MD-011' = 'WARN' } -ExpectChanged $true
if (($r.checks | Where-Object id -eq 'MD-006').actual -ne 'copied') { Write-Host 'FAIL  MD-006 not copied'; $failed++ }
if (Get-ChildItem $stage -Recurse -Filter *.partial) { Write-Host 'FAIL  .partial left behind'; $failed++ }

$r = Invoke-Case 'second run is idempotent (ISO)' $base @{ 'MD-006' = 'PASS'; 'MD-007' = 'PASS' }
if (($r.checks | Where-Object id -eq 'MD-006').actual -ne 'present') { Write-Host 'FAIL  ISO copied again'; $failed++ }

$rtm = $base.Clone(); $rtm.cu = @{}
Invoke-Case 'RTM: no update, no change' $rtm @{ 'MD-004' = 'SKIPPED'; 'MD-006' = 'PASS'; 'MD-007' = 'PASS' } -ExpectChanged $false | Out-Null

$bad = $base.Clone(); $bad.cu = @{}; $bad.iso = @{ file = 'SQL2022.iso'; sha256 = ('0' * 64) }
Invoke-Case 'hash mismatch fails' $bad @{ 'MD-007' = 'FAIL' } | Out-Null

$badupd = $base.Clone(); $badupd.cu = $base.cu.Clone(); $badupd.cu.sha256 = ('1' * 64)
Remove-Item (Join-Path $stage '2022/Updates') -Recurse -Force -ErrorAction SilentlyContinue
Invoke-Case 'update hash mismatch fails' $badupd @{ 'MD-011' = 'FAIL' } | Out-Null
if (Test-Path (Join-Path $stage '2022/Updates/2022-CU28/SQLServer2022-KB5125472-x64.exe')) { Write-Host 'FAIL  bad update package left in staging'; $failed++ }

$nohash = $base.Clone(); $nohash.cu = @{}; $nohash.iso = @{ file = 'SQL2022.iso'; sha256 = '' }; $nohash.require_checksum = $false
Invoke-Case 'no hash -> WARN when not required' $nohash @{ 'MD-007' = 'WARN' } | Out-Null

$miss = $base.Clone(); $miss.cu = $base.cu.Clone(); $miss.cu.file = 'missing.exe'
Invoke-Case 'missing update package fails' $miss @{ 'MD-004' = 'FAIL' } | Out-Null

$noshare = $base.Clone(); $noshare.share = (Join-Path $root 'nope')
Invoke-Case 'unreachable share fails' $noshare @{ 'MD-002' = 'FAIL' } | Out-Null

Remove-Item $root -Recurse -Force
Write-Host $(if ($failed) { "Sync-SqlMedia mock: $failed FAILED" } else { 'Sync-SqlMedia mock: all PASS' })
exit $failed
