# Troubleshooting — Documentation

> **100% local** diagnostic tool for Windows Autopilot and Intune.  
> No network calls. Reads only registry, WMI, filesystem, and Scheduled Tasks.

## ⚡ Quick Start from GitHub

Run this command in **any** PowerShell terminal (5 or 7), without downloading anything manually:

```powershell
Invoke-RestMethod -Uri "https://raw.githubusercontent.com/Harukisan01/Meteora_Troubleshooting/refs/heads/main/start.ps1" | Invoke-Expression
```

---

## Requirements

| Requirement | Detail |
|-----------|-----------|
| PowerShell | 7.0+ (auto-relaunches from PS5 included) |
| Privileges | Administrator |
| OS | Windows 10/11 or Windows Server |

---

## Usage

```powershell
# Normal start (also from PowerShell 5 — relaunches itself in PS7)
.\Meteora_Troubleshooting_pub.ps1

# Skip IME log deep scan (faster)
.\Meteora_Troubleshooting_pub.ps1 -SkipImeDeepScan

# Log only to file, no console output
.\Meteora_Troubleshooting_pub.ps1 -LogOnly
```

The log is written to:
```
C:\ProgramData\AutopilotMonitor\Logs\Meteora_Diagnostic.log
```

---

## What it does — Modules in sequence

### 1. Autopilot Version Detection
Reads `HKLM:\SOFTWARE\Microsoft\Provisioning\AutopilotSettings`:

| Value | Result |
|--------|-----------|
| `CloudAssignedDeviceRegistration = 2` | **Autopilot v2 (WDP)** |
| `CloudAssignedEspEnabled = 0` | **Autopilot v2 (ESP disabled)** |
| Properties missing | **Not Autopilot / not registered** |
| Other | **Autopilot v1 (Classic ESP)** |

### 2. Device Pre-flight
- **OS Age**: verifies if the device was installed less than 120 minutes ago (*freshly provisioned* threshold)
- **HasProvisioningCompleted**: if = 1, Autopilot enrollment has already finished
- **MDM Enrollment active**: searches for a valid `ProviderID` under `HKLM:\SOFTWARE\Microsoft\Enrollments`

### 3. IME Log Deep Scan *(skippable with `-SkipImeDeepScan`)*
Analyzes `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\IntuneManagementExtension*.log` with RegEx extracted from `BuiltInImeLogPatterns.cs`:

| Pattern ID | What it detects |
|------------|-------------|
| `IME-DECRYPT-FAILED` | App content decryption error |
| `IME-ERROR-DOWNLOAD` | App download error |
| `IME-ERROR-TIMEOUT` | Installation timeout |
| `IME-ERROR-UNMAPPED-EXIT` | Unmapped exit code |
| `IME-DO-TIMEOUT` | Delivery Optimization timeout |
| `IME-ENFORCEMENT-SUCCESS` | App installed successfully |
| `IME-AGENT-VERSION` | IME agent version |
| `IME-ESP-PHASE` | ESP phase in progress |

### 4. AutopilotMonitor Agent Integrity
Verifies the presence of:
- Folder `C:\ProgramData\AutopilotMonitor\`
- Executable `AutopilotMonitor.Agent.exe`
- Bootstrap log
- Spool folder (offline files in queue)
- Scheduled Task `AutopilotMonitor-Agent` and its status

### 5. Security and Hardware Status
| Check | Source |
|-------|-------|
| **Secure Boot** | `HKLM:\SYSTEM\...\SecureBoot\State` → `UEFISecureBootEnabled` |
| **BitLocker** | WMI `Win32_EncryptableVolume` — `ProtectionStatus` for each volume |
| **Azure AD Join** | `HKLM:\SYSTEM\...\CloudDomainJoin\JoinInfo` |
| **OS Info** | WMI + `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion` |

### 6. Final Summary
Prints a summary with enrollment type, MDM status, IME error count, and log path.

---

## Console Output Legend

| Icon | Meaning |
|-------|-------------|
| `✓` green | OK / success |
| `⚠` yellow | Warning / attention |
| `✗` red | Error |
| `●` cyan | Information |
| `·` gray | Technical detail |

---
