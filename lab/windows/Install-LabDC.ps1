#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    LAB ONLY. Installs AD DS + DNS and creates the lab.internal forest (NetBIOS: LAB).
.DESCRIPTION
    Asks for ONE password (typed twice) and uses it for:
      - the built-in local Administrator (becomes LAB\Administrator after promotion)
      - the DSRM (Directory Services Restore Mode) password
    The password is held only as a SecureString in memory; nothing is written to disk.
    The server restarts automatically at the end of the promotion.
.EXAMPLE
    E:/Install-LabDC.ps1
#>
[CmdletBinding()]
param (
    [string]$DomainName = 'lab.internal',
    [string]$NetbiosName = 'LAB'
)

$ErrorActionPreference = 'Stop'

if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    throw 'This server is already a domain member / controller. Nothing to do.'
}

function Read-ConfirmedPassword {
    while ($true) {
        $p1 = Read-Host -AsSecureString 'Lab password (Administrator + DSRM)'
        $p2 = Read-Host -AsSecureString 'Confirm'
        $b1 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p1)
        $b2 = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p2)
        try {
            $same = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b1) -ceq [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b2)
        }
        finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b1)
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b2)
        }
        if ($same -and $p1.Length -ge 8) { return $p1 }
        Write-Host 'Passwords do not match or shorter than 8 characters. Try again.' -ForegroundColor Red
    }
}

Write-Host "Creating forest $DomainName ($NetbiosName) on $env:COMPUTERNAME" -ForegroundColor Cyan
$pw = Read-ConfirmedPassword

# Install-ADDSForest requires the local Administrator to have a password; it becomes the
# domain Administrator password.
$admin = Get-LocalUser | Where-Object { $_.SID.Value -like 'S-1-5-*-500' }
Set-LocalUser -InputObject $admin -Password $pw
Enable-LocalUser -InputObject $admin
Write-Host "Local Administrator ($($admin.Name)) password set and enabled."

Install-WindowsFeature -Name AD-Domain-Services, DNS -IncludeManagementTools | Out-Null
Write-Host 'AD DS and DNS features installed.'

Import-Module ADDSDeployment
Install-ADDSForest `
    -DomainName $DomainName `
    -DomainNetbiosName $NetbiosName `
    -SafeModeAdministratorPassword $pw `
    -InstallDns `
    -DomainMode WinThreshold `
    -ForestMode WinThreshold `
    -NoRebootOnCompletion:$false `
    -Force
