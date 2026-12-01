#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    LAB ONLY. Post-promotion setup on LABDC01. Idempotent: safe to run again.
.DESCRIPTION
    - DNS forwarder -> VMware NAT gateway (internet name resolution for lab VMs)
    - Reverse lookup zone 192.168.100.0/24
    - A record for the Windows host (akdenizf.lab.internal -> 192.168.100.1)
    - Time source for the domain (PDC) -> time.windows.com (Kerberos needs synced clocks)
    - OU=Lab, service account svc_ansible (password prompted once), group SQL-Automation-Admins
.EXAMPLE
    E:/Initialize-LabDomain.ps1
#>
[CmdletBinding()]
param (
    [string]$ForwarderIP = '192.168.100.2',
    [string]$HostName = 'akdenizf',
    [string]$HostIP = '192.168.100.1',
    [string]$ServiceAccount = 'svc_ansible'
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory, DnsServer

$domain = Get-ADDomain
$zone = $domain.DNSRoot
Write-Host "Domain: $zone ($($domain.NetBIOSName))" -ForegroundColor Cyan

# --- DNS ---------------------------------------------------------------------
Set-DnsServerForwarder -IPAddress $ForwarderIP -PassThru | Out-Null
Write-Host "DNS forwarder: $ForwarderIP"

if (-not (Get-DnsServerZone -Name '100.168.192.in-addr.arpa' -ErrorAction SilentlyContinue)) {
    Add-DnsServerPrimaryZone -NetworkId '192.168.100.0/24' -ReplicationScope Domain
    Write-Host 'Reverse zone 100.168.192.in-addr.arpa created'
}

if (-not (Get-DnsServerResourceRecord -ZoneName $zone -Name $HostName -RRType A -ErrorAction SilentlyContinue)) {
    Add-DnsServerResourceRecordA -ZoneName $zone -Name $HostName -IPv4Address $HostIP -CreatePtr
    Write-Host "A record $HostName.$zone -> $HostIP"
}

# --- Time --------------------------------------------------------------------
w32tm /config /manualpeerlist:"time.windows.com,0x8" /syncfromflags:manual /reliable:yes /update | Out-Null
Restart-Service w32time
w32tm /resync /force | Out-Null
Write-Host 'Time source: time.windows.com'

# --- OU, group, service account ----------------------------------------------
$ouDn = "OU=Lab,$($domain.DistinguishedName)"
if (-not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$ouDn'" -ErrorAction SilentlyContinue)) {
    New-ADOrganizationalUnit -Name 'Lab' -Path $domain.DistinguishedName -ProtectedFromAccidentalDeletion $false
    Write-Host "OU created: $ouDn"
}

$group = 'SQL-Automation-Admins'
if (-not (Get-ADGroup -Filter "SamAccountName -eq '$group'" -ErrorAction SilentlyContinue)) {
    New-ADGroup -Name $group -GroupScope Global -GroupCategory Security -Path $ouDn `
        -Description 'Members get local Administrators on lab SQL servers'
    Write-Host "Group created: $group"
}

if (-not (Get-ADUser -Filter "SamAccountName -eq '$ServiceAccount'" -ErrorAction SilentlyContinue)) {
    Write-Host ''
    Write-Host "Password for $ServiceAccount (Ansible WinRM account):" -ForegroundColor Yellow
    $pw = Read-Host -AsSecureString "$ServiceAccount password"
    New-ADUser -Name $ServiceAccount -SamAccountName $ServiceAccount `
        -UserPrincipalName "$ServiceAccount@$zone" -Path $ouDn `
        -AccountPassword $pw -Enabled $true -PasswordNeverExpires $true `
        -Description 'Ansible automation (WinRM/Kerberos) - LAB'
    Write-Host "User created: $ServiceAccount@$zone"
}
else {
    Write-Host "User exists: $ServiceAccount"
}
Add-ADGroupMember -Identity $group -Members $ServiceAccount -ErrorAction SilentlyContinue

Write-Host ''
Write-Host 'Done. Summary:' -ForegroundColor Green
Get-DnsServerForwarder | Select-Object -ExpandProperty IPAddress | ForEach-Object { "  forwarder   $_" }
"  host record $HostName.$zone -> $HostIP"
"  account     $ServiceAccount@$($zone.ToUpper())  (Kerberos principal form for Ansible)"
"  group       $group"
