#Requires -Version 5.1
#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    LAB ONLY - ONE-TIME. Creates the AD objects Phase 4 expects in lab.internal.
    The automation itself never creates accounts (decision 2026-12-04); in production
    these objects are created once per domain by the AD team, from a list.
.DESCRIPTION
    Runs on LABDC01 (or remotely: Invoke-Command -ComputerName labdc01.lab.internal -FilePath ...)
    as a Domain Admin. Idempotent: existing objects are left as they are.

      1. KDS root key (gMSA prerequisite, once per forest).
         LAB ONLY: EffectiveTime = now - 10h so it is usable immediately.
         In production the key is created normally and becomes usable after up to 10 hours
         (domain controller replication); never back-date it there.
      2. Computer groups allowed to retrieve the gMSA passwords:
           GT_SQLServers_T (nonprod hosts)  GT_SQLServers_P (prod hosts)
      3. gMSAs: srv_TLabSQLGMSA -> GT_SQLServers_T, srv_PLabSQLGMSA -> GT_SQLServers_P
      4. DBA security group GT_SQLTeam (-> sysadmin on lab installs) + members
      5. Nonprod SQL hosts added to GT_SQLServers_T
         A host only sees a new group membership after its Kerberos ticket is renewed:
         reboot it, or on the host run:  klist purge -li 0x3e7
    No passwords are involved: gMSA passwords are generated and rotated by AD.
.EXAMPLE
    .\Initialize-LabSqlAccounts.ps1
    .\Initialize-LabSqlAccounts.ps1 -NonProdHosts SQLTSTN01,SQLTSTN02 -DbaMembers Administrator
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [string]$OU = 'OU=Lab,DC=lab,DC=internal',
    [string]$DnsDomain = 'lab.internal',
    [string[]]$NonProdHosts = @('SQLTSTN01'),
    [string[]]$ProdHosts = @(),
    [string[]]$DbaMembers = @('Administrator')
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
$cmdlet = $PSCmdlet   # used inside helper functions (no own CmdletBinding)

function Ensure-Group ([string]$Name, [string]$Description) {
    $g = Get-ADGroup -Filter "Name -eq '$Name'"
    if ($g) { Write-Host "  group $Name exists"; return $g }
    if ($cmdlet.ShouldProcess($Name, 'Create global security group')) {
        New-ADGroup -Name $Name -SamAccountName $Name -GroupScope Global -GroupCategory Security -Path $OU -Description $Description
        Write-Host "  group $Name created" -ForegroundColor Cyan
    }
    return Get-ADGroup -Filter "Name -eq '$Name'"
}

function Ensure-Member ([string]$Group, [object]$Member) {
    $present = Get-ADGroupMember -Identity $Group | Where-Object { $_.SamAccountName -eq $Member.SamAccountName }
    if ($present) { Write-Host "  $($Member.SamAccountName) already in $Group"; return }
    if ($cmdlet.ShouldProcess($Group, "Add $($Member.SamAccountName)")) {
        Add-ADGroupMember -Identity $Group -Members $Member
        Write-Host "  $($Member.SamAccountName) -> $Group" -ForegroundColor Cyan
    }
}

# 1. KDS root key ---------------------------------------------------------------------
Write-Host '[1] KDS root key'
if (Get-KdsRootKey) {
    Write-Host '  exists'
} elseif ($PSCmdlet.ShouldProcess('forest', 'Add KDS root key (lab: effective immediately)')) {
    Add-KdsRootKey -EffectiveTime ((Get-Date).AddHours(-10)) | Out-Null
    Write-Host '  created (back-dated 10h: LAB ONLY)' -ForegroundColor Cyan
}

# 2. computer groups -------------------------------------------------------------------
Write-Host '[2] gMSA password-retrieval groups'
$null = Ensure-Group 'GT_SQLServers_T' 'SQL Server hosts (nonprod) allowed to use srv_TLabSQLGMSA'
$null = Ensure-Group 'GT_SQLServers_P' 'SQL Server hosts (prod) allowed to use srv_PLabSQLGMSA'

# 3. gMSAs -------------------------------------------------------------------------------
Write-Host '[3] gMSAs'
foreach ($g in @(@{ Name = 'srv_TLabSQLGMSA'; Group = 'GT_SQLServers_T' }, @{ Name = 'srv_PLabSQLGMSA'; Group = 'GT_SQLServers_P' })) {
    if ($g.Name.Length -gt 15) { throw "$($g.Name): gMSA name longer than 15 characters" }
    if (Get-ADServiceAccount -Filter "Name -eq '$($g.Name)'") {
        Write-Host "  $($g.Name) exists"
    } elseif ($PSCmdlet.ShouldProcess($g.Name, 'Create gMSA')) {
        New-ADServiceAccount -Name $g.Name -DNSHostName "$($g.Name).$DnsDomain" -Path $OU `
            -PrincipalsAllowedToRetrieveManagedPassword $g.Group -KerberosEncryptionType AES128, AES256 `
            -Description 'SQL Server services (Engine, Agent, SSIS) - lab'
        Write-Host "  $($g.Name) created (password readers: $($g.Group))" -ForegroundColor Cyan
    }
}

# 4. DBA group -----------------------------------------------------------------------------
Write-Host '[4] DBA group'
$null = Ensure-Group 'GT_SQLTeam' 'SQL DBA team - sysadmin on SQL Server installs in this domain'
foreach ($m in $DbaMembers) { Ensure-Member 'GT_SQLTeam' (Get-ADUser -Identity $m) }

# 5. hosts --------------------------------------------------------------------------------
Write-Host '[5] SQL hosts'
foreach ($h in $NonProdHosts) { Ensure-Member 'GT_SQLServers_T' (Get-ADComputer -Identity $h) }
foreach ($h in $ProdHosts) { Ensure-Member 'GT_SQLServers_P' (Get-ADComputer -Identity $h) }

Write-Host "`nSummary" -ForegroundColor Green
Get-ADServiceAccount -Filter "Name -like 'srv_*LabSQLGMSA'" -Properties PrincipalsAllowedToRetrieveManagedPassword |
    Format-Table Name, Enabled, @{ n = 'Readers'; e = { ($_.PrincipalsAllowedToRetrieveManagedPassword | ForEach-Object { ($_ -split ',')[0] -replace 'CN=' }) -join ',' } } -AutoSize
foreach ($grp in 'GT_SQLServers_T', 'GT_SQLServers_P', 'GT_SQLTeam') {
    Write-Host ("{0,-16}: {1}" -f $grp, ((Get-ADGroupMember $grp | ForEach-Object SamAccountName) -join ', '))
}
Write-Host "`nNext: on each SQL host renew the machine ticket (reboot, or: klist purge -li 0x3e7)."
