#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    LAB ONLY (AKDENIZF). Publishes D:\VMWAREs\SQLSetup as a read-only media share for the
    lab VMs, with a dedicated read-only local account (decision D-1).
.DESCRIPTION
    Idempotent; run again any time (for example after adding new ISOs or CU packages).
      1. Local user <Account> (asks for the password only when the user does not exist yet;
         the operator types it, it is never written anywhere)
      2. Hidden share <ShareName> -> <MediaPath>: Read for <Account>, Full for Administrators
         (the existing VMWAREs share, which also holds VM disks, is NOT given to the account)
      3. NTFS: Read & Execute for <Account> on <MediaPath>
      4. Firewall: SMB (445/TCP) inbound only from the VMware NAT subnet
      5. Folders Updates\2019, Updates\2022, Updates\2025 for CU packages
      6. SHA256SUMS.txt recomputed for every ISO and update package
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File D:\VMWAREs\lab\New-LabMediaShare.ps1
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [string]$MediaPath = 'D:\VMWAREs\SQLSetup',
    [string]$ShareName = 'SQLSetup$',
    [string]$Account = 'svc_sqlmedia',
    [string]$LabSubnet = '192.168.100.0/24'
)

$ErrorActionPreference = 'Stop'
$logDir = Join-Path (Split-Path $PSCommandPath) 'logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
Start-Transcript -Path (Join-Path $logDir "New-LabMediaShare-$(Get-Date -Format yyyyMMdd-HHmmss).log") | Out-Null

try {
    if (-not (Test-Path $MediaPath)) { throw "Media folder not found: $MediaPath" }
    $qualified = "$env:COMPUTERNAME\$Account"

    # 1. read-only local account -----------------------------------------------------------
    if (Get-LocalUser -Name $Account -ErrorAction SilentlyContinue) {
        Write-Host "[1] Local user $qualified exists (password unchanged)"
    } elseif ($PSCmdlet.ShouldProcess($qualified, 'Create local user')) {
        Write-Host "[1] Creating local user $qualified" -ForegroundColor Cyan
        $pw = Read-Host -AsSecureString "Password for $qualified (typed by the operator, not stored)"
        New-LocalUser -Name $Account -Password $pw -PasswordNeverExpires -UserMayNotChangePassword `
            -AccountNeverExpires -Description 'SQL lab: read-only access to SQL Server media share' | Out-Null
        # Not added to any group: network logon works through "Everyone"; no interactive use intended.
    }

    # 2. share --------------------------------------------------------------------------------
    $share = Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue
    if (-not $share) {
        if ($PSCmdlet.ShouldProcess($ShareName, "Create share -> $MediaPath")) {
            New-SmbShare -Name $ShareName -Path $MediaPath -ReadAccess $qualified -FullAccess 'BUILTIN\Administrators' `
                -Description 'SQL lab media (read-only)' | Out-Null
            Write-Host "[2] Share \\$env:COMPUTERNAME\$ShareName created" -ForegroundColor Cyan
        }
    } else {
        if ($share.Path -ne $MediaPath) { throw "Share $ShareName exists but points to $($share.Path)" }
        $acc = Get-SmbShareAccess -Name $ShareName | Where-Object AccountName -eq $qualified
        if (-not $acc -and $PSCmdlet.ShouldProcess($ShareName, "Grant Read to $qualified")) {
            Grant-SmbShareAccess -Name $ShareName -AccountName $qualified -AccessRight Read -Force | Out-Null
        }
        Write-Host "[2] Share \\$env:COMPUTERNAME\$ShareName present"
    }
    Get-SmbShareAccess -Name $ShareName -ErrorAction SilentlyContinue | Format-Table AccountName, AccessControlType, AccessRight -AutoSize

    # 3. NTFS read ----------------------------------------------------------------------------
    if ($PSCmdlet.ShouldProcess($MediaPath, "NTFS ReadAndExecute for $qualified")) {
        & icacls.exe $MediaPath /grant "${qualified}:(OI)(CI)RX" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls failed ($LASTEXITCODE)" }
        Write-Host "[3] NTFS: $qualified -> ReadAndExecute"
    }

    # 4. firewall: SMB only from the lab NAT subnet ------------------------------------------
    $ruleName = 'SQL Lab media share (SMB from VMnet8)'
    if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
        if ($PSCmdlet.ShouldProcess($ruleName, 'Create firewall rule')) {
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort 445 `
                -RemoteAddress $LabSubnet -Action Allow -Profile Any | Out-Null
            Write-Host "[4] Firewall rule created: 445/TCP from $LabSubnet"
        }
    } else {
        Write-Host "[4] Firewall rule present"
    }

    # 5. update folders -------------------------------------------------------------------------
    foreach ($v in '2019', '2022', '2025') {
        $d = Join-Path $MediaPath "Updates\$v"
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    # leftover from an aborted media download
    Get-ChildItem $MediaPath -Directory -Filter '_download_*' |
        Where-Object { -not (Get-ChildItem $_.FullName -Recurse -Force) } | Remove-Item -Force
    Write-Host "[5] Update folders: $MediaPath\Updates\<2019|2022|2025>"

    # 6. checksums --------------------------------------------------------------------------------
    Write-Host "[6] Computing SHA256 (1-2 GB per ISO, takes a minute)..."
    $files = Get-ChildItem $MediaPath -Recurse -File -Include *.iso, *.exe | Sort-Object FullName
    $lines = foreach ($f in $files) {
        $rel = $f.FullName.Substring($MediaPath.TrimEnd('\').Length + 1)
        '{0}  {1}' -f (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash, $rel
    }
    $sumFile = Join-Path $MediaPath 'SHA256SUMS.txt'
    if ($PSCmdlet.ShouldProcess($sumFile, 'Write checksums')) { Set-Content -Path $sumFile -Value $lines -Encoding ASCII }
    $lines | ForEach-Object { Write-Host "    $_" }

    Write-Host "`nDone. From a lab VM: \\192.168.100.1\$ShareName  user: $qualified" -ForegroundColor Green
}
finally {
    Stop-Transcript | Out-Null
}
