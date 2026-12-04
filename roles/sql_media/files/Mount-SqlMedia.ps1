#Requires -Version 5.1
<#
.SYNOPSIS
    Mounts / inspects / dismounts a staged SQL Server ISO. Called by ansible.windows.win_powershell.
.DESCRIPTION
    -Mode Verify   : orphan cleanup -> mount read-only -> check setup.exe -> ALWAYS dismount (Phase 3)
    -Mode Mount    : orphan cleanup -> mount read-only -> check setup.exe -> stays mounted (Phase 4)
    -Mode Dismount : dismount if attached (idempotent; used from Ansible 'always')

    Checks: MD-012 orphan mount, MD-013 mount + setup.exe, MD-014 setup.exe major version,
            MD-015 dismounted (Verify only).
    Check mode: no mount/dismount; checks are SKIPPED.
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)][string]$IsoPath,
    [ValidateSet('Verify', 'Mount', 'Dismount')][string]$Mode = 'Verify',
    [int]$ExpectedMajor = 0
)

$ErrorActionPreference = 'Stop'
$checks = [System.Collections.Generic.List[object]]::new()
$state = @{ changed = $false }
$facts = [ordered]@{ iso_path = $IsoPath; drive_letter = ''; setup_path = ''; setup_version = ''; mounted = $false }

function Add-Check {
    param ([string]$Id, [string]$Name, [string]$Status, [string]$Expected, [string]$Actual, [string]$Message = '')
    $checks.Add([ordered]@{ id = $Id; name = $Name; status = $Status; expected = $Expected; actual = $Actual; message = $Message })
}

function Get-AttachedImage {
    $img = Get-DiskImage -ImagePath $IsoPath -ErrorAction SilentlyContinue
    if ($img -and $img.Attached) { return $img }
    return $null
}

$PSCmdletRef = $PSCmdlet

try {
    if (-not (Test-Path -LiteralPath $IsoPath)) {
        if ($Mode -ne 'Dismount') { Add-Check 'MD-013' 'ISO mount + setup.exe' 'FAIL' $IsoPath 'staged ISO missing' 'Önce medya hazırlanmalı (MD-006).' }
        return
    }

    if ($Mode -eq 'Dismount') {
        if (Get-AttachedImage) {
            if ($PSCmdletRef.ShouldProcess($IsoPath, 'Dismount ISO')) { Dismount-DiskImage -ImagePath $IsoPath | Out-Null; $state.changed = $true }
        }
        return
    }

    # ---- MD-012: a previous run (crash, cancelled job) may have left the ISO attached ----
    if (Get-AttachedImage) {
        if ($PSCmdletRef.ShouldProcess($IsoPath, 'Dismount orphaned ISO')) {
            Dismount-DiskImage -ImagePath $IsoPath | Out-Null
            $state.changed = $true
            Add-Check 'MD-012' 'Orphaned ISO mount' 'INFO' 'not attached' 'was attached -> dismounted' 'Önceki bir çalıştırmadan kalan mount temizlendi.'
        } else {
            Add-Check 'MD-012' 'Orphaned ISO mount' 'SKIPPED' 'not attached' 'attached (check mode)' ''
        }
    } else {
        Add-Check 'MD-012' 'Orphaned ISO mount' 'PASS' 'not attached' 'not attached'
    }

    if (-not $PSCmdletRef.ShouldProcess($IsoPath, 'Mount ISO read-only')) {
        Add-Check 'MD-013' 'ISO mount + setup.exe' 'SKIPPED' 'setup.exe on mounted ISO' 'check mode'
        Add-Check 'MD-014' 'setup.exe major version' 'SKIPPED' "$ExpectedMajor" 'check mode'
        return
    }

    # ---- MD-013: mount + setup.exe --------------------------------------------------------
    $img = Mount-DiskImage -ImagePath $IsoPath -Access ReadOnly -StorageType ISO -PassThru
    # Verify mounts and dismounts (net no change) -> changed only in Mount mode.
    if ($Mode -eq 'Mount') { $state.changed = $true }
    $facts.mounted = $true
    $letter = ''
    for ($i = 0; $i -lt 20 -and -not $letter; $i++) {   # the volume can take a moment to get a letter
        $letter = [string](($img | Get-Volume -ErrorAction SilentlyContinue).DriveLetter)
        if (-not $letter) { Start-Sleep -Milliseconds 500 }
    }
    $setup = if ($letter) { "${letter}:\setup.exe" } else { '' }
    if ($setup -and (Test-Path -LiteralPath $setup)) {
        $facts.drive_letter = $letter
        $facts.setup_path = $setup
        Add-Check 'MD-013' 'ISO mount + setup.exe' 'PASS' 'setup.exe on mounted ISO' $setup
    } else {
        Add-Check 'MD-013' 'ISO mount + setup.exe' 'FAIL' 'setup.exe on mounted ISO' $(if ($letter) { "${letter}: no setup.exe" } else { 'no drive letter' }) `
            'ISO bir SQL Server kurulum medyası değil veya sürücü harfi atanamadı.'
        return
    }

    # ---- MD-014: wrong-version media guard -------------------------------------------------
    $vi = (Get-Item -LiteralPath $setup).VersionInfo
    $facts.setup_version = [string]$vi.ProductVersion
    $major = 0
    $v = $null
    if ([version]::TryParse(($vi.ProductVersion -replace '[^\d\.].*$', ''), [ref]$v)) { $major = $v.Major }
    $ok = $ExpectedMajor -eq 0 -or $major -eq $ExpectedMajor
    Add-Check 'MD-014' 'setup.exe major version' $(if ($ok) { 'PASS' } else { 'FAIL' }) "$ExpectedMajor.x" $vi.ProductVersion `
        $(if (-not $ok) { 'ISO seçilen SQL Server sürümüne ait değil (sql_media_iso yanlış dosyayı gösteriyor).' } else { '' })
}
finally {
    # Verify never leaves the image attached, whatever happened above.
    if ($Mode -eq 'Verify' -and $facts.mounted) {
        try {
            Dismount-DiskImage -ImagePath $IsoPath | Out-Null
            $facts.mounted = $false
            Add-Check 'MD-015' 'ISO dismounted after check' 'PASS' 'not attached' 'not attached'
        } catch {
            Add-Check 'MD-015' 'ISO dismounted after check' 'FAIL' 'not attached' ($_.Exception.Message -replace '\s+', ' ') 'Elle: Dismount-DiskImage -ImagePath <iso>'
        }
    }
    $Ansible.Changed = $state.changed
    $Ansible.Result = @{ checks = @($checks); facts = $facts }
}
