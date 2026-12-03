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

    Edition note: 2019 = Evaluation media, 2022 = Developer media (see $sources). Both can
    install Developer edition with the Developer product key (decided in Phase 4).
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

# 2019: Evaluation Center link (works, 2026-12-03).
# 2022: the Evaluation Center link (fwlink 2215202) serves an SSEI that now refuses to run
#       ("This version of the installer is no longer supported"); the Developer SSEI on
#       download.microsoft.com (target of aka.ms/sqlserver2022developer) is current.
$sources = @{
    '2019' = @{ Url = 'https://go.microsoft.com/fwlink/?linkid=866664&clcid=0x409&culture=en-us&country=us'; Edition = 'Eval' }
    '2022' = @{ Url = 'https://download.microsoft.com/download/c/c/9/cc9c6797-383c-4b24-8920-dc057c1de9d3/SQL2022-SSEI-Dev.exe'; Edition = 'Dev' }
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
    $src = $sources[$v]
    $final = Join-Path $MediaPath "SQLServer$v-x64-ENU-$($src.Edition).iso"
    if (Test-Path $final) {
        Write-Host "Already present: $final (skipping)"
        continue
    }

    # A previous, aborted run can leave an SSEI process behind; a new SSEI then refuses to start
    # ("Another instance of this application is already running").
    $stale = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "SQL$v-SSEI-*" })
    if ($stale.Count -gt 0) {
        Write-Host "Stopping stale installer process(es): $(($stale | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ', ')"
        $stale | Stop-Process -Force
        Start-Sleep -Seconds 2
    }
    $ssei = Join-Path $work "SQL$v-SSEI-$($src.Edition).exe"
    Write-Host "Downloading installer from $($src.Url)"
    Invoke-WebRequest -Uri $src.Url -OutFile $ssei -UseBasicParsing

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
