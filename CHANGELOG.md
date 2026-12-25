# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers follow [Semantic Versioning](https://semver.org/).

## [1.1.0] - 2026-12-25

### Added

- `-CleanupFiles` also deletes the folders and registry keys of MSI components that no other product uses. This works for MSI products without `InstallLocation` too.
- `-CleanupFiles` removes entries that would start a deleted file: Run and RunOnce values, App Paths, services, scheduled tasks, local firewall rules and leftover uninstall entries.
- `"UninstallArguments"` in the JSON file sets the silent switches for one product.
- `-PassRestartCode` exits with 3010 when an uninstaller needs a restart, for Intune and ConfigMgr.
- Every run writes its result to the Windows Application event log (source `UnifiedUninstaller`, event IDs 1000-1002).
- The console starts with a banner that shows the copyright and the project link.

### Changed

- OK lines in the console are green, warnings yellow and failures red.
- Deleted shortcuts are listed under their own heading, `Shortcuts`.

### Fixed

- In the exe, `-?` showed only the short Get-Help view and `/?` ended with exit code 3. Both now show the full `-Help` text.

## [1.0.0] - 2026-12-21

### Added

- Silent uninstall of MSI and EXE software by name, publisher and version (QuietUninstallString, MSI, Inno Setup, NSIS, Autodesk ODIS).
- Removal of AppX/MSIX packages for all users, including provisioned copies.
- Removal of portable apps together with their shortcuts.
- Cleanup of install folders, listed files and registry keys, and dead shortcuts; protected locations are refused.
- Preview with `-WhatIf`, exit codes 0-5, a log file with verbose MSI logs, and an entry in the baramundi server log.
- Configuration as a JSON file.

[1.1.0]: https://github.com/fabio-r28/UnifiedUninstaller/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/fabio-r28/UnifiedUninstaller/releases/tag/v1.0.0
