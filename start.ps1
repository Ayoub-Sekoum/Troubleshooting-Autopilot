
<#PSScriptInfo

.VERSION 0.7.0  BETA

.GUID 4a9e2d7b-3f81-4c62-b5a9-8e1d0f3c7a25

.AUTHOR Project Meteora DevOps Team

.COMPANYNAME

.COPYRIGHT

.TAGS Autopilot Intune MDM Diagnostics Troubleshooting Windows Enrollment IME DeviceManagement

.LICENSEURI https://opensource.org/licenses/MIT

.PROJECTURI https://github.com/okieselbach/Autopilot-Monitor

.ICONURI

.EXTERNALMODULEDEPENDENCIES 

.REQUIREDSCRIPTS

.EXTERNALSCRIPTDEPENDENCIES

.RELEASENOTES
v1.0.0 (2026-02-24) - Initial release Project Meteora. Local Autopilot diagnostics based on AutopilotMonitor by okieselbach.

.PRIVATEDATA

#>

<#
.SYNOPSIS
    Advanced diagnostic script for Project Meteora - Windows Autopilot & Intune.

.DESCRIPTION
    COMPLETELY LOCAL diagnostic tool for Project Meteora.
    Based on the logic of the 'Autopilot-Monitor' repository by okieselbach.
    Does NOT perform ANY network calls. Works entirely on registry,
    local WMI, filesystem, and Scheduled Task.

    Reference sources in the repository:
    - EnrollmentTracker.cs     : Logic for v1/v2 detection, SecureBoot, BitLocker, AAD Join
    - Constants.cs             : Paths, Scheduled Task name, folders
    - BuiltInImeLogPatterns.cs : RegEx for advanced IME log parsing
    - Install-AutopilotMonitor.ps1 : Pre-flight threshold 120 min, HasProvisioningCompleted

.PARAMETER LogOnly
    If specified, suppresses console output and writes only to the log file.

.PARAMETER SkipImeDeepScan
    If specified, skips the deep analysis of IME logs (faster).

.EXAMPLE
    .\start.ps1
    .\start.ps1 -SkipImeDeepScan

.NOTES
    Author  : Project Meteora - DevOps Team
    Version : 1.0.0
    Requires: PowerShell 7.0+, run as Administrator.
#>

[CmdletBinding()]
param(
    [switch]$LogOnly,
    [switch]$SkipImeDeepScan
)

# Auto-launcher: if the script is started from PS5, it relaunches in pwsh (PS7)
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    $pwsh    = if ($pwshCmd) { $pwshCmd.Source } else { $null }
    if (-not $pwsh) {
        Write-Warning 'PowerShell 7 not found. Install pwsh from: https://aka.ms/PSWindows'
        exit 1
    }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    if ($PSBoundParameters['LogOnly'])         { $argList += '-LogOnly' }
    if ($PSBoundParameters['SkipImeDeepScan']) { $argList += '-SkipImeDeepScan' }
    Start-Process -FilePath $pwsh -ArgumentList $argList -Wait -NoNewWindow
    exit
}

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ==============================================================================
# SECTION 1: CONSTANTS - Derived from Constants.cs and Install-AutopilotMonitor.ps1
# ==============================================================================

# Agent base path (Constants.cs: AgentDataDirectory)
$AGENT_BASE_PATH = "$env:ProgramData\AutopilotMonitor"
$AGENT_BIN_PATH = "$AGENT_BASE_PATH\Agent"
$AGENT_LOG_PATH = "$AGENT_BASE_PATH\Logs"
$AGENT_STATE_PATH = "$AGENT_BASE_PATH\State"
$AGENT_SPOOL_PATH = "$AGENT_BASE_PATH\Spool"

# Scheduled Task Name (Constants.cs: ScheduledTaskName)
$SCHEDULED_TASK_NAME = "AutopilotMonitor-Agent"

# IME Log (EnrollmentTracker.cs: DefaultImeLogFolder)
$IME_LOG_FOLDER = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"

# Meteora diagnostic log file
$METEORA_LOG_FILE = "$AGENT_LOG_PATH\Meteora_Diagnostic.log"

# OS freshness threshold in minutes (Install-AutopilotMonitor.ps1: MaxOsAgeMinutes = 120)
$MAX_OS_AGE_MINUTES = 120

# Registry keys - Autopilot (EnrollmentTracker.cs: DetectEnrollmentTypeStatic)
$REG_AUTOPILOT_SETTINGS = "HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotSettings"
$REG_AUTOPILOT_POLICY = "HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotPolicyCache"

# Registry key - ESP Tracking (Install-AutopilotMonitor.ps1)
$REG_ESP_TRACKING = "HKLM:\SOFTWARE\Microsoft\Windows\Autopilot\EnrollmentStatusTracking\Device\Setup"

# Registry keys - MDM Enrollment (Install-AutopilotMonitor.ps1)
$REG_MDM_ENROLLMENTS = "HKLM:\SOFTWARE\Microsoft\Enrollments"

# Registry keys - Secure Boot (EnrollmentTracker.cs: CollectSecureBootStatus)
$REG_SECURE_BOOT = "HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State"

# Registry keys - AAD Join (EnrollmentTracker.cs: CollectAadJoinStatus)
$REG_AAD_JOIN = "HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo"

# Registry key - OS (EnrollmentTracker.cs: RegKeyWindowsCurrentVersion)
$REG_WINDOWS_VERSION = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion"

# ==============================================================================
# SECTION 2: COLORED LOGGING ENGINE
# ==============================================================================

# Ensures the log folder exists before writing
$null = New-Item -Path $AGENT_LOG_PATH -ItemType Directory -Force -ErrorAction SilentlyContinue

function Write-DiagnosticEntry {
    <#
    .SYNOPSIS
        Writes a diagnostic message to console (with colors) and to the log file.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('Success', 'Warning', 'Error', 'Info', 'Header', 'Detail')]
        [string]$Level = 'Info'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $logEntry = "[$timestamp] [$Level] $Message"

    $iconMap = @{
        Success = [char]0x2713  # ✓
        Warning = [char]0x26A0  # ⚠
        Error   = [char]0x2717  # ✗
        Info    = [char]0x25CF  # ●
        Header  = [char]0x25B8  # ▸
        Detail  = [char]0x00B7  # ·
    }
    $colorMap = @{
        Success = 'Green'
        Warning = 'Yellow'
        Error   = 'Red'
        Info    = 'Cyan'
        Header  = 'Magenta'
        Detail  = 'DarkGray'
    }

    if (-not $LogOnly) {
        $icon = $iconMap[$Level]
        $color = $colorMap[$Level]
        Write-Host "  $icon " -NoNewline -ForegroundColor $color
        Write-Host $Message   -ForegroundColor $color
    }

    Add-Content -Path $METEORA_LOG_FILE -Value $logEntry -ErrorAction SilentlyContinue
}

function Write-SectionHeader {
    <#
    .SYNOPSIS
        Prints a section header with box-drawing borders.
    #>
    param([string]$Title)

    $border = [string][char]0x2550 * 68
    $inner = "  $([char]0x25C8)  $Title"
    $pad = 68 - $inner.Length
    $padStr = ' ' * [Math]::Max(0, $pad)
    $tl = [char]0x2554; $tr = [char]0x2557
    $bl = [char]0x255A; $br = [char]0x255D
    $vb = [char]0x2551

    Write-Host ''
    Write-Host "  $tl$border$tr" -ForegroundColor DarkCyan
    Write-Host "  $vb$inner$padStr$vb" -ForegroundColor White
    Write-Host "  $bl$border$br" -ForegroundColor DarkCyan
    Write-Host ''

    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Add-Content -Path $METEORA_LOG_FILE -Value "[$ts] [Header] >> $Title" -ErrorAction SilentlyContinue
}

# ==============================================================================
# SECTION 3: PREREQUISITES VERIFICATION
# ==============================================================================

function Test-AdminPrivileges {
    <#
    .SYNOPSIS
        Verifies that the script is running with Administrator privileges.
    #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ==============================================================================
# SECTION 4: AUTOPILOT VERSION DETECTION
# Logic from: EnrollmentTracker.cs - DetectEnrollmentTypeStatic()
# ==============================================================================

function Get-AutopilotEnrollmentType {
    <#
    .SYNOPSIS
        Detects if the device is configured for Autopilot v1 (Classic ESP)
        or v2 (Windows Device Preparation - WDP).

    .DESCRIPTION
        Reads values from registry HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotSettings.
        - CloudAssignedDeviceRegistration = 2 => WDP (v2)
        - CloudAssignedEspEnabled = 0          => WDP (v2, no ESP)
        - Otherwise                            => Classic ESP (v1)
    #>
    Write-SectionHeader "AUTOPILOT VERSION DETECTION"

    try {
        if (-not (Test-Path $REG_AUTOPILOT_SETTINGS)) {
            Write-DiagnosticEntry "AutopilotSettings key not found - device might not be Autopilot." -Level Warning
            return 'unknown'
        }

        $settings = Get-ItemProperty -Path $REG_AUTOPILOT_SETTINGS -ErrorAction Stop
        $deviceReg = $settings.PSObject.Properties['CloudAssignedDeviceRegistration']?.Value
        $espEnabled = $settings.PSObject.Properties['CloudAssignedEspEnabled']?.Value

        Write-DiagnosticEntry "CloudAssignedDeviceRegistration : $deviceReg"  -Level Detail
        Write-DiagnosticEntry "CloudAssignedEspEnabled          : $espEnabled" -Level Detail

        # Classification logic from EnrollmentTracker.cs
        if ($deviceReg -eq 2) {
            Write-DiagnosticEntry "Enrollment Type: Autopilot v2 (Windows Device Preparation - WDP)" -Level Success
            Write-DiagnosticEntry "Note: WDP does not use ESP. The AccountSetup phase is handled differently." -Level Info
            return 'v2'
        }

        if ($espEnabled -eq 0) {
            Write-DiagnosticEntry "Enrollment Type: Autopilot v2 (WDP - ESP explicitly disabled)" -Level Success
            return 'v2'
        }

        Write-DiagnosticEntry "Enrollment Type: Autopilot v1 (Classic ESP)" -Level Success
        return 'v1'
    }
    catch {
        Write-DiagnosticEntry "Error reading AutopilotSettings: $($_.Exception.Message)" -Level Error
        return 'unknown'
    }
}

function Get-AutopilotProfileInfo {
    <#
    .SYNOPSIS
        Reads key values from the Autopilot profile cache for diagnostic context.
        Corresponds to: EnrollmentTracker.cs - CollectAutopilotProfile()
    #>
    try {
        if (Test-Path $REG_AUTOPILOT_POLICY) {
            $cache = Get-ItemProperty -Path $REG_AUTOPILOT_POLICY -ErrorAction Stop
            $profileName = $cache.CloudAssignedTenantDomain ?? $cache.TenantDomain ?? 'N/D'
            $tenantId = $cache.CloudAssignedTenantId ?? 'N/D'
            Write-DiagnosticEntry "Autopilot Profile Tenant : $profileName" -Level Detail
            Write-DiagnosticEntry "Tenant ID               : $tenantId"     -Level Detail
        }
        else {
            Write-DiagnosticEntry "AutopilotPolicyCache not found in registry." -Level Warning
        }
    }
    catch {
        Write-DiagnosticEntry "Unable to read AutopilotPolicyCache: $($_.Exception.Message)" -Level Warning
    }
}

# ==============================================================================
# SECTION 5: PRE-FLIGHT ANALYSIS
# Logic from: Install-AutopilotMonitor.ps1 (lines 84-125)
# ==============================================================================

function Invoke-PreflightAnalysis {
    <#
    .SYNOPSIS
        Verifies if the device is in a freshly provisioned state based on
        the 120-minute threshold from OS installation.
        Also checks if HasProvisioningCompleted = 1 (enrollment already finished).
    #>
    Write-SectionHeader "DEVICE PRE-FLIGHT ANALYSIS"

    # -- CHECK 1: Operating System Age ---------------------------------
    try {
        $osInfo = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $osInstallDate = $osInfo.InstallDate
        $osAge = (Get-Date) - $osInstallDate
        $osAgeMinutesRound = [int][Math]::Round($osAge.TotalMinutes)

        Write-DiagnosticEntry "OS Install Date : $osInstallDate" -Level Detail
        Write-DiagnosticEntry "OS Age          : ${osAgeMinutesRound} minutes (threshold: ${MAX_OS_AGE_MINUTES} min)" -Level Detail

        if ($osAge.TotalMinutes -gt $MAX_OS_AGE_MINUTES) {
            Write-DiagnosticEntry "OS installed ${osAgeMinutesRound}m ago - EXCEEDS threshold. Device NOT freshly provisioned." -Level Warning
            Write-DiagnosticEntry "Note: This might be an old image or re-flash. The bootstrap agent would skip installation." -Level Warning
        }
        else {
            Write-DiagnosticEntry "OS installed ${osAgeMinutesRound}m ago - within threshold. Device freshly provisioned." -Level Success
        }
    }
    catch {
        Write-DiagnosticEntry "Unable to determine OS install date: $($_.Exception.Message)" -Level Error
    }

    # -- CHECK 2: HasProvisioningCompleted (enrollment already finished?) -------
    try {
        $hasCompleted = $null

        if (Test-Path $REG_ESP_TRACKING) {
            $espProps = Get-ItemProperty -Path $REG_ESP_TRACKING -ErrorAction SilentlyContinue
            $hasCompleted = $espProps.HasProvisioningCompleted
        }

        if ($hasCompleted -eq 1) {
            Write-DiagnosticEntry "WARNING: HasProvisioningCompleted = 1" -Level Warning
            Write-DiagnosticEntry "Autopilot enrollment appears ALREADY COMPLETED on this device." -Level Warning
            Write-DiagnosticEntry "According to Install-AutopilotMonitor.ps1 logic, bootstrap would stop here (exit 0)." -Level Info
            Write-DiagnosticEntry "Diagnostic termination as per repository expected behavior." -Level Info
            # We don't exit here to avoid blocking the rest of the diagnostics,
            # but we clearly signal the state as required.
            return $true  # Signals that enrollment is completed
        }
        elseif ($null -eq $hasCompleted) {
            Write-DiagnosticEntry "HasProvisioningCompleted: NOT FOUND - Enrollment in progress or not an Autopilot device." -Level Info
        }
        else {
            Write-DiagnosticEntry "HasProvisioningCompleted = $hasCompleted - Enrollment not yet completed." -Level Success
        }
    }
    catch {
        Write-DiagnosticEntry "Error reading ESP Tracking registry: $($_.Exception.Message)" -Level Error
    }

    # -- CHECK 3: MDM Enrollment Status --------------------------------------
    try {
        $mdmEnrolled = $false

        if (Test-Path $REG_MDM_ENROLLMENTS) {
            $enrollmentKeys = Get-ChildItem -Path $REG_MDM_ENROLLMENTS -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^[0-9A-Fa-f\-]{36}$' }

            foreach ($entry in $enrollmentKeys) {
                $providerID = try {
                    (Get-ItemProperty -Path $entry.PSPath -Name 'ProviderID' -ErrorAction Stop).ProviderID
                }
                catch { $null }
                if ($providerID) {
                    $mdmEnrolled = $true
                    Write-DiagnosticEntry "MDM Enrollment found: ProviderID=$providerID (ID=$($entry.PSChildName))" -Level Success
                    break
                }
            }
        }

        if (-not $mdmEnrolled) {
            Write-DiagnosticEntry "No active MDM enrollment found in registry." -Level Warning
        }
    }
    catch {
        Write-DiagnosticEntry "Error verifying MDM enrollment: $($_.Exception.Message)" -Level Error
    }

    return $false  # Enrollment not yet completed
}

# ==============================================================================
# SECTION 6: IME LOG ANALYSIS - DEEP SCAN
# Patterns from: BuiltInImeLogPatterns.cs
# ==============================================================================

function Invoke-ImeLogDeepScan {
    <#
    .SYNOPSIS
        Deep analysis of IME logs using RegEx extracted from BuiltInImeLogPatterns.cs.
        Identifies decryption errors, download errors, timeouts, and unmapped exit codes.
    #>
    Write-SectionHeader "IME LOG ANALYSIS (DEEP SCAN)"

    if (-not (Test-Path $IME_LOG_FOLDER)) {
        Write-DiagnosticEntry "IME log folder not found: $IME_LOG_FOLDER" -Level Warning
        Write-DiagnosticEntry "Verify that IntuneManagementExtension is installed." -Level Warning
        return
    }

    # Retrieve IME log files sorted by date (newest first)
    $imeLogFiles = Get-ChildItem -Path $IME_LOG_FOLDER -Filter "IntuneManagementExtension*.log" -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending

    if ($imeLogFiles.Count -eq 0) {
        Write-DiagnosticEntry "No IME log files found in $IME_LOG_FOLDER" -Level Warning
        return
    }

    Write-DiagnosticEntry "IME log files found: $($imeLogFiles.Count)" -Level Info
    Write-DiagnosticEntry "Analyzing most recent file: $($imeLogFiles[0].Name)" -Level Detail

    # Read the most recent log (and the previous one if available)
    $logsToScan = $imeLogFiles | Select-Object -First 2
    $allLines = foreach ($logFile in $logsToScan) {
        try {
            Get-Content -Path $logFile.FullName -ErrorAction Stop
        }
        catch {
            Write-DiagnosticEntry "Unable to read $($logFile.Name): $($_.Exception.Message)" -Level Warning
        }
    }

    if (-not $allLines) {
        Write-DiagnosticEntry "No lines read from IME logs." -Level Warning
        return
    }

    Write-DiagnosticEntry "Total lines analyzed: $($allLines.Count)" -Level Detail

    # --------------------------------------------------------------------------
    # Error PATTERNS extracted from BuiltInImeLogPatterns.cs
    # The {GUID} placeholder is expanded into the standard GUID RegEx pattern
    # --------------------------------------------------------------------------
    $guidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

    # Structure: PatternId, Description, RegEx, Severity
    $imeErrorPatterns = @(
        @{
            PatternId   = 'IME-DECRYPT-FAILED'
            Description = 'App content decryption error (IME-DECRYPT-FAILED)'
            Regex       = "Decryption is failed for appId ($guidPattern)"
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-ERROR-DOWNLOAD'
            Description = 'App content download error (IME-ERROR-DOWNLOAD)'
            Regex       = '\[Win32App\]\[ReportingManager\] Download state for app with id: (' + $guidPattern + ') has been updated\. Report delta: \{\"EnforcementState\":\{\"OldValue\":\"InProgress\",\"NewValue\":\"ErrorDownloadingContent\"'
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-ERROR-TIMEOUT'
            Description = 'App installation timeout (IME-ERROR-TIMEOUT)'
            Regex       = '\[Win32App\] Installation is timeout'
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-ERROR-UNMAPPED-EXIT'
            Description = 'Exit code not mapped by administrator (IME-ERROR-UNMAPPED-EXIT)'
            Regex       = '\[Win32App\] Admin did NOT set mapping for lpExitCode\W+(\d+) of app\W+(' + $guidPattern + ')'
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-ERROR-ENFORCEMENT'
            Description = 'Application enforcement error'
            Regex       = '\[Win32App\] Setting enforcementState as\W+Error\b'
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-ERROR-NO-CONTENT'
            Description = 'Content not received from service'
            Regex       = "\[Win32App\] Didn't get content info from service"
            Severity    = 'Error'
        },
        @{
            PatternId   = 'IME-DO-TIMEOUT'
            Description = 'DO (Delivery Optimization) timeout for app download'
            Regex       = '\[Win32App DO\] DO download(?=.*?\bnot finished\b)(?=.*?\btimeout\b)'
            Severity    = 'Warning'
        },
        @{
            PatternId   = 'IME-ERROR-REPORT'
            Description = 'Enforcement state transition to error'
            Regex       = '\[Win32App\]\[ReportingManager\] Execution state for app with id: (' + $guidPattern + ') has been updated\. Report delta: \{\"EnforcementState\":\{\"OldValue\":\"(\w+)\",\"NewValue\":\"(\w+)\"'
            Severity    = 'Warning'
        }
    )

    # Informational patterns (not errors) for status summary
    $imeInfoPatterns = @(
        @{
            PatternId   = 'IME-STARTED'
            Description = 'IME agent start detected'
            Regex       = 'EMS Agent Started'
            Severity    = 'Success'
        },
        @{
            PatternId   = 'IME-AGENT-VERSION'
            Description = 'IME agent version'
            Regex       = 'Agent version is: (?<agentVersion>[\d.]+)'
            Severity    = 'Info'
        },
        @{
            PatternId   = 'IME-ESP-PHASE'
            Description = 'ESP phase detected'
            Regex       = '\[Win32App\] (?:In|The) EspPhase: (?<espPhase>\w+)'
            Severity    = 'Info'
        },
        @{
            PatternId   = 'IME-ENFORCEMENT-SUCCESS'
            Description = 'App successfully installed (enforcement Success)'
            Regex       = '\[Win32App\]\[ReportingManager\] Execution state for app with id: (' + $guidPattern + ') has been updated\. Report delta: \{\"EnforcementState\":\{\"OldValue\":\"InProgressDownloadCompleted\",\"NewValue\":\"Success\"'
            Severity    = 'Success'
        }
    )

    $totalContent = $allLines -join "`n"
    $foundErrors = [System.Collections.Generic.List[hashtable]]::new()
    $foundInfo = [System.Collections.Generic.List[hashtable]]::new()

    # -- Analyze error patterns --
    foreach ($pattern in $imeErrorPatterns) {
        $matches = [regex]::Matches($totalContent, $pattern.Regex, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($matches.Count -gt 0) {
            $foundErrors.Add(@{
                    PatternId   = $pattern.PatternId
                    Description = $pattern.Description
                    Count       = $matches.Count
                    Severity    = $pattern.Severity
                    Sample      = ($matches[0].Value -replace '\s+', ' ').Substring(0, [Math]::Min(120, $matches[0].Value.Length))
                })
        }
    }

    # -- Analyze informational patterns --
    foreach ($pattern in $imeInfoPatterns) {
        $matches = [regex]::Matches($totalContent, $pattern.Regex, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if ($matches.Count -gt 0) {
            $value = if ($matches[0].Groups.Count -gt 1) { $matches[0].Groups[1].Value } else { 'yes' }
            $foundInfo.Add(@{
                    PatternId   = $pattern.PatternId
                    Description = $pattern.Description
                    Count       = $matches.Count
                    Value       = $value
                    Severity    = $pattern.Severity
                })
        }
    }

    # -- Output informational results --
    Write-DiagnosticEntry "--- IME Status (Key Events) ---" -Level Info
    if ($foundInfo.Count -eq 0) {
        Write-DiagnosticEntry "No key IME events identified in log." -Level Warning
    }
    else {
        foreach ($item in $foundInfo) {
            $msg = "[$($item.PatternId)] $($item.Description) (occurrences: $($item.Count))"
            if ($item.Value -and $item.Value -ne 'yes') { $msg += " | Value: $($item.Value)" }
            Write-DiagnosticEntry $msg -Level $item.Severity
        }
    }

    # -- Output error results --
    Write-DiagnosticEntry "--- IME Errors Detected ---" -Level Info
    if ($foundErrors.Count -eq 0) {
        Write-DiagnosticEntry "No IME error patterns detected in log. Log clean." -Level Success
    }
    else {
        foreach ($err in $foundErrors) {
            Write-DiagnosticEntry "[$($err.PatternId)] $($err.Description)" -Level $err.Severity
            Write-DiagnosticEntry "  Occurrences: $($err.Count)" -Level Detail
            Write-DiagnosticEntry "  Sample     : $($err.Sample)" -Level Detail
        }
    }

    # Error count for final summary
    return @{
        ErrorCount   = $foundErrors.Count
        WarningCount = ($foundErrors | Where-Object { $_.Severity -eq 'Warning' }).Count
        FoundErrors  = $foundErrors
    }
}

# ==============================================================================
# SECTION 7: AUTOPILOT MONITOR AGENT INTEGRITY CHECK
# Constants from: Constants.cs (AgentDataDirectory, ScheduledTaskName)
# ==============================================================================

function Test-AgentIntegrity {
    <#
    .SYNOPSIS
        Verifies the presence of the agent folder and the status of the Scheduled Task
        'AutopilotMonitor-Agent' as defined in Constants.cs.
    #>
    Write-SectionHeader "AUTOPILOT MONITOR AGENT INTEGRITY CHECK"

    # -- Check agent base folder --
    $baseFolderExists = Test-Path $AGENT_BASE_PATH
    if ($baseFolderExists) {
        Write-DiagnosticEntry "Agent folder found: $AGENT_BASE_PATH" -Level Success
    }
    else {
        Write-DiagnosticEntry "Agent folder NOT found: $AGENT_BASE_PATH" -Level Warning
        Write-DiagnosticEntry "The agent was not installed on this device." -Level Warning
    }

    # -- Check agent executable --
    $agentExePath = Join-Path $AGENT_BIN_PATH "AutopilotMonitor.Agent.exe"
    $agentExeExists = Test-Path $agentExePath

    if ($agentExeExists) {
        $agentInfo = Get-Item $agentExePath
        Write-DiagnosticEntry "Agent executable : $agentExePath" -Level Success
        Write-DiagnosticEntry "Size             : $([Math]::Round($agentInfo.Length / 1KB, 1)) KB | Modified: $($agentInfo.LastWriteTime)" -Level Detail
    }
    else {
        Write-DiagnosticEntry "Agent executable NOT found: $agentExePath" -Level Warning
        Write-DiagnosticEntry "The agent might have self-removed after enrollment completion." -Level Info
    }

    # -- Check bootstrap log --
    $bootstrapLog = Join-Path $AGENT_LOG_PATH "bootstrap_agent.log"
    if (Test-Path $bootstrapLog) {
        $logInfo = Get-Item $bootstrapLog
        $lastLine = (Get-Content $bootstrapLog -Tail 3 -ErrorAction SilentlyContinue) -join ' | '
        Write-DiagnosticEntry "Bootstrap log found: $bootstrapLog ($([Math]::Round($logInfo.Length / 1KB, 1)) KB)" -Level Success
        Write-DiagnosticEntry "Last lines: $lastLine" -Level Detail
    }
    else {
        Write-DiagnosticEntry "Bootstrap log not found ($bootstrapLog)." -Level Warning
    }

    # -- Check Spool folder --
    if (Test-Path $AGENT_SPOOL_PATH) {
        $spoolItems = (Get-ChildItem $AGENT_SPOOL_PATH -ErrorAction SilentlyContinue).Count
        Write-DiagnosticEntry "Spool folder: $spoolItems offline files in queue." -Level $(if ($spoolItems -gt 0) { 'Warning' } else { 'Success' })
    }

    # -- Check Scheduled Task (Constants.cs: ScheduledTaskName = "AutopilotMonitor-Agent") --
    try {
        $task = Get-ScheduledTask -TaskName $SCHEDULED_TASK_NAME -ErrorAction SilentlyContinue

        if ($null -eq $task) {
            Write-DiagnosticEntry "Scheduled Task '$SCHEDULED_TASK_NAME': NOT FOUND." -Level Warning
            Write-DiagnosticEntry "The task is expected during enrollment. If self-removal is complete, this is normal." -Level Info
        }
        else {
            $taskState = $task.State
            $taskStatus = switch ($taskState) {
                'Ready' { @{ Msg = "Ready"; Level = 'Success' } }
                'Running' { @{ Msg = "Running"; Level = 'Success' } }
                'Disabled' { @{ Msg = "DISABLED"; Level = 'Error' } }
                default { @{ Msg = $taskState; Level = 'Warning' } }
            }
            Write-DiagnosticEntry "Scheduled Task '$SCHEDULED_TASK_NAME': $($taskStatus.Msg)" -Level $taskStatus.Level

            # Execution details
            $taskInfo = Get-ScheduledTaskInfo -TaskName $SCHEDULED_TASK_NAME -ErrorAction SilentlyContinue
            if ($taskInfo) {
                Write-DiagnosticEntry "  Last run : $($taskInfo.LastRunTime)"              -Level Detail
                Write-DiagnosticEntry "  Next run: $($taskInfo.NextRunTime)"             -Level Detail
                Write-DiagnosticEntry "  Last run result: $($taskInfo.LastTaskResult) (0 = OK)" -Level $(if ($taskInfo.LastTaskResult -eq 0) { 'Success' } else { 'Warning' })
            }
        }
    }
    catch {
        Write-DiagnosticEntry "Unable to query Scheduled Task: $($_.Exception.Message)" -Level Error
    }
}

# ==============================================================================
# SECTION 8: SECURITY AND HARDWARE STATUS
# Logic from: EnrollmentTracker.cs (CollectSecureBootStatus, CollectBitLockerStatus, CollectAadJoinStatus)
# ==============================================================================

function Get-SecurityAndHardwareStatus {
    <#
    .SYNOPSIS
        Verifies Secure Boot, BitLocker (ProtectionStatus), and Azure AD join status,
        replicating the logic of EnrollmentTracker.cs.
    #>
    Write-SectionHeader "SECURITY AND HARDWARE STATUS"

    # -- Secure Boot (EnrollmentTracker.cs: CollectSecureBootStatus) ----------
    Write-DiagnosticEntry "--- Secure Boot ---" -Level Info
    try {
        if (Test-Path $REG_SECURE_BOOT) {
            $sbValue = (Get-ItemProperty -Path $REG_SECURE_BOOT -ErrorAction Stop).UEFISecureBootEnabled
            $sbEnabled = $sbValue -eq 1
            Write-DiagnosticEntry "UEFISecureBootEnabled : $sbValue" -Level Detail
            if ($sbEnabled) {
                Write-DiagnosticEntry "Secure Boot: ENABLED (compliant for Autopilot)" -Level Success
            }
            else {
                Write-DiagnosticEntry "Secure Boot: DISABLED - May cause Autopilot compliance issues." -Level Error
            }
        }
        else {
            Write-DiagnosticEntry "Secure Boot registry key not found ($REG_SECURE_BOOT)." -Level Warning
            Write-DiagnosticEntry "May indicate a legacy BIOS system (non-UEFI)." -Level Warning
        }
    }
    catch {
        Write-DiagnosticEntry "Error verifying Secure Boot: $($_.Exception.Message)" -Level Error
    }

    # -- BitLocker (EnrollmentTracker.cs: CollectBitLockerStatus) -------------
    Write-DiagnosticEntry "--- BitLocker ---" -Level Info
    try {
        # Use WMI as in EnrollmentTracker.cs (Win32_EncryptableVolume)
        $bitlockerVolumes = Get-CimInstance -Namespace "root\CIMV2\Security\MicrosoftVolumeEncryption" `
            -ClassName  "Win32_EncryptableVolume" `
            -ErrorAction Stop

        foreach ($vol in $bitlockerVolumes) {
            # ProtectionStatus: 0 = Unprotected, 1 = Protected, 2 = Unknown
            $protectionMap = @{ 0 = 'Unprotected'; 1 = 'Protected'; 2 = 'Unknown' }
            $protectionStr = $protectionMap[[int]$vol.ProtectionStatus] ?? "Code: $($vol.ProtectionStatus)"

            $level = if ($vol.ProtectionStatus -eq 1) { 'Success' } elseif ($vol.DriveLetter -eq 'C:') { 'Warning' } else { 'Info' }
            Write-DiagnosticEntry "BitLocker $($vol.DriveLetter) - Status: $protectionStr (ConversionStatus: $($vol.ConversionStatus))" -Level $level
        }

        $systemDriveProtected = $bitlockerVolumes | Where-Object { $_.DriveLetter -eq 'C:' -and $_.ProtectionStatus -eq 1 }
        if ($systemDriveProtected) {
            Write-DiagnosticEntry "System drive C: protected by BitLocker." -Level Success
        }
        else {
            Write-DiagnosticEntry "System drive C: NOT protected by BitLocker." -Level Warning
        }
    }
    catch {
        Write-DiagnosticEntry "Unable to query BitLocker via WMI: $($_.Exception.Message)" -Level Warning
        Write-DiagnosticEntry "Alternative attempt with manage-bde..." -Level Info
        try {
            $bde = & manage-bde -status C: 2>&1
            Write-DiagnosticEntry ($bde -join ' | ') -Level Detail
        }
        catch {
            Write-DiagnosticEntry "manage-bde not available." -Level Warning
        }
    }

    # -- Azure AD Join Status (EnrollmentTracker.cs: CollectAadJoinStatus) ----
    Write-DiagnosticEntry "--- Azure AD Join ---" -Level Info
    try {
        if (Test-Path $REG_AAD_JOIN) {
            $joinSubKeys = Get-ChildItem -Path $REG_AAD_JOIN -ErrorAction Stop

            if ($joinSubKeys.Count -gt 0) {
                $subKey = $joinSubKeys[0]
                $joinProps = Get-ItemProperty -Path $subKey.PSPath -ErrorAction SilentlyContinue
                $tenantId = $joinProps.TenantId ?? 'N/D'
                $userEmail = $joinProps.UserEmail ?? 'N/D'
                $thumbprint = $subKey.PSChildName

                Write-DiagnosticEntry "Join Type     : Azure AD Joined" -Level Success
                Write-DiagnosticEntry "Tenant ID     : $tenantId"       -Level Detail
                Write-DiagnosticEntry "User Email    : $userEmail"       -Level Detail
                Write-DiagnosticEntry "Certificate   : $thumbprint"      -Level Detail
            }
            else {
                Write-DiagnosticEntry "JoinInfo key found but no subkeys. Device NOT JOINED." -Level Warning
            }
        }
        else {
            Write-DiagnosticEntry "CloudDomainJoin\JoinInfo key not found. Device NOT JOINED." -Level Warning
        }
    }
    catch {
        Write-DiagnosticEntry "Error verifying AAD Join: $($_.Exception.Message)" -Level Error
    }

    # -- Operating System Information (EnrollmentTracker.cs: CollectOSInfo) ----------------
    Write-DiagnosticEntry "--- Operating System Information ---" -Level Info
    try {
        $osCaption = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).Caption
        $displayVer = (Get-ItemProperty -Path $REG_WINDOWS_VERSION -ErrorAction SilentlyContinue).DisplayVersion ?? 'N/D'
        $currentBuild = (Get-ItemProperty -Path $REG_WINDOWS_VERSION -ErrorAction SilentlyContinue).CurrentBuild ?? 'N/D'
        $ubr = (Get-ItemProperty -Path $REG_WINDOWS_VERSION -ErrorAction SilentlyContinue).UBR ?? 'N/D'
        $editionId = (Get-ItemProperty -Path $REG_WINDOWS_VERSION -ErrorAction SilentlyContinue).EditionID ?? 'N/D'

        Write-DiagnosticEntry "Operating System : $osCaption $displayVer" -Level Info
        Write-DiagnosticEntry "Build            : $currentBuild.$ubr"     -Level Detail
        Write-DiagnosticEntry "Edition          : $editionId"             -Level Detail
    }
    catch {
        Write-DiagnosticEntry "Unable to collect OS information: $($_.Exception.Message)" -Level Warning
    }
}


# ==============================================================================
# SECTION 9: FINAL DIAGNOSTIC SUMMARY
# ==============================================================================

function Write-DiagnosticSummary {
    param(
        [string]$EnrollmentType,
        [bool]$EnrollmentCompleted,
        [hashtable]$ImeResults
    )

    Write-SectionHeader "METEORA DIAGNOSTIC SUMMARY"

    Write-DiagnosticEntry "Autopilot Enrollment Type : $EnrollmentType"  -Level Info
    Write-DiagnosticEntry "Enrollment Completed      : $EnrollmentCompleted" -Level $(if ($EnrollmentCompleted) { 'Warning' } else { 'Info' })

    if ($ImeResults) {
        $level = if ($ImeResults.ErrorCount -gt 0) { 'Error' } else { 'Success' }
        Write-DiagnosticEntry "IME Errors Detected       : $($ImeResults.ErrorCount)" -Level $level
        Write-DiagnosticEntry "IME Warnings Detected     : $($ImeResults.WarningCount)" -Level $(if ($ImeResults.WarningCount -gt 0) { 'Warning' } else { 'Success' })
    }

    Write-DiagnosticEntry "Diagnostic log file       : $METEORA_LOG_FILE" -Level Info
    Write-DiagnosticEntry "Analysis Timestamp        : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -Level Detail
    Write-DiagnosticEntry "Signature                 : Project Meteora - DevOps Team" -Level Detail
}

# ==============================================================================
# MAIN ENTRY POINT
# ==============================================================================

# Script Header
$banner = @"
  
  ╔══════════════════════════════════════════════════════════════════════╗
  ║                                                                      ║
  ║    P  R  O  J  E  C  T     M  E  T  E  O  R  A                       ║
  ║    ──────────────────────────────────────────────────────────────    ║
  ║    Advanced Diagnostics  ·  Windows Autopilot & Intune              ║
  ║    Version 1.0.0    ·   PowerShell 7+   ·   DevOps Team            ║
  ║                                                                      ║
  ╚══════════════════════════════════════════════════════════════════════╝
  
"@

if (-not $LogOnly) {
    Write-Host $banner -ForegroundColor Cyan
}
Add-Content -Path $METEORA_LOG_FILE -Value $banner -ErrorAction SilentlyContinue

Write-DiagnosticEntry "Starting Meteora diagnostic script - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -Level Info
Write-DiagnosticEntry "Hostname: $env:COMPUTERNAME | User: $env:USERNAME" -Level Detail

# Verify administrative privileges
if (-not (Test-AdminPrivileges)) {
    Write-DiagnosticEntry "WARNING: The script is not running as Administrator." -Level Warning
    Write-DiagnosticEntry "Some checks (BitLocker, Task, Registry) might fail." -Level Warning
    Write-DiagnosticEntry "Restart PowerShell 7 as Administrator for complete diagnostics." -Level Warning
}
else {
    Write-DiagnosticEntry "Administrative privileges: CONFIRMED" -Level Success
}

# Run diagnostic modules in sequence
try {
    # Module 1: Autopilot Version Detection
    $enrollmentType = Get-AutopilotEnrollmentType
    Get-AutopilotProfileInfo

    # Module 2: Pre-flight Analysis
    $enrollmentCompleted = Invoke-PreflightAnalysis

    # Module 3: IME Log Analysis (Deep Scan) - skippable with -SkipImeDeepScan
    $imeResults = $null
    if (-not $SkipImeDeepScan) {
        $imeResults = Invoke-ImeLogDeepScan
    }
    else {
        Write-DiagnosticEntry "IME Deep Scan skipped (-SkipImeDeepScan specified)." -Level Warning
    }

    # Module 4: Agent Integrity Check
    Test-AgentIntegrity

    # Module 5: Security and Hardware Status
    Get-SecurityAndHardwareStatus

    # Module 6: Final Summary
    Write-DiagnosticSummary -EnrollmentType $enrollmentType `
        -EnrollmentCompleted $enrollmentCompleted `
        -ImeResults $imeResults
}
catch {
    Write-DiagnosticEntry "CRITICAL ERROR in diagnostic script: $($_.Exception.Message)" -Level Error
    Write-DiagnosticEntry "StackTrace: $($_.ScriptStackTrace)" -Level Detail
    Write-Host ''
    Read-Host '  Press ENTER to close'
    exit 1
}

Write-Host ''
Read-Host '  Press ENTER to close'
