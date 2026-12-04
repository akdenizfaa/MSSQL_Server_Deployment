#Requires -Version 5.1
<#
.SYNOPSIS
    Post-install configuration and verification (IN-101 .. IN-118). Called by win_powershell.
.DESCRIPTION
    Connects to the local instance with Windows authentication as the automation account
    (sysadmin by decision 2026-12-04) - no SQL password travels in this step.

    Changes (idempotent, ShouldProcess):
      IN-109  sa login (SID 0x01) renamed to <SaNewName>
    Verifies:
      IN-101  version = CU / RTM build selected in Phase 3
      IN-102  edition contains the expected edition (lab: Developer)
      IN-103  server collation = requested
      IN-104  authentication = Mixed
      IN-105  sysadmin members include DBA group + automation login
      IN-106  Engine service: gMSA, Automatic, Running
      IN-107  Agent service: gMSA, Automatic, Running
      IN-108  Integration Services service: gMSA, Automatic, Running (if installed)
      IN-110  instant file initialization enabled for the engine service account
      IN-111  default data / log / backup paths = D / L / D standard
      IN-112  tempdb files on the tempdb drive
      IN-118  collation list of this version (sys.fn_helpcollations) returned as data
.PARAMETER PolicyJson
    { instance_name, expected_build, expected_edition, collation, service_account, sysadmins[],
      sa_new_name, is_service, dirs{} }
#>
[CmdletBinding(SupportsShouldProcess)]
param ([Parameter(Mandatory)][string]$PolicyJson)

$ErrorActionPreference = 'Stop'
$p = $PolicyJson | ConvertFrom-Json
$checks = [System.Collections.Generic.List[object]]::new()
$facts = [ordered]@{}
$state = @{ changed = $false }

function Add-Check {
    param ([string]$Id, [string]$Name, [string]$Status, [string]$Expected, [string]$Actual, [string]$Message = '')
    $checks.Add([ordered]@{ id = $Id; name = $Name; status = $Status; expected = $Expected; actual = $Actual; message = $Message })
}
function Test-Equal ([string]$a, [string]$b) { $a.TrimEnd('\') -ieq $b.TrimEnd('\') }

$server = if ($p.instance_name -eq 'MSSQLSERVER') { '.' } else { ".\$($p.instance_name)" }
$conn = New-Object System.Data.SqlClient.SqlConnection "Server=$server;Database=master;Integrated Security=SSPI;Connect Timeout=30;Application Name=sql_install"

function Invoke-Sql ([string]$Query) {
    $cmd = $conn.CreateCommand()
    $cmd.CommandText = $Query
    $cmd.CommandTimeout = 120
    $t = New-Object System.Data.DataTable
    $t.Load($cmd.ExecuteReader())
    return , $t
}

try {
    # Engine service must be running. Automatic + Stopped (e.g. after the post-setup reboot) -> start it
    # and wait; Manual/Disabled is left alone (a DBA may have stopped it on purpose).
    $engine = if ($p.instance_name -eq 'MSSQLSERVER') { 'MSSQLSERVER' } else { "MSSQL`$$($p.instance_name)" }
    $bootTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    $w = Get-CimInstance Win32_Service -Filter "Name='$engine'"
    $startNote = ''
    if ($w -and $w.StartMode -eq 'Auto' -and $w.State -ne 'Running') {
        if ($PSCmdlet.ShouldProcess($engine, 'Start service')) {
            try {
                Start-Service -Name $engine -ErrorAction Stop
                (Get-Service -Name $engine).WaitForStatus('Running', [TimeSpan]::FromSeconds(120))
                $state.changed = $true
                $startNote = "service was $($w.State) after boot -> started"
            } catch {
                $startNote = "start failed: $($_.Exception.GetBaseException().Message)"
            }
        }
    }

    # Engine may still be starting right after setup / reboot
    $opened = $false
    $lastErr = ''
    for ($i = 0; $i -lt 18 -and -not $opened; $i++) {
        try { $conn.Open(); $opened = $true } catch { $lastErr = $_.Exception.GetBaseException().Message; Start-Sleep -Seconds 10 }
    }
    if (-not $opened) {
        # Diagnostics so nobody has to log on to the server: engine service + last ERRORLOG lines
        $w = Get-CimInstance Win32_Service -Filter "Name='$engine'"
        $svcInfo = if ($w) { "$engine $($w.State)/$($w.StartMode) as $($w.StartName) exit=$($w.ExitCode)/$($w.ServiceSpecificExitCode) $startNote" } else { "$engine not found" }
        # Service Control Manager events for this service since boot (logon failure 7038/7041, start failure 7000/7024...)
        $scm = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = $bootTime } -ErrorAction SilentlyContinue |
            Where-Object { ($_.Level -le 3) -and (($_.Message -match [regex]::Escape($engine)) -or ($_.Message -match 'SQL Server \(')) } |
            Select-Object -First 3 | ForEach-Object { "[$($_.Id)] $(($_.Message -replace '\s+', ' ').Substring(0, [math]::Min(220, ($_.Message -replace '\s+', ' ').Length)))" })
        $log = ''
        # ERRORLOG lives under the system DB root (INSTALLSQLDATADIR, D:) - look there first
        $logDir = @("$($p.dirs.system_root)", 'C:\Program Files\Microsoft SQL Server') | ForEach-Object {
            Get-ChildItem $_ -Directory -Filter "MSSQL*.$($p.instance_name)" -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.FullName 'MSSQL\Log\ERRORLOG' } } | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($logDir) { $log = (Get-Content $logDir -Tail 6 -ErrorAction SilentlyContinue | ForEach-Object { $_.Substring([math]::Min(23, $_.Length)).Trim() }) -join ' | ' }
        Add-Check 'IN-100' 'Connect to instance' 'FAIL' "$server (Windows auth)" "cannot connect: $lastErr" `
            "Servis: $svcInfo. SCM: $(if ($scm) { $scm -join ' | ' } else { 'kayıt yok' }). ERRORLOG ($logDir): $(if ($log) { $log } else { 'bulunamadı' })"
        return
    }
    Add-Check 'IN-100' 'Connect to instance' 'PASS' "$server (Windows auth)" "as $env:USERDOMAIN\$env:USERNAME" $startNote

    $sp = (Invoke-Sql @"
SELECT CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(64)) AS v, CAST(SERVERPROPERTY('Edition') AS nvarchar(128)) AS e,
       CAST(SERVERPROPERTY('Collation') AS nvarchar(128)) AS c, CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int) AS w,
       CAST(SERVERPROPERTY('ProductUpdateLevel') AS nvarchar(32)) AS u
"@).Rows[0]
    $facts.version = [string]$sp.v; $facts.edition = [string]$sp.e; $facts.collation = [string]$sp.c

    # IN-101 version
    $ok = [version]$sp.v -eq [version]$p.expected_build
    Add-Check 'IN-101' 'Product version' $(if ($ok) { 'PASS' } else { 'FAIL' }) $p.expected_build "$($sp.v) $($sp.u)" `
        $(if (-not $ok) { 'Seçilen CU kurulmamış (slipstream). Setup loglarını kontrol edin.' } else { '' })
    # IN-102 edition
    if ($p.expected_edition) {
        $ok = ([string]$sp.e) -match [regex]::Escape($p.expected_edition)
        Add-Check 'IN-102' 'Edition' $(if ($ok) { 'PASS' } else { 'FAIL' }) "*$($p.expected_edition)*" $sp.e
    } else {
        Add-Check 'IN-102' 'Edition' 'INFO' '-' $sp.e
    }
    # IN-103 collation
    $ok = ([string]$sp.c) -ceq $p.collation
    Add-Check 'IN-103' 'Server collation' $(if ($ok) { 'PASS' } else { 'FAIL' }) $p.collation $sp.c
    # IN-104 mixed mode
    Add-Check 'IN-104' 'Authentication mode' $(if ([int]$sp.w -eq 0) { 'PASS' } else { 'FAIL' }) 'Mixed' $(if ([int]$sp.w -eq 0) { 'Mixed' } else { 'Windows only' })

    # IN-105 sysadmins
    $members = @((Invoke-Sql "SELECT m.name FROM sys.server_role_members rm JOIN sys.server_principals r ON r.principal_id = rm.role_principal_id JOIN sys.server_principals m ON m.principal_id = rm.member_principal_id WHERE r.name = 'sysadmin'").Rows | ForEach-Object { [string]$_.name })
    $missing = @($p.sysadmins | Where-Object { $members -notcontains $_ })
    Add-Check 'IN-105' 'sysadmin members' $(if ($missing) { 'FAIL' } else { 'PASS' }) ($p.sysadmins -join ', ') ($members -join ', ') `
        $(if ($missing) { "Eksik: $($missing -join ', ')" } else { '' })

    # IN-109 rename sa (SID 0x01 is always the original sa)
    $saName = [string](Invoke-Sql "SELECT name FROM sys.server_principals WHERE sid = 0x01").Rows[0].name
    if ($saName -eq $p.sa_new_name) {
        Add-Check 'IN-109' 'sa renamed' 'PASS' $p.sa_new_name $saName
    } elseif ($PSCmdlet.ShouldProcess("login $saName", "Rename to $($p.sa_new_name)")) {
        $null = Invoke-Sql "ALTER LOGIN [$($saName.Replace(']', ']]'))] WITH NAME = [$($p.sa_new_name.Replace(']', ']]'))];"
        $state.changed = $true
        Add-Check 'IN-109' 'sa renamed' 'PASS' $p.sa_new_name "$saName -> $($p.sa_new_name)"
    } else {
        Add-Check 'IN-109' 'sa renamed' 'SKIPPED' $p.sa_new_name "$saName (check mode)"
    }

    # IN-106..108 services
    $svcNames = if ($p.instance_name -eq 'MSSQLSERVER') { @('MSSQLSERVER', 'SQLSERVERAGENT') } else { @("MSSQL`$$($p.instance_name)", "SQLAgent`$$($p.instance_name)") }
    $list = @(@('IN-106', 'Engine service', $svcNames[0], 'engine'), @('IN-107', 'Agent service', $svcNames[1], 'agent'), @('IN-108', 'Integration Services service', $p.is_service, 'is'))
    $delayed = @($p.delayed_start)

    # IN-113 Automatic (Delayed Start) for the configured services (setup cannot set it)
    foreach ($s in $list) {
        $w = Get-CimInstance Win32_Service -Filter "Name='$($s[2])'"
        if (-not $w) { continue }
        $want = $delayed -contains $s[3]
        $is = [bool]$w.DelayedAutoStart
        if ($want -ne $is -and $PSCmdlet.ShouldProcess($s[2], "Start type -> $(if ($want) { 'delayed-auto' } else { 'auto' })")) {
            $out = & sc.exe config $s[2] start= $(if ($want) { 'delayed-auto' } else { 'auto' }) 2>&1
            if ($LASTEXITCODE -eq 0) { $state.changed = $true; $is = $want } else { $facts["sc_$($s[3])"] = ($out -join ' ') }
        }
        Add-Check 'IN-113' "Start type: $($s[2])" $(if ($want -eq $is) { 'PASS' } else { 'FAIL' }) `
            $(if ($want) { 'Automatic (Delayed Start)' } else { 'Automatic' }) $(if ($is) { 'Automatic (Delayed Start)' } else { 'Automatic' })
    }

    foreach ($s in $list) {
        $w = Get-CimInstance Win32_Service -Filter "Name='$($s[2])'"
        if (-not $w) {
            Add-Check $s[0] $s[1] $(if ($s[0] -eq 'IN-108') { 'INFO' } else { 'FAIL' }) "$($p.service_account), Auto, Running" "$($s[2]) not installed"
            continue
        }
        $note = ''
        if ($w.StartMode -eq 'Auto' -and $w.State -ne 'Running' -and $PSCmdlet.ShouldProcess($s[2], 'Start service')) {
            # Agent / SSIS do not always come up after the post-setup reboot when the engine was late
            try {
                Start-Service -Name $s[2] -ErrorAction Stop
                (Get-Service -Name $s[2]).WaitForStatus('Running', [TimeSpan]::FromSeconds(60))
                $state.changed = $true
                $note = "was $($w.State) -> started"
            } catch { $note = "start failed: $($_.Exception.GetBaseException().Message)" }
            $w = Get-CimInstance Win32_Service -Filter "Name='$($s[2])'"
        }
        $ok = (Test-Equal $w.StartName $p.service_account) -and $w.StartMode -eq 'Auto' -and $w.State -eq 'Running'
        Add-Check $s[0] $s[1] $(if ($ok) { 'PASS' } else { 'FAIL' }) "$($p.service_account), Auto, Running" "$($w.StartName), $($w.StartMode), $($w.State)" $note
    }

    # IN-110 instant file initialization
    $ifi = [string](Invoke-Sql "SELECT TOP 1 instant_file_initialization_enabled AS i FROM sys.dm_server_services WHERE servicename LIKE 'SQL Server (%'").Rows[0].i
    Add-Check 'IN-110' 'Instant file initialization' $(if ($ifi -eq 'Y') { 'PASS' } else { 'WARN' }) 'Y' $ifi

    # IN-111 default paths
    $paths = (Invoke-Sql "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(260)) AS d, CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS nvarchar(260)) AS l, CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS nvarchar(260)) AS b").Rows[0]
    $ok = (Test-Equal $paths.d $p.dirs.user_data) -and (Test-Equal $paths.l $p.dirs.user_log) -and (Test-Equal $paths.b $p.dirs.backup)
    Add-Check 'IN-111' 'Default data/log/backup paths' $(if ($ok) { 'PASS' } else { 'FAIL' }) "$($p.dirs.user_data) | $($p.dirs.user_log) | $($p.dirs.backup)" "$($paths.d) | $($paths.l) | $($paths.b)"

    # IN-112 tempdb on tempdb drive; system DBs on data drive
    $files = @((Invoke-Sql "SELECT DB_NAME(database_id) AS db, physical_name AS f FROM sys.master_files WHERE database_id IN (1,2,3,4)").Rows)
    $td = ([string]$p.dirs.tempdb_data).Substring(0, 1)
    $sd = ([string]$p.dirs.system_root).Substring(0, 1)
    $badT = @($files | Where-Object { $_.db -eq 'tempdb' -and -not ([string]$_.f).StartsWith("${td}:", 'OrdinalIgnoreCase') })
    $badS = @($files | Where-Object { $_.db -ne 'tempdb' -and -not ([string]$_.f).StartsWith("${sd}:", 'OrdinalIgnoreCase') })
    $tcount = @($files | Where-Object { $_.db -eq 'tempdb' }).Count
    Add-Check 'IN-112' 'System DB / tempdb placement' $(if ($badT -or $badS) { 'FAIL' } else { 'PASS' }) "system ${sd}:, tempdb ${td}:" `
        "tempdb files=$tcount; misplaced=$((@($badT) + @($badS) | ForEach-Object { $_.f }) -join ',')"

    # IN-118 collation list (data for files/collations/<ver>.txt)
    $facts.collations = @((Invoke-Sql "SELECT name FROM sys.fn_helpcollations() ORDER BY name").Rows | ForEach-Object { [string]$_.name })
    Add-Check 'IN-118' 'Collation list exported' 'INFO' '-' "$($facts.collations.Count) collations"
}
finally {
    if ($conn.State -eq 'Open') { $conn.Close() }
    $Ansible.Changed = $state.changed
    $Ansible.Result = @{ checks = @($checks); facts = $facts }
}
