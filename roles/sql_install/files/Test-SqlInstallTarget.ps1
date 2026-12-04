#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only target checks before SQL Server setup (IN-005 .. IN-009). Called by win_powershell.
.DESCRIPTION
    IN-005  gMSA usable on this host  -> NetIsServiceAccount (the API behind Test-ADServiceAccount;
            no RSAT / AD module needed). False = host not in the gMSA's password-reader group,
            or its Kerberos ticket predates the membership (reboot / klist purge -li 0x3e7).
    IN-006  sysadmin accounts resolve to SIDs (DBA group, automation login)
    IN-007  target instance state: not installed -> install; same major installed -> setup is
            skipped (idempotent re-run, post-install checks still run); other major -> FAIL
    IN-008  data / log / tempdb drives present
    IN-009  setup media reachable (setup.exe on the mounted ISO) - from the mount step
.PARAMETER PolicyJson
    { instance_name, major, service_account, sysadmins: [..], dirs: {..} }
#>
[CmdletBinding()]
param ([Parameter(Mandatory)][string]$PolicyJson)

$ErrorActionPreference = 'Stop'
$policy = $PolicyJson | ConvertFrom-Json
$checks = [System.Collections.Generic.List[object]]::new()
$facts = [ordered]@{ action = 'install'; installed_version = '' }

function Add-Check {
    param ([string]$Id, [string]$Name, [string]$Status, [string]$Expected, [string]$Actual, [string]$Message = '')
    $checks.Add([ordered]@{ id = $Id; name = $Name; status = $Status; expected = $Expected; actual = $Actual; message = $Message })
}

# ---- IN-005: gMSA usable -----------------------------------------------------------------
if (-not ('SqlInstall.NetApi' -as [type])) {
    Add-Type -Namespace SqlInstall -Name NetApi -MemberDefinition @'
[DllImport("netapi32.dll", CharSet = CharSet.Unicode)]
public static extern int NetIsServiceAccount(string ServerName, string AccountName, out bool IsService);
'@
}
$svc = [string]$policy.service_account
$isSvc = $false
$rc = [SqlInstall.NetApi]::NetIsServiceAccount($null, $svc, [ref]$isSvc)
$who = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
if ($rc -eq 0 -and $isSvc) {
    Add-Check 'IN-005' 'gMSA usable on host' 'PASS' $svc "usable (checked as $who)"
} else {
    Add-Check 'IN-005' 'gMSA usable on host' 'FAIL' $svc "not usable (rc=$rc, as $who)" `
        "Hesap yok ya da bu sunucu gMSA şifresini okuyabilen grupta değil. Gruba eklendiyse bilet yenilenmeli: reboot veya 'klist purge -li 0x3e7'."
}

# ---- IN-006: sysadmin accounts resolve ------------------------------------------------------
$bad = @()
$ok = @()
foreach ($a in $policy.sysadmins) {
    try {
        $sid = ([System.Security.Principal.NTAccount]$a).Translate([System.Security.Principal.SecurityIdentifier]).Value
        $ok += $a
    } catch { $bad += $a }
}
if ($bad) {
    Add-Check 'IN-006' 'Sysadmin accounts resolve' 'FAIL' ($policy.sysadmins -join ', ') "not found: $($bad -join ', ')" 'AD''de bulunamadı (sql_dba_group / ansible_user).'
} else {
    Add-Check 'IN-006' 'Sysadmin accounts resolve' 'PASS' 'resolvable' ($ok -join ', ')
}

# ---- IN-007: instance state ---------------------------------------------------------------
$names = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\Instance Names\SQL' -ErrorAction SilentlyContinue
$id = if ($names) { $names.($policy.instance_name) } else { $null }
if (-not $id) {
    Add-Check 'IN-007' "Instance $($policy.instance_name)" 'PASS' 'not installed' 'not installed -> install'
} else {
    $ver = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\$id\Setup" -ErrorAction SilentlyContinue).PatchLevel
    $facts.installed_version = [string]$ver
    $major = [int](([string]$ver).Split('.')[0])
    if ($major -eq [int]$policy.major) {
        $facts.action = 'skip'
        Add-Check 'IN-007' "Instance $($policy.instance_name)" 'INFO' 'not installed' "installed $ver -> setup skipped" `
            'Aynı sürüm zaten kurulu: setup çalıştırılmaz, kurulum sonrası kontroller yapılır (idempotent).'
    } else {
        $facts.action = 'blocked'
        Add-Check 'IN-007' "Instance $($policy.instance_name)" 'FAIL' "not installed / major $($policy.major)" "installed $ver" `
            'Aynı adla farklı sürüm kurulu; upgrade bu otomasyonun kapsamı dışında.'
    }
}

# ---- IN-008: drives -------------------------------------------------------------------------
$drives = @($policy.dirs.PSObject.Properties | ForEach-Object { ([string]$_.Value).Substring(0, 1).ToUpper() } | Sort-Object -Unique)
$missing = @($drives | Where-Object { -not (Test-Path "${_}:\") })
if ($missing) {
    Add-Check 'IN-008' 'Data/log/tempdb drives' 'FAIL' ($drives -join ',') "missing: $($missing -join ',')"
} else {
    Add-Check 'IN-008' 'Data/log/tempdb drives' 'PASS' ($drives -join ',') 'present'
}

# ---- IN-009: pending reboot before setup ----------------------------------------------------
$pend = @()
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $pend += 'CBS' }
if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $pend += 'WindowsUpdate' }
if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations) { $pend += 'PendingFileRename' }
$uev = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Updates' -Name UpdateExeVolatile -ErrorAction SilentlyContinue).UpdateExeVolatile
if ($uev -and [int]$uev -ne 0) { $pend += 'UpdateExeVolatile' }
$facts.pending_reboot = $pend
if (-not $pend) {
    Add-Check 'IN-009' 'Pending reboot before setup' 'PASS' 'none' 'none'
} elseif ($facts.action -eq 'install') {
    Add-Check 'IN-009' 'Pending reboot before setup' 'INFO' 'none' ($pend -join ',') 'Setup''tan önce yeniden başlatılacak (sql_install_reboot_allowed).'
} else {
    Add-Check 'IN-009' 'Pending reboot before setup' 'WARN' 'none' ($pend -join ',') 'Instance kurulu, setup çalışmayacak. Çalışan sunucu otomasyonca yeniden başlatılmaz; planlı reboot gerekir.'
}

$Ansible.Changed = $false
$Ansible.Result = @{ checks = @($checks); facts = $facts }
