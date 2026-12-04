#Requires -Version 5.1
<#
.SYNOPSIS
    LAB ONLY (AKDENIZF). Downloads SQL Server CU / CU+GDR packages from Microsoft into
    <MediaPath>\Updates\<ver>\ - the layout roles/sql_media expects.
.DESCRIPTION
    Package list = playbooks/group_vars/all/sql_update_catalog.yml (kept in sync by hand;
    lab script, so no YAML parser on the host).

    Source, per package:
      1. Microsoft Update Catalog (search by KB -> DownloadDialog -> download.windowsupdate.com URL)
         Newest CUs appear here first; the Download Center "latest CU" page can lag weeks.
      2. Download Center direct URL, when one is known (fallback)
    Every file is checked before it is put in place:
      - Authenticode: Valid + O=Microsoft Corporation  (else deleted)
      - file / product version printed next to the catalog build (Phase 3 risk R-4)
    Downloads go to "<file>.partial" and are renamed only after the checks.
    SHA256SUMS.txt lines for the downloaded packages are added/replaced.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File D:\VMWAREs\lab\Get-SqlServerUpdate.ps1
    powershell -ExecutionPolicy Bypass -File D:\VMWAREs\lab\Get-SqlServerUpdate.ps1 -Update 2022-CU27
#>
[CmdletBinding()]
param (
    [string]$MediaPath = 'D:\VMWAREs\SQLSetup',
    # default: the 'latest' entry of each version in sql_update_catalog.yml
    [ValidateSet('2019-CU32', '2019-CU32-KB5128494', '2019-CU32-KB5132745', '2022-CU27', '2022-CU28', '2025-CU10', '2025-CU11')]
    [string[]]$Update = @('2019-CU32-KB5132745', '2022-CU28', '2025-CU11')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Same data as sql_update_catalog.yml (+ Download Center URLs verified 2026-12-03)
$catalog = @{
    '2019-CU32'     = @{ Ver = '2019'; Kb = 'KB5054833'; Build = '15.0.4430.1'; FileVersion = '2019.150.4430.1'; File = 'SQLServer2019-KB5054833-x64.exe'; Dc = $null }
    '2019-CU32-KB5132745' = @{ Ver = '2019'; Kb = 'KB5132745'; Build = '15.0.4510.2'; FileVersion = '2019.150.4510.2'; File = 'SQLServer2019-KB5132745-x64.exe'; Dc = $null }
    '2019-CU32-KB5128494' = @{ Ver = '2019'; Kb = 'KB5128494'; Build = '15.0.4500.2'; FileVersion = '2019.150.4500.2'; File = 'SQLServer2019-KB5128494-x64.exe'
                         Dc = 'https://download.microsoft.com/download/b86faf06-5605-4095-bbc6-df92fe14509d/SQLServer2019-KB5128494-x64.exe' }
    '2022-CU27'     = @{ Ver = '2022'; Kb = 'KB5104824'; Build = '16.0.4295.3'; FileVersion = '2022.160.4295.3'; File = 'SQLServer2022-KB5104824-x64.exe'
                         Dc = 'https://download.microsoft.com/download/a89001cb-9c99-48d3-9f14-ded054b35fe4/SQLServer2022-KB5104824-x64.exe' }
    '2022-CU28'     = @{ Ver = '2022'; Kb = 'KB5125472'; Build = '16.0.4325.4'; FileVersion = '2022.160.4325.4'; File = 'SQLServer2022-KB5125472-x64.exe'; Dc = $null }
    '2025-CU10'     = @{ Ver = '2025'; Kb = 'KB5125471'; Build = '17.0.5035.5'; FileVersion = '2025.170.5035.5'; File = 'SQLServer2025-KB5125471-x64.exe'
                         Dc = 'https://download.microsoft.com/download/10a21237-8b59-4fcd-b878-bfe8fcabdc7a/SQLServer2025-KB5125471-x64.exe' }
    '2025-CU11'     = @{ Ver = '2025'; Kb = 'KB5129223'; Build = '17.0.5065.9'; FileVersion = '2025.170.5065.9'; File = 'SQLServer2025-KB5129223-x64.exe'; Dc = $null }
}

function Get-CatalogUrl ([string]$Kb, [string]$File) {
    $search = Invoke-WebRequest -Uri "https://www.catalog.update.microsoft.com/Search.aspx?q=$Kb" -UseBasicParsing
    $ids = [regex]::Matches($search.Content, 'goToDetails\("([0-9a-fA-F-]{36})"\)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
    foreach ($id in $ids) {
        $body = @{ updateIDs = "[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$id`",`"updateID`":`"$id`"}]" }
        $dlg = Invoke-WebRequest -Uri 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' -Method Post -Body $body -UseBasicParsing
        $url = [regex]::Matches($dlg.Content, "url\s*=\s*'(https?://[^']+)'") | ForEach-Object { $_.Groups[1].Value } |
            Where-Object { $_ -match [regex]::Escape($File) } | Select-Object -First 1
        if ($url) { return $url }
    }
    return $null
}

function Test-VersionMatch ([string]$Actual, [string[]]$Expected) {
    $a = $null
    if (-not [version]::TryParse(($Actual -replace '[^\d\.].*$', ''), [ref]$a)) { return $false }
    foreach ($e in $Expected) { $v = $null; if ([version]::TryParse($e, [ref]$v) -and $a -eq $v) { return $true } }
    return $false
}

if (-not (Test-Path $MediaPath)) { throw "Media folder not found: $MediaPath" }
$logDir = Join-Path (Split-Path $PSCommandPath) 'logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
Start-Transcript -Path (Join-Path $logDir "Get-SqlServerUpdate-$(Get-Date -Format yyyyMMdd-HHmmss).log") | Out-Null
$results = @()

try {
    foreach ($id in $Update) {
        $u = $catalog[$id]
        Write-Host "`n=== $id  $($u.Kb)  $($u.Build) ===" -ForegroundColor Cyan
        $dir = Join-Path $MediaPath "Updates\$($u.Ver)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $final = Join-Path $dir $u.File
        if (Test-Path $final) {
            Write-Host "Already present: $final (skipping)"
            $results += [pscustomobject]@{ Id = $id; Status = 'present'; Source = '-'; FileVersion = (Get-Item $final).VersionInfo.FileVersion; File = $final }
            continue
        }

        $sources = @()
        try {
            $c = Get-CatalogUrl -Kb $u.Kb -File $u.File
            if ($c) { $sources += @{ Name = 'Update Catalog'; Url = $c } } else { Write-Host 'Update Catalog: no download link found' }
        } catch { Write-Warning "Update Catalog lookup failed: $($_.Exception.Message)" }
        if ($u.Dc) { $sources += @{ Name = 'Download Center'; Url = $u.Dc } }
        if (-not $sources) {
            Write-Warning "$id : no source. Download $($u.File) manually into $dir"
            $results += [pscustomobject]@{ Id = $id; Status = 'NO SOURCE'; Source = '-'; FileVersion = ''; File = '' }
            continue
        }

        $partial = "$final.partial"
        $done = $false
        foreach ($s in $sources) {
            Remove-Item $partial -Force -ErrorAction SilentlyContinue
            Write-Host "Downloading from $($s.Name): $($s.Url)"
            try {
                try { Start-BitsTransfer -Source $s.Url -Destination $partial -DisplayName $u.File -ErrorAction Stop }
                catch { Write-Host "BITS failed ($($_.Exception.Message)); retrying with Invoke-WebRequest"; Invoke-WebRequest -Uri $s.Url -OutFile $partial -UseBasicParsing }
            } catch { Write-Warning "Download failed: $($_.Exception.Message)"; continue }

            $sig = Get-AuthenticodeSignature -FilePath $partial
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
                Write-Warning "Signature check failed: $($sig.Status) / $($sig.SignerCertificate.Subject) -> deleted"
                Remove-Item $partial -Force
                continue
            }
            Move-Item $partial $final -Force
            $done = $true
            $vi = (Get-Item $final).VersionInfo
            $match = (Test-VersionMatch $vi.FileVersion @($u.FileVersion, $u.Build)) -or (Test-VersionMatch $vi.ProductVersion @($u.FileVersion, $u.Build))
            Write-Host ("Saved {0} ({1:N0} MB)  signature=Valid  file={2} product={3}  catalog={4}/{5}  match={6}" -f `
                $final, ((Get-Item $final).Length / 1MB), $vi.FileVersion, $vi.ProductVersion, $u.Build, $u.FileVersion, $match) -ForegroundColor Green
            $results += [pscustomobject]@{ Id = $id; Status = $(if ($match) { 'OK' } else { 'VERSION MISMATCH' }); Source = $s.Name; FileVersion = "$($vi.FileVersion) / $($vi.ProductVersion)"; File = $final }
            break
        }
        if (-not $done) { $results += [pscustomobject]@{ Id = $id; Status = 'FAILED'; Source = '-'; FileVersion = ''; File = '' } }
    }

    # SHA256SUMS.txt: replace lines of the packages present now
    $sumFile = Join-Path $MediaPath 'SHA256SUMS.txt'
    $lines = @(if (Test-Path $sumFile) { Get-Content $sumFile })
    foreach ($r in $results | Where-Object { $_.File -and (Test-Path $_.File) }) {
        $rel = $r.File.Substring($MediaPath.TrimEnd('\').Length + 1)
        $hash = (Get-FileHash -LiteralPath $r.File -Algorithm SHA256).Hash
        $lines = @($lines | Where-Object { $_ -notmatch ([regex]::Escape($rel) + '$') }) + "$hash  $rel"
    }
    Set-Content -Path $sumFile -Value $lines -Encoding ASCII

    Write-Host "`n=== Result ===" -ForegroundColor Cyan
    $results | Format-Table Id, Status, Source, FileVersion -AutoSize | Out-String -Width 200 | Write-Host
    Write-Host "SHA256SUMS.txt:"; Get-Content $sumFile | ForEach-Object { Write-Host "  $_" }
}
finally {
    Stop-Transcript | Out-Null
}
