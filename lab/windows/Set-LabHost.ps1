#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    LAB ONLY. Sets a static IP on the VMware NAT network (VMnet8), renames the host and
    optionally joins the lab.internal domain. The machine restarts at the end.
.DESCRIPTION
    Lab network (VMware VMnet8): 192.168.100.0/24, gateway 192.168.100.2, host 192.168.100.1
      LABDC01   192.168.100.10
      SQLTSTN01 192.168.100.21
    Passwords are NEVER passed as parameters. When -JoinDomain is used, Get-Credential
    prompts the operator interactively.
.EXAMPLE
    # Domain controller, before AD DS (DNS = VMware NAT gateway for internet)
    E:/Set-LabHost.ps1 -ComputerName LABDC01 -IPAddress 192.168.100.10 -DnsServer 192.168.100.2
.EXAMPLE
    # SQL test server: DNS = DC, join the domain
    E:/Set-LabHost.ps1 -ComputerName SQLTSTN01 -IPAddress 192.168.100.21 -DnsServer 192.168.100.10 -JoinDomain lab.internal
#>
[CmdletBinding()]
param (
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9-]{1,15}$')][string]$ComputerName,
    [Parameter(Mandatory)][ipaddress]$IPAddress,
    [Parameter(Mandatory)][ipaddress[]]$DnsServer,
    [int]$PrefixLength = 24,
    [ipaddress]$Gateway = '192.168.100.2',
    [string]$JoinDomain
)

$ErrorActionPreference = 'Stop'

$adapter = @(Get-NetAdapter -Physical | Where-Object Status -eq 'Up')
if ($adapter.Count -ne 1) {
    throw "Expected exactly one connected network adapter, found $($adapter.Count). Check the VM network settings."
}
$if = $adapter[0].ifIndex
Write-Host "Adapter: $($adapter[0].Name) (ifIndex $if)"

# Remove existing IPv4 addresses / default route on this adapter (DHCP leftovers)
Set-NetIPInterface -InterfaceIndex $if -Dhcp Disabled
Get-NetIPAddress -InterfaceIndex $if -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
Get-NetRoute -InterfaceIndex $if -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
    Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

New-NetIPAddress -InterfaceIndex $if -IPAddress $IPAddress -PrefixLength $PrefixLength -DefaultGateway $Gateway | Out-Null
Set-DnsClientServerAddress -InterfaceIndex $if -ServerAddresses ($DnsServer | ForEach-Object { $_.IPAddressToString })
Write-Host "IP $IPAddress/$PrefixLength gw $Gateway dns $($DnsServer -join ',')"

# Lab network should be treated as Private until it becomes DomainAuthenticated
Set-NetConnectionProfile -InterfaceIndex $if -NetworkCategory Private -ErrorAction SilentlyContinue

if ($JoinDomain) {
    # Right after the IP change the adapter needs a few seconds before DNS answers;
    # query the DC explicitly and retry for up to 60 seconds.
    $resolved = $false
    for ($i = 1; $i -le 12 -and -not $resolved; $i++) {
        Clear-DnsClientCache
        $resolved = [bool](Resolve-DnsName -Name $JoinDomain -Type SOA -Server $DnsServer[0].IPAddressToString -ErrorAction SilentlyContinue)
        if (-not $resolved) { Write-Host "Waiting for DNS ($i/12)..."; Start-Sleep -Seconds 5 }
    }
    if (-not $resolved) {
        throw "Cannot resolve domain '$JoinDomain' via DNS $($DnsServer -join ','). Is the DC running?"
    }
    Write-Host "Domain $JoinDomain resolves via $($DnsServer[0])"
    Write-Host ''
    Write-Host "Domain join: enter LAB\Administrator credentials in the dialog/prompt." -ForegroundColor Yellow
    $cred = Get-Credential -Message "Credentials to join $JoinDomain (e.g. LAB\Administrator)"
    $params = @{ DomainName = $JoinDomain; Credential = $cred; Force = $true; Restart = $true }
    if ($env:COMPUTERNAME -ne $ComputerName.ToUpper()) { $params.NewName = $ComputerName }
    Add-Computer @params
}
elseif ($env:COMPUTERNAME -ne $ComputerName.ToUpper()) {
    Rename-Computer -NewName $ComputerName -Force -Restart
}
else {
    Write-Host 'Computer name already correct; no restart needed.'
}
