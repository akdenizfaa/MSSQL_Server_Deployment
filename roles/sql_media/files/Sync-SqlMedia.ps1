#Requires -Version 5.1
<#
.SYNOPSIS
    Copies SQL Server media (ISO + optional update package) from the media share to local
    staging on the target and verifies it. Called by ansible.windows.win_powershell.
.DESCRIPTION
    Checks MD-002 .. MD-011 (see docs/checks.md). One call, so the share is mapped once.

    Share access (decision D-1): an explicit read-only account. The credential arrives as
    -MediaCredential (win_powershell sensitive_parameters -> PSCredential, never logged) and
    is used for a session-scoped PSDrive only; nothing is persisted on the target.
    Without -MediaCredential the WinRM session identity is used (works only with delegation).

    Idempotent: a staged file whose size matches the source and whose hash is valid is not
    copied again. Copies go to "<name>.partial" and are renamed only after verification, so
    an interrupted copy never looks complete.

    Check mode: ShouldProcess is false -> nothing is copied, checks that need the local
    file are SKIPPED with "would copy".
.PARAMETER PolicyJson
    {
      "version": "2022", "share": "\\\\srv\\SQLSetup$",
      "staging_dir": "C:\\SQLMedia\\2022",
      "iso": { "file": "...iso", "sha256": "" },
      "require_checksum": false,
      "cu": {} (RTM; CU or CU+GDR package) | { "id": "2022-CU28", "kb": "...", "build": "...", "file_version": "...",
                         "file": "...exe", "share_path": "Updates\\2022", "sha256": null },
      "free_space_margin_gb": 2
    }
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)][string]$PolicyJson,
    [pscredential]$MediaCredential
)

$ErrorActionPreference = 'Stop'
$policy = $PolicyJson | ConvertFrom-Json
$checks = [System.Collections.Generic.List[object]]::new()
$facts = [ordered]@{}
$state = @{ changed = $false }   # mutated inside functions (scope-safe)
$cmdlet = $PSCmdlet
$driveName = 'SQLMEDIA'

function Add-Check {
    param ([string]$Id, [string]$Name, [string]$Status, [string]$Expected, [string]$Actual, [string]$Message = '')
    $checks.Add([ordered]@{ id = $Id; name = $Name; status = $Status; expected = $Expected; actual = $Actual; message = $Message })
}

function Format-Size ([long]$Bytes) { '{0:N2} GB' -f ($Bytes / 1GB) }

# Compare a version string against the catalog build / file version.
function Test-VersionMatch ([string]$Actual, [string[]]$Expected) {
    $a = $null
    if (-not [version]::TryParse(($Actual -replace '[^\d\.].*$', ''), [ref]$a)) { return $false }
    foreach ($e in $Expected) {
        $v = $null
        if ($e -and [version]::TryParse($e, [ref]$v) -and $a -eq $v) { return $true }
    }
    return $false
}

# Copy one file into staging unless an identical copy is already there.
# Returns @{ path; action = present|copied|would_copy; hash }
function Sync-MediaFile {
    param ([System.IO.FileInfo]$Source, [string]$DestinationDir, [string]$ExpectedSha256)

    $dest = Join-Path $DestinationDir $Source.Name
    if (Test-Path -LiteralPath $dest) {
        $local = Get-Item -LiteralPath $dest
        if ($local.Length -eq $Source.Length) {
            $hash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
            if (-not $ExpectedSha256 -or $hash -eq $ExpectedSha256.ToUpperInvariant()) {
                return @{ path = $dest; action = 'present'; hash = $hash }
            }
        }
    }
    if (-not $cmdlet.ShouldProcess($dest, "Copy $($Source.Name) ($(Format-Size $Source.Length))")) {
        return @{ path = $dest; action = 'would_copy'; hash = '' }
    }
    New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    $partial = "$dest.partial"
    Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
    Copy-Item -LiteralPath $Source.FullName -Destination $partial -Force
    $hash = (Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash
    Move-Item -LiteralPath $partial -Destination $dest -Force
    $state.changed = $true
    return @{ path = $dest; action = 'copied'; hash = $hash }
}

try {
    # ---- MD-002: share access -------------------------------------------------------
    $identity = if ($MediaCredential) { $MediaCredential.UserName } else { "session ($env:USERDOMAIN\$env:USERNAME)" }
    try {
        Get-PSDrive -Name $driveName -ErrorAction SilentlyContinue | Remove-PSDrive -Force -WhatIf:$false
        # Read-only mapping is needed in check mode too -> explicitly not subject to -WhatIf
        $driveArgs = @{ Name = $driveName; PSProvider = 'FileSystem'; Root = $policy.share; Scope = 'Script'; WhatIf = $false }
        if ($MediaCredential) { $driveArgs.Credential = $MediaCredential }
        $null = New-PSDrive @driveArgs
        $null = Get-ChildItem -LiteralPath "${driveName}:\" -ErrorAction Stop | Select-Object -First 1
        Add-Check 'MD-002' 'Media share access' 'PASS' 'readable' "$($policy.share) as $identity"
    }
    catch {
        $msg = $_.Exception.Message
        $hint = if ($msg -match '1219|multiple connections') {
            'Bu sunucuda paylaşıma başka bir kimlikle açık bağlantı var (net use). Aynı sunucuya tek kimlikle bağlanılabilir.'
        } elseif ($MediaCredential) {
            'Medya hesabı adı/şifresi, paylaşım (Share) ve NTFS okuma yetkisi, hedeften 445/TCP erişimi kontrol edin.'
        } else {
            'Medya hesabı verilmedi ve oturum kimliği paylaşıma erişemiyor (double-hop). AAP "SQL Media Share" credential ekleyin.'
        }
        Add-Check 'MD-002' 'Media share access' 'FAIL' 'readable' ($msg -replace '\s+', ' ') $hint
        return
    }

    # ---- MD-003 / MD-004: source files ----------------------------------------------
    $isoSrc = Get-Item -LiteralPath (Join-Path "${driveName}:\" $policy.iso.file) -ErrorAction SilentlyContinue
    if ($isoSrc) {
        Add-Check 'MD-003' 'Source ISO present' 'PASS' $policy.iso.file (Format-Size $isoSrc.Length)
    } else {
        Add-Check 'MD-003' 'Source ISO present' 'FAIL' $policy.iso.file 'missing' "Paylaşımda yok: $(Join-Path $policy.share $policy.iso.file)"
    }

    $upd = if ($policy.cu -and $policy.cu.id) { $policy.cu } else { $null }   # {} = RTM
    $updSrc = $null
    if ($null -eq $upd) {
        Add-Check 'MD-004' 'Source update package present' 'SKIPPED' 'RTM (no update)' '-' ''
    } else {
        $rel = Join-Path $upd.share_path $upd.file
        $updSrc = Get-Item -LiteralPath (Join-Path "${driveName}:\" $rel) -ErrorAction SilentlyContinue
        if ($updSrc) {
            Add-Check 'MD-004' 'Source update package present' 'PASS' "$($upd.id) $($upd.kb)" "$rel ($(Format-Size $updSrc.Length))"
        } else {
            Add-Check 'MD-004' 'Source update package present' 'FAIL' "$($upd.id) $($upd.kb)" 'missing' "Paylaşımda yok: $(Join-Path $policy.share $rel)"
        }
    }
    if (-not $isoSrc -or ($upd -and -not $updSrc)) { return }

    # ---- MD-005: staging free space ---------------------------------------------------
    $isoDir = $policy.staging_dir
    $updDir = if ($upd) { Join-Path (Join-Path $policy.staging_dir 'Updates') $upd.id } else { '' }
    $need = 0L
    foreach ($pair in @(@($isoSrc, $isoDir), @($updSrc, $updDir))) {
        if (-not $pair[0]) { continue }
        $existing = Join-Path $pair[1] $pair[0].Name
        if (-not ((Test-Path -LiteralPath $existing) -and (Get-Item -LiteralPath $existing).Length -eq $pair[0].Length)) {
            $need += $pair[0].Length
        }
    }
    $root = [System.IO.Path]::GetPathRoot($policy.staging_dir)
    $vol = Get-Volume -DriveLetter $root.Substring(0, 1)
    $required = $need + [long]$policy.free_space_margin_gb * 1GB
    $status = if ($vol.SizeRemaining -ge $required) { 'PASS' } else { 'FAIL' }
    Add-Check 'MD-005' "Staging free space ($($root.TrimEnd('\')))" $status ">= $(Format-Size $required)" (Format-Size $vol.SizeRemaining) `
        $(if ($status -eq 'FAIL') { 'Staging diskinde yer yok. sql_media_staging_root ile başka bir disk seçilebilir.' } else { '' })
    if ($status -eq 'FAIL') { return }

    # ---- MD-006 / MD-007: ISO staged + SHA256 -------------------------------------------
    $expectedIso = [string]$policy.iso.sha256
    $iso = Sync-MediaFile -Source $isoSrc -DestinationDir $isoDir -ExpectedSha256 $expectedIso
    $facts.iso_local_path = $iso.path
    Add-Check 'MD-006' 'ISO staged' $(if ($iso.action -eq 'would_copy') { 'SKIPPED' } else { 'PASS' }) $iso.path $iso.action
    if ($iso.action -eq 'would_copy') {
        Add-Check 'MD-007' 'ISO SHA256' 'SKIPPED' 'matches inventory' 'check mode' ''
    } elseif ($expectedIso) {
        $ok = $iso.hash -eq $expectedIso.ToUpperInvariant()
        Add-Check 'MD-007' 'ISO SHA256' $(if ($ok) { 'PASS' } else { 'FAIL' }) $expectedIso $iso.hash `
            $(if (-not $ok) { 'Hash uyuşmuyor: medya bozuk veya inventory''deki dosya farklı. Kurulum bu medyayla yapılmamalı.' } else { '' })
        if (-not $ok) { Remove-Item -LiteralPath $iso.path -Force }
    } else {
        Add-Check 'MD-007' 'ISO SHA256' $(if ($policy.require_checksum) { 'FAIL' } else { 'WARN' }) 'defined in sql_media_iso' $iso.hash `
            "Inventory'de sha256 yok. Hesaplanan değer doğrulandıktan sonra sql_media_iso['$($policy.version)'].sha256 olarak eklenmeli."
    }
    $facts.iso_sha256 = $iso.hash

    # ---- MD-008 .. MD-011: update package ----------------------------------------------
    if ($upd) {
        $u = Sync-MediaFile -Source $updSrc -DestinationDir $updDir -ExpectedSha256 ([string]$upd.sha256)
        $facts.update_local_dir = $updDir
        $facts.update_local_path = $u.path
        Add-Check 'MD-008' 'Update package staged' $(if ($u.action -eq 'would_copy') { 'SKIPPED' } else { 'PASS' }) $u.path $u.action

        if ($u.action -eq 'would_copy') {
            foreach ($c in @(@('MD-009', 'Update signature'), @('MD-010', 'Update file version'), @('MD-011', 'Update SHA256'))) {
                Add-Check $c[0] $c[1] 'SKIPPED' '-' 'check mode' ''
            }
        } else {
            $sig = Get-AuthenticodeSignature -LiteralPath $u.path
            $signer = [string]$sig.SignerCertificate.Subject
            $sigOk = $sig.Status -eq 'Valid' -and $signer -match 'O=Microsoft Corporation'
            Add-Check 'MD-009' 'Update signature' $(if ($sigOk) { 'PASS' } else { 'FAIL' }) 'Valid, Microsoft Corporation' `
                "$($sig.Status) / $(($signer -split ',')[0])" $(if (-not $sigOk) { 'Paket Microsoft imzalı değil veya bozuk.' } else { '' })

            $vi = (Get-Item -LiteralPath $u.path).VersionInfo
            $verOk = (Test-VersionMatch $vi.FileVersion @($upd.file_version, $upd.build)) -or
                     (Test-VersionMatch $vi.ProductVersion @($upd.file_version, $upd.build))
            Add-Check 'MD-010' 'Update file version' $(if ($verOk) { 'PASS' } else { 'FAIL' }) "$($upd.build) / $($upd.file_version)" `
                "file=$($vi.FileVersion) product=$($vi.ProductVersion)" `
                $(if (-not $verOk) { "Paket kataloğdaki $($upd.id) ($($upd.kb)) değil. Paylaşımdaki dosyayı veya kataloğu kontrol edin." } else { '' })

            $facts.update_sha256 = $u.hash
            $hashOk = $true
            if ($upd.sha256) {
                $hashOk = $u.hash -eq ([string]$upd.sha256).ToUpperInvariant()
                Add-Check 'MD-011' 'Update SHA256' $(if ($hashOk) { 'PASS' } else { 'FAIL' }) $upd.sha256 $u.hash `
                    $(if (-not $hashOk) { 'Hash KB sayfasındakiyle uyuşmuyor: paket bozuk veya farklı. Yerel kopya silindi.' } else { '' })
            } else {
                Add-Check 'MD-011' 'Update SHA256' 'WARN' 'defined in sql_update_catalog' $u.hash 'Katalogda hash yok: KB sayfasındaki SHA256 kataloğa eklenmeli. Şimdilik imza (MD-009) ve sürüm (MD-010) ile doğrulandı.'
            }
            if (-not ($sigOk -and $verOk -and $hashOk)) { Remove-Item -LiteralPath $u.path -Force }
        }
    }
}
finally {
    Get-PSDrive -Name $driveName -ErrorAction SilentlyContinue | Remove-PSDrive -Force -WhatIf:$false -ErrorAction SilentlyContinue
    $Ansible.Changed = $state.changed
    $Ansible.Result = @{ checks = @($checks); facts = $facts }
}
