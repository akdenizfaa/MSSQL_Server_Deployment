#Requires -Version 5.1
<#
.SYNOPSIS
    LAB ONLY. Downloads official SQL Server 2019 / 2022 installation ISOs into the lab media folder.
.DESCRIPTION
    Microsoft does not publish direct ISO links for SQL Server 2019/2022. The official way is the
    small SQL Server installer (SSEI) with its "Download Media" mode, which this script runs
    unattended:
        <ssei>.exe /ACTION=Download /MEDIAPATH=<dir> /MEDIATYPE=ISO /LANGUAGE=en-US /QUIET

    Steps per version:
      1. Download the SSEI from the go.microsoft.com link on the Microsoft Evaluation Center page
      2. Verify its Authenticode signature (valid, signed by Microsoft Corporation) - abort otherwise
      3. Run the media download into a temporary folder under -MediaPath
      4. Rename the ISO to SQLServer<ver>-x64-ENU-Eval.iso, write SHA256 to SHA256SUMS.txt

    Edition note: the Evaluation media also installs Developer edition when the Developer
    product key is passed at setup time (decided in Phase 4).
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File D:\VMWAREs\lab\Get-SqlServerMedia.ps1
#>
[CmdletBinding()]
param (
    [string]$MediaPath = 'D:\VMWAREs\SQLSetup',
    [ValidateSet('2019', '2022')][string[]]$Version = @('2019', '2022')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is very slow with the progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Links taken from https://www.microsoft.com/en-us/evalcenter/download-sql-server-<ver> (2026-12-03)
$sources = @{
    '2019' = 'https://go.microsoft.com/fwlink/?linkid=866664&clcid=0x409&culture=en-us&country=us'
    '2022' = 'https://go.microsoft.com/fwlink/?linkid=2215202&clcid=0x409&culture=en-us&country=us'
}

if (-not (Test-Path $MediaPath)) { throw "Media folder not found: $MediaPath" }
# Everything is also written to D:\VMWAREs\lab\logs so the run can be reviewed from file.
$logDir = Join-Path (Split-Path $PSCommandPath) 'logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
Start-Transcript -Path (Join-Path $logDir "Get-SqlServerMedia-$stamp.log") | Out-Null
$sumFile = Join-Path $MediaPath 'SHA256SUMS.txt'
$work = Join-Path $env:TEMP 'sqlmedia'
New-Item -ItemType Directory -Path $work -Force | Out-Null

foreach ($v in $Version) {
    Write-Host "`n=== SQL Server $v ===" -ForegroundColor Cyan
    $final = Join-Path $MediaPath "SQLServer$v-x64-ENU-Eval.iso"
    if (Test-Path $final) {
        Write-Host "Already present: $final (skipping)"
        continue
    }

    $ssei = Join-Path $work "SQL$v-SSEI-Eval.exe"
    Write-Host "Downloading installer from $($sources[$v])"
    Invoke-WebRequest -Uri $sources[$v] -OutFile $ssei -UseBasicParsing

    $sig = Get-AuthenticodeSignature -FilePath $ssei
    $signer = $sig.SignerCertificate.Subject
    if ($sig.Status -ne 'Valid' -or $signer -notmatch 'O=Microsoft Corporation') {
        Remove-Item $ssei -Force
        throw "Signature check failed for SQL $v installer: status=$($sig.Status) signer=$signer"
    }
    Write-Host "Signature OK: $($sig.Status) / $($signer -replace ',.*$','')"

    $tmp = Join-Path $MediaPath "_download_$v"
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    Write-Host "Downloading ISO media (about 1-1.5 GB, several minutes)..."
    # Some SSEI builds reject optional switches; try the full set first, then the minimal set.
    $argSets = @(
        @('/ACTION=Download', "/MEDIAPATH=`"$tmp`"", '/MEDIATYPE=ISO', '/LANGUAGE=en-US', '/QUIET', '/HIDEPROGRESSBAR'),
        @('/ACTION=Download', "/MEDIAPATH=`"$tmp`"", '/MEDIATYPE=ISO', '/QUIET')
    )
    $iso = $null
    foreach ($a in $argSets) {
        Write-Host "Running: $(Split-Path $ssei -Leaf) $($a -join ' ')"
        $p = Start-Process -FilePath $ssei -Wait -PassThru -ArgumentList $a
        Write-Host "SSEI exit code: $($p.ExitCode)"
        $iso = Get-ChildItem -Path $tmp -Filter '*.iso' -Recurse | Select-Object -First 1
        if ($p.ExitCode -eq 0 -and $iso) { break }
    }
    if (-not $iso) {
        # Collect the installer's own logs (%TEMP%\SSEI) next to the transcript
        $sseiLogs = Join-Path $env:TEMP 'SSEI'
        if (Test-Path $sseiLogs) {
            Copy-Item -Path $sseiLogs -Destination (Join-Path $logDir "SSEI-$v-$stamp") -Recurse -Force
            Write-Host "SSEI logs copied to $(Join-Path $logDir "SSEI-$v-$stamp")"
        }
        Write-Warning "SSEI media download failed for SQL $v. Folder: $tmp"
        continue
    }

    Move-Item -Path $iso.FullName -Destination $final
    Remove-Item -Path $tmp -Recurse -Force
    $hash = (Get-FileHash -Path $final -Algorithm SHA256).Hash
    Add-Content -Path $sumFile -Value "$hash  $(Split-Path $final -Leaf)"
    Write-Host ("Saved {0} ({1:N2} GB)" -f $final, ((Get-Item $final).Length / 1GB)) -ForegroundColor Green
}

Write-Host "`n=== $MediaPath ===" -ForegroundColor Cyan
Get-ChildItem $MediaPath -Filter *.iso | ForEach-Object { '{0,-45} {1,8:N2} GB' -f $_.Name, ($_.Length / 1GB) }
if (Test-Path $sumFile) { Write-Host ''; Get-Content $sumFile }
Stop-Transcript | Out-Null
