#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    LAB ONLY. Run on a domain-joined SQL test server (as LAB\Administrator) after the join reboot.
.DESCRIPTION
    - Adds LAB\SQL-Automation-Admins to the local Administrators group
    - Makes sure WinRM is running with the default HTTP (5985) listener; Kerberos encrypts
      the WinRM payload on HTTP. An HTTPS listener is intentionally NOT created in the lab
      (no PKI yet); the playbook's transport detection will report HTTP as INFO.
    - Opens 5985 on the Domain/Private firewall profiles
    Does NOT touch the data disks: the precheck is expected to report their state.
.EXAMPLE
    E:/Enable-LabManagement.ps1
#>
[CmdletBinding()]
param (
    [string]$AdminGroup = 'LAB\SQL-Automation-Admins'
)

$ErrorActionPreference = 'Stop'

if (-not (Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    throw 'Not domain joined yet. Run Set-LabHost.ps1 -JoinDomain first.'
}

$members = Get-LocalGroupMember -SID 'S-1-5-32-544' | Select-Object -ExpandProperty Name
if ($members -notcontains $AdminGroup) {
    Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $AdminGroup
    Write-Host "Added $AdminGroup to local Administrators"
}
else {
    Write-Host "$AdminGroup already in local Administrators"
}

Set-Service -Name WinRM -StartupType Automatic
Start-Service -Name WinRM
Enable-PSRemoting -SkipNetworkProfileCheck -Force | Out-Null
Write-Host 'WinRM enabled'

$rule = Get-NetFirewallRule -Name 'WINRM-HTTP-In-TCP' -ErrorAction SilentlyContinue
if ($rule) {
    Set-NetFirewallRule -Name 'WINRM-HTTP-In-TCP' -Profile Domain, Private -Enabled True
}

Write-Host ''
Write-Host 'WinRM listeners:' -ForegroundColor Green
Get-ChildItem WSMan:\localhost\Listener | ForEach-Object {
    $t = ($_.Keys | Where-Object { $_ -like 'Transport=*' }) -replace 'Transport=', ''
    $p = (Get-Item "WSMan:\localhost\Listener\$($_.Name)\Port").Value
    "  $t/$p"
}
Write-Host "Auth Kerberos: $((Get-Item WSMan:\localhost\Service\Auth\Kerberos).Value)"
Write-Host "FQDN: $([System.Net.Dns]::GetHostEntry('localhost').HostName)"
