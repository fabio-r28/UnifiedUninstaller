<p align="center"><img src="assets/logo.svg" width="128" alt=""></p>

<h1 align="center">UnifiedUninstaller</h1>

<p align="center"><b>Silent Unified Uninstaller for Windows</b></p>

<p align="center">
Silently uninstall Windows software (MSI and EXE), AppX/MSIX packages and portable apps by name, publisher and version, then clean up leftover folders, registry keys and shortcuts. It's built for software deployment (baramundi, Intune, ConfigMgr, GPO) and works the same from a command line.
</p>

<p align="center">
<a href="https://github.com/fabio-r28/UnifiedUninstaller/actions/workflows/build.yml"><img src="https://github.com/fabio-r28/UnifiedUninstaller/actions/workflows/build.yml/badge.svg?event=release" alt="build"></a>
<a href="https://github.com/fabio-r28/UnifiedUninstaller/releases/latest"><img src="https://img.shields.io/github/v/release/fabio-r28/UnifiedUninstaller" alt="release"></a>
<a href="LICENSE"><img src="https://img.shields.io/github/license/fabio-r28/UnifiedUninstaller" alt="license"></a>
<img src="https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4" alt="Windows 10 | 11">
</p>

<p align="center">
<a href="#quick-start">Quick start</a> ·
<a href="#tutorials">Tutorials</a> ·
<a href="#parameters">Parameters</a> ·
<a href="#exit-codes">Exit codes</a> ·
<a href="#safety-rules">Safety rules</a> ·
<a href="../../releases/latest">Download</a>
</p>

One `.exe` (or the `.ps1`) runs on every Windows 10 and 11 PC. It needs nothing besides Windows PowerShell 5.1 and the .NET Framework, which ship with Windows.

| Area | Details |
|---|---|
| Sources | The 64-bit and 32-bit uninstall keys in HKLM, the uninstall keys of every loaded user profile, AppX packages of all users including their provisioned copies, and folders of portable apps. |
| Silent methods | `QuietUninstallString`, MSI, Inno Setup, NSIS and Autodesk ODIS. Software without a known silent method is reported and not started, unless a JSON file names its switches. |
| Cleanup | Install folders, the folders and registry keys of MSI components, and entries that would start a deleted file (Run, services, scheduled tasks, firewall rules and more). Protected folders and keys are refused, junctions are not followed, and folders of software that stays installed are kept. `-WhatIf` shows every step first. |
| Deployment | Exit codes 0-5 (3010 on request), a log file with verbose MSI logs, an entry in the Windows event log, and one in the baramundi server log when the baramundi agent is installed. |

<p align="center"><img src="assets/console.png" width="760" alt="UnifiedUninstaller in a command prompt: uninstall, cleanup of folders, shortcuts and orphaned references, then the summary"></p>

## Quick start

1. Download `UnifiedUninstaller.exe` from the [latest release](../../releases/latest).
2. Open `cmd.exe` as administrator and preview what would be removed:
   ```bat
   UnifiedUninstaller.exe -SoftwareName "Contoso App*" -Silent -WhatIf
   ```
3. If the preview looks right, uninstall it and write a log:
   ```bat
   UnifiedUninstaller.exe -SoftwareName "Contoso App*" -Silent -Log
   ```

## Download and verification

Every [release](../../releases/latest) has `UnifiedUninstaller.exe` and `UnifiedUninstaller.ps1`. Both have the same features; the `.ps1` is for running it as a script.

To check that a download was built by this repository's workflow from the tagged source, run:

```bash
gh attestation verify UnifiedUninstaller.exe -R fabio-r28/UnifiedUninstaller
```

`SHA256SUMS.txt` is attached to every release.

Run it as **administrator or SYSTEM** to remove software that was installed for all users. Without admin rights it can only remove per-user software.

## Tutorials

The examples use the `.exe` from `cmd.exe` or a deployment tool. With the script, write `.\UnifiedUninstaller.ps1` instead of `UnifiedUninstaller.exe`.

| Task | Tutorial |
|---|---|
| Find the name, publisher and version to filter on | [1. Find the right name](#1-find-the-right-name) |
| See what would happen, without changing anything | [2. Preview with -WhatIf](#2-preview-with--whatif) |
| Remove one product without dialogs | [3. Uninstall silently](#3-uninstall-silently) |
| Remove several products in one run | [4. Several products at once](#4-several-products-at-once) |
| Delete folders and registry keys left behind | [5. Clean up leftovers](#5-clean-up-leftovers) |
| Delete apps that have no uninstaller | [6. Remove portable apps](#6-remove-portable-apps) |
| Remove Store apps for all users | [7. Remove AppX / MSIX packages](#7-remove-appx--msix-packages) |
| Keep a long list in one file | [8. Use a JSON file](#8-use-a-json-file) |
| Run it from baramundi, Intune, ConfigMgr or a GPO | [9. Deployment tools](#9-deployment-tools) |

### 1. Find the right name

Filters match the name shown in *Settings > Apps*, its publisher and its version. Wildcards `*` and `?` are allowed. To list what is installed (PowerShell):

```powershell
Get-ItemProperty HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*, HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*, HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\* |
    Where-Object DisplayName | Sort-Object DisplayName | Format-Table DisplayName, DisplayVersion, Publisher
```

### 2. Preview with -WhatIf

Always start with a preview. It shows what would be uninstalled and which command would run, and it changes nothing:

```bat
UnifiedUninstaller.exe -SoftwareName "Contoso App*" -Silent -WhatIf
```

```text
Software 1/1: name 'Contoso App*', publisher '*', version '*' - 1 found
What if: Performing the operation "Uninstall (MSI): C:\Windows\System32\msiexec.exe /X{0B7E5D4A-...} /qn /norestart" on target "Contoso App 2.1".
```

### 3. Uninstall silently

```bat
UnifiedUninstaller.exe -SoftwareName "Contoso App*" -Silent -Log
```

`-Silent` only uses methods that are known to run without a dialog (see [How silent uninstall works](#how-silent-uninstall-works)). Without `-Silent` the regular uninstaller starts with its user interface. `-Log` writes `%ProgramData%\UnifiedUninstaller\Logs\UnifiedUninstaller.log` plus a verbose log for every MSI uninstall. Use `-LogPath D:\Logs` to write them to a different folder.

If a program is still running, uninstallers often fail with 1603. `-StopProcesses` stops the processes running from the install folder first.

### 4. Several products at once

```bat
UnifiedUninstaller.exe -SoftwareName "Contoso Designer*","Fabrikam Viewer*" -SoftwarePublisher "Contoso*","Fabrikam*" -SoftwareVersion "8.*","3.0.*" -Silent
```

Publisher and version filters pair up with the names like this:

| Values | Meaning |
|---|---|
| none | any publisher or version |
| one | the same filter for every name |
| as many as names | first name ↔ first filter, second ↔ second, … |

> Write lists as `"A","B"` **without a space after the comma**. A comma *inside* quotes stays part of the name: `-SoftwareName "Product, Enterprise*","Other*"`.

### 5. Clean up leftovers

Cleanup runs after all uninstallers, and only if the uninstall fully succeeded:

```bat
UnifiedUninstaller.exe -SoftwareName "Contoso Designer*" -Silent -StopProcesses ^
  -CleanupFiles ^
  -CleanupFilesPath "C:\ProgramData\Contoso\Designer" ^
  -CleanupRegistryPath "HKLM:\SOFTWARE\Contoso\Designer","HKU:\*\Software\Contoso\Designer"
```

- `-CleanupFiles` deletes the install folder (`InstallLocation`) of every software that was removed. For MSI products it also deletes the folders and registry keys of the product's components that Windows Installer lists, as long as no other product and no permanent component uses them. This also covers MSI products without an `InstallLocation`.
- `-CleanupFilesPath` deletes the files and folders you list, recursively and with wildcards. A parent folder left empty is removed as well.
- `-CleanupRegistryPath` deletes the registry keys you list. `HKU:\*\…` covers every user profile that is loaded. Use it instead of `HKCU:` when you run as SYSTEM, because SYSTEM's own HKCU is not the user's.
- Shortcuts on desktops, in the Start menu and on the taskbar that now point to a missing file inside a removed folder are deleted automatically.
- With `-CleanupFiles`, other entries that would start such a missing file are removed as well: Run and RunOnce entries, App Paths, services, scheduled tasks, local firewall rules and uninstall entries the uninstaller left behind.

Preview the cleanup with `-WhatIf` too.

### 6. Remove portable apps

Portable apps have no uninstaller. `-PortablePath` deletes their folders together with the shortcuts that point to them. Wildcards let you cover all user profiles:

```bat
UnifiedUninstaller.exe -PortablePath "C:\Tools\PuTTY","C:\Users\*\AppData\Local\PuTTY" -StopProcesses
```

The same command also removes leftovers of software that is already uninstalled. Unlike `-CleanupFilesPath`, it runs whatever happened to the uninstalls.

### 7. Remove AppX / MSIX packages

```bat
UnifiedUninstaller.exe -AppxPackageName "Microsoft.BingNews","Microsoft.GetHelp"
```

This removes the package for all users and its provisioned copy, so new user profiles don't get it back. To find package names:

```powershell
Get-AppxPackage -AllUsers | Sort-Object Name | Select-Object Name
```

### 8. Use a JSON file

For longer lists, put everything into a file ([example](examples/uninstall.json)) and run it with:

```bat
UnifiedUninstaller.exe -InputFile "C:\Deploy\uninstall.json"
```

<details>
<summary>Example file</summary>

```json
{
  "Silent": true,
  "StopProcesses": true,
  "TimeoutMinutes": 30,
  "Software": [
    {
      "Name": "Contoso Designer*",
      "Publisher": "Contoso*",
      "Version": "8.*",
      "CleanupFiles": true,
      "CleanupFilesPath": [ "C:\\ProgramData\\Contoso\\Designer" ],
      "CleanupRegistryPath": [ "HKLM:\\SOFTWARE\\Contoso\\Designer", "HKU:\\*\\Software\\Contoso\\Designer" ]
    },
    { "Name": "Fabrikam Viewer*", "Publisher": "Fabrikam*", "UninstallArguments": "/uninstall /quiet" }
  ],
  "Appx": [ "Microsoft.BingNews" ],
  "Portable": [ "C:\\Tools\\PuTTY" ]
}
```

</details>

Cleanup in the file belongs to each software entry, so one failed product doesn't block the cleanup of another. Save the file as UTF-8.

`UninstallArguments` is for software without a known silent method: write the vendor's switches there. They are added to the product's `UninstallString`, for MSI products to the `msiexec` call, and the uninstaller then also runs with `-Silent`. `"PassRestartCode": true` works like the parameter of the same name.

### 9. Deployment tools

| Tool | How to run it |
|---|---|
| **baramundi** | The uninstallation of an application ([see below](#baramundi-one-path-for-all-applications)) or an *Execute* step, running `UnifiedUninstaller.exe -SoftwareName "…" -Silent -Log` as the local system account. If the baramundi agent is installed, the result is also written to the baramundi server log, with or without `-Log` (type 1 = success, 2 = warning or restart needed, 4 = error), with the failed software, exit codes and reasons. A failure to write that entry never changes the exit code. |
| **Intune** (Win32 app) | Uninstall command: `UnifiedUninstaller.exe -SoftwareName "…" -Silent -PassRestartCode`. Code 0 means success, and Intune handles 3010 as a soft reboot. Intune treats any code you don't list (1-5) as a failure. |
| **ConfigMgr / MECM** | Program or application uninstall command line as above, running with administrative rights. ConfigMgr also handles 3010 as a soft reboot. |
| **GPO / scheduled task** | Run as SYSTEM, with `-Log`. |

The script restarts itself in 64-bit PowerShell when a 32-bit agent starts it. The `.exe` always runs as 64-bit on 64-bit Windows.

Every run also writes its result to the Windows *Application* event log, source `UnifiedUninstaller`: event ID 1000 for success, 1001 for a warning or a needed restart, 1002 for an error. Registering the source needs administrator rights once. Without them the entry is skipped.

#### baramundi: one path for all applications

Keep the `.exe` once on the DIP and point the uninstallation of every application at it through a variable. A new version then means one change.

1. Copy `UnifiedUninstaller.exe` to the DIP, for example to `{DIP}\Tools\UnifiedUninstaller\UnifiedUninstaller.exe`.
2. Under *Variables*, create a software variable in the category `Deployment` named `UnifiedUninstallerPath`, of type string, with that path as its value.
3. In each application, fill in the uninstallation:

| Field | Value |
|---|---|
| Command | `{Software.Deployment.UnifiedUninstallerPath}` |
| Parameters | `-SoftwareName "{Software.Name}*" -SoftwarePublisher "{Software.Vendor}" -Silent -CleanupFiles` |
| Options | Invisible |
| Accepted exit codes | `0`, and `3010` if you add `-PassRestartCode` |

`{Software.Name}` and `{Software.Vendor}` are the name and vendor of the application in baramundi. They only work if they match the name and publisher in *Settings > Apps*. Before the first rollout, run the same command with `-WhatIf` in a command prompt on a test client to see what it would remove.

## Parameters

| Parameter | Description |
|---|---|
| `-SoftwareName` | DisplayName pattern(s). Several are processed in this order. |
| `-SoftwarePublisher` | Publisher pattern(s): none, one for all names, or one per name. |
| `-SoftwareVersion` | DisplayVersion pattern(s), matched like `-SoftwarePublisher`. |
| `-Silent` | Use only known silent methods; skip and report everything else. |
| `-StopProcesses` | Stop processes running from the install or portable folder first. |
| `-TimeoutMinutes` | Maximum time per uninstaller including its setup child processes (default 60). A browser page the uninstaller opens is not waited for. |
| `-AppxPackageName` | AppX/MSIX name pattern(s); removed for all users and deprovisioned. |
| `-PortablePath` | Folders of portable apps to delete (wildcards allowed). |
| `-PassRestartCode` | Exit with 3010 instead of 0 when an uninstaller needs a restart. |
| `-CleanupFiles` | After success: delete the InstallLocation and MSI component leftovers of removed software, then entries that point to the deleted files. |
| `-CleanupFilesPath` | After success: delete these files/folders. |
| `-CleanupRegistryPath` | After success: delete these keys (`HKLM:\`, `HKCU:\`, `HKU:\`). |
| `-InputFile` | JSON configuration instead of the parameters above. |
| `-Log` / `-LogPath` | Write a log file (and verbose MSI logs), to the default or a given folder. |
| `-WhatIf` / `-Confirm` | Preview everything / ask before each action. |
| `-Help` | Show the help with all parameters and examples. `-h` does the same, and so do `-?` and `/?` in the exe. |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success, or nothing matched the filters. With `-WhatIf`, always 0. |
| 1 | Nothing succeeded. |
| 2 | Partly successful. |
| 3 | Configuration error: wrong parameters, invalid JSON, unsafe cleanup path. Nothing was changed. |
| 4 | Cleanup error: the uninstall worked but something could not be deleted. |
| 5 | Unexpected internal error. |
| 3010 | Success, restart required. Only with `-PassRestartCode`. |

A restart required by an uninstaller (MSI 3010/1641) returns 0, or 3010 with `-PassRestartCode`. The summary, the log and the baramundi server log say that a restart is needed. Failure details also go to STDERR.

## How silent uninstall works

For every match, `-Silent` takes the first of these that applies:

1. `QuietUninstallString` from the registry, written by the vendor for silent removal.
2. An MSI `UninstallString` (`msiexec /I…` is turned into `/x`), plus `/qn /norestart`.
3. A confirmed MSI product, run as `msiexec /x {ProductCode} /qn /norestart`. "Confirmed" means the entry is marked `WindowsInstaller`, the command references msiexec or an `.msi`, or the product code is registered with Windows Installer, which also covers InstallShield setups.
4. Known installer technologies:
   - **Autodesk ODIS**: adds `-q`.
   - **Inno Setup** (`unins000.exe` or its version info): adds `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`.
   - **NSIS** (version info or the NSIS header in the file): adds `/S`.

Anything else is skipped with *no known silent uninstall method*. Look up the vendor's silent switch and put it into `UninstallArguments` in a [JSON file](#8-use-a-json-file). The uninstaller then runs with those switches instead of the steps above; for MSI products they are added to the `msiexec` call.

MSI exit codes 1605 and 1614 (product unknown) count as success only if the uninstall entry is gone afterwards, for example because a bundle already removed its own MSI. A per-user MSI run as SYSTEM also returns 1605 while staying installed; that is reported as a failure. Entries that disappeared during the run are skipped.

## Safety rules

- Folders are never deleted if they are a drive root, inside `C:\Windows`, owned by `TrustedInstaller`, reached through a junction or symbolic link in a parent folder, a known system or shell folder, or a parent of one.
- 8.3 short names (`C:\PROGRA~1`) are resolved to the long name before every check.
- A folder that software which stays installed still uses (its install folder, uninstaller or icon) is not deleted.
- Junctions and symbolic links are removed as links. Their targets stay untouched. (`Remove-Item -Recurse` in Windows PowerShell follows them.)
- A wildcard may not be the whole last part of a path: `C:\Program Files\*` is rejected, `C:\Program Files\Contoso*` is allowed.
- Registry cleanup works only on an allow-list: keys below `SOFTWARE\<Vendor>` (also `WOW6432Node`), where the vendor is written out and is not `Microsoft`, `Classes`, `Policies`, `Clients` or `ODBC`, and single `…\CurrentVersion\Uninstall\<Key>` entries named exactly (no wildcards). `SYSTEM\…`, `HKCR` and `.DEFAULT` are rejected.
- Unsafe patterns are rejected before anything is uninstalled (exit code 3).
- Processes are only stopped in folders that pass the same checks, never in all of `Program Files`.
- Stray values on the command line raise an error instead of silently becoming another parameter.
- MSI component folders that fail one of these checks are kept and logged without an error, because they were found automatically.
- Run entries, App Paths, services, scheduled tasks, firewall rules and uninstall entries are only removed when the file they start was inside a removed folder and is gone. A scheduled task with several programs is only removed when all of them are gone. Firewall rules from Group Policy are not touched.

<details>
<summary>Known folders</summary>

Known folders include `Program Files`, `ProgramData`, `ProgramData\Microsoft`, `Common Files`, `WindowsApps` and `Package Cache`. In every user profile, including orphaned ones, they include the profile itself, `AppData`, `AppData\Local`, `AppData\Roaming`, `Desktop`, `Documents`, `Downloads`, `OneDrive*` and more.

</details>

## Limitations

- Per-user software is found only for users whose profile is loaded, which normally means users who are logged on. Running a per-user uninstaller as SYSTEM often fails, so run those in the user's context.
- Some uninstallers have no silent mode at all. `-Silent` reports them and doesn't guess switches; `UninstallArguments` can name them.
- The MSI component cleanup only finds folders that contain a component of the product. Files that the program writes elsewhere, for example to `AppData`, need `-CleanupFilesPath`.
- EXE uninstallers define their own exit codes. Only 0 (plus 3010/1641) counts as success.
- Paths longer than 260 characters can only be deleted if long paths are enabled in Windows.
- Desktop shortcuts are found on `Desktop` and `OneDrive*\Desktop` of each profile, the public desktop, the Start menus and pinned taskbar items.

## Build and release

The workflow [`.github/workflows/build.yml`](.github/workflows/build.yml) runs on every push and pull request:

1. Checks that the script is ASCII-only, then runs PSScriptAnalyzer and the Pester tests on Windows PowerShell 5.1.
2. Builds the `.exe` with [PS2EXE](https://github.com/MScholtes/PS2EXE) (pinned version) and smoke-tests it.
3. Runs the end-to-end test: it installs fake software on the runner and removes it again.
4. Writes `SHA256SUMS.txt` and creates a GitHub build provenance attestation.
5. For a published release, attaches the files to it.

To release, open *Releases > Draft a new release* on GitHub, create a new tag such as `v1.1.0` and publish. The workflow then builds that version and attaches the `.exe`, the `.ps1` and `SHA256SUMS.txt` to the release, with the title "UnifiedUninstaller v1.1.0".

The `.exe` and `.ps1` are not code-signed. Antivirus heuristics sometimes flag unsigned PS2EXE executables; the `.ps1` from the same release is the alternative. `gh attestation verify` (see [Download and verification](#download-and-verification)) proves that a file was built by this repository's workflow.

### Build locally

```powershell
Install-Module ps2exe -RequiredVersion 1.0.18 -Scope CurrentUser
Invoke-PS2EXE -inputFile src\UnifiedUninstaller.ps1 -outputFile UnifiedUninstaller.exe -iconFile assets\icon.ico -noConfigFile
```

A local build lacks two changes the workflow makes to PS2EXE: a wrong command line (unknown parameter, missing value) ends with exit code 3 instead of 0, and `-?` and `/?` show the full `-Help` text. Use the release `.exe` for deployments.

To run the tests:

```powershell
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -SkipPublisherCheck
Invoke-Pester .\tests
```

## Feedback

Report bugs and request features under [Issues](https://github.com/fabio-r28/UnifiedUninstaller/issues/new/choose). Each has its own form; a bug report needs the version, the command line and the output or log.

## License

[MIT](LICENSE). The `.exe` also contains the PS2EXE host code under the Microsoft Limited Public License, see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
