<#
.SYNOPSIS
    Silently uninstalls Windows software (MSI/EXE), AppX/MSIX packages and portable apps by filter,
    then removes leftover folders, registry keys and shortcuts.

.DESCRIPTION
    Finds installed software in the Uninstall registry keys (HKLM 64-bit and 32-bit, plus every
    loaded user hive) by DisplayName and, optionally, Publisher and DisplayVersion, and runs its
    uninstaller. Several SoftwareName values are processed in the given order.

    -Silent uses only known unattended methods, in this order:
      1. QuietUninstallString
      2. Windows Installer: msiexec /x {ProductCode} /qn /norestart
      3. Autodesk ODIS (-q), Inno Setup (/VERYSILENT /SUPPRESSMSGBOXES /NORESTART), NSIS (/S)
    Software without a known silent method is skipped and reported. It is never started with a UI.
    In a JSON file, "UninstallArguments" names the switches for one product yourself.

    Cleanup runs after all uninstallers, and only for software whose uninstall fully succeeded.
    Every folder and registry key is checked against protected locations before it is deleted.
    -WhatIf previews every action without changing anything.

    The final status goes to the Windows Application event log (source UnifiedUninstaller) and,
    if the baramundi Management Agent is installed, to the baramundi server log through BMACmd.exe.

    Exit codes:
      0     Success, or nothing matched the filters
      1     Nothing succeeded
      2     Partly successful
      3     Configuration error
      4     Cleanup error
      5     Unexpected internal error
      3010  Success, restart required (only with -PassRestartCode)

.PARAMETER SoftwareName
    DisplayName pattern(s). Wildcards * and ? are allowed.
    From cmd.exe, baramundi or the .exe write a list as "A","B" (no space after the comma).
    A comma inside quotes stays part of the name: "Product, Enterprise*","Other*"

.PARAMETER SoftwarePublisher
    Optional Publisher pattern(s). None = any publisher. One = applies to every SoftwareName.
    As many as SoftwareName = matched by position.

.PARAMETER SoftwareVersion
    Optional DisplayVersion pattern(s), matched to SoftwareName like SoftwarePublisher.

.PARAMETER AppxPackageName
    AppX/MSIX package name pattern(s). Removes the package for all users and its provisioned copy.

.PARAMETER PortablePath
    Folder(s) of portable apps to delete. Wildcards are allowed, for example
    C:\Users\*\AppData\Local\Tool. Shortcuts that point into them are removed as well.
    Runs independently of any uninstall result.

.PARAMETER InputFile
    JSON configuration file. Cannot be combined with SoftwareName, AppxPackageName or PortablePath.

.PARAMETER Silent
    Use only known silent uninstall methods (see the description).

.PARAMETER StopProcesses
    Stop processes that run from the install folder (or the portable folder) before removing it.

.PARAMETER TimeoutMinutes
    Maximum run time per uninstaller, including the setup processes it starts. Default: 60.

.PARAMETER PassRestartCode
    Exit with 3010 instead of 0 when an uninstaller asked for a restart, so that Intune or
    ConfigMgr can schedule it.

.PARAMETER CleanupFiles
    After a successful uninstall, delete the InstallLocation folders of the removed software.
    For Windows Installer products also their component folders and registry keys that no other
    product uses. Then remove orphaned references into the deleted folders: Run entries,
    App Paths, services, scheduled tasks, firewall rules and leftover uninstall entries.

.PARAMETER CleanupFilesPath
    After a successful uninstall, delete these files or folders (recursively, wildcards allowed).
    A parent folder that is empty afterwards is removed too.

.PARAMETER CleanupRegistryPath
    After a successful uninstall, delete these registry keys (recursively, wildcards allowed).
    Allowed are keys below SOFTWARE\<Vendor> in HKLM, HKCU or HKU, and single
    ...\CurrentVersion\Uninstall\<Key> entries (no wildcards). HKU:\*\Software\Vendor covers every loaded user.

.PARAMETER Log
    Write a log file to %ProgramData%\UnifiedUninstaller\Logs, plus verbose MSI logs.

.PARAMETER LogPath
    Folder for the log files. Implies -Log.

.PARAMETER Help
    Show this help. -h does the same, and so do -? and /? in the exe.

.EXAMPLE
    UnifiedUninstaller.exe -SoftwareName "7-Zip*" -Silent -WhatIf

    Preview: shows how 7-Zip would be uninstalled. Nothing is changed.

.EXAMPLE
    UnifiedUninstaller.exe -SoftwareName "Contoso Designer*","Fabrikam Viewer*" -SoftwarePublisher "Contoso*","Fabrikam*" -SoftwareVersion "8.*","3.0.*" -Silent -Log

    Two products, each with its own publisher and version filter.

.EXAMPLE
    UnifiedUninstaller.exe -SoftwareName "Product*" -Silent -StopProcesses -CleanupFiles -CleanupFilesPath "C:\ProgramData\Vendor\Product" -CleanupRegistryPath "HKLM:\SOFTWARE\Vendor\Product","HKU:\*\Software\Vendor\Product"

    Uninstall, then remove the install folder, a data folder and the settings of every loaded user.

.EXAMPLE
    UnifiedUninstaller.exe -PortablePath "C:\Tools\PuTTY","C:\Users\*\AppData\Local\PuTTY" -StopProcesses

    Removes a portable app, its per-user folders and the shortcuts that point to it.

.EXAMPLE
    UnifiedUninstaller.exe -AppxPackageName "Microsoft.BingNews","Microsoft.GetHelp"

    Removes two AppX packages for all users, including their provisioned copies.

.EXAMPLE
    UnifiedUninstaller.exe -InputFile "C:\Deploy\uninstall.json"

    Reads everything from a JSON file. See examples\uninstall.json.

.LINK
    https://github.com/fabio-r28/UnifiedUninstaller
#>
#Requires -Version 5.1

# PositionalBinding off: a stray value must fail instead of silently becoming -SoftwarePublisher.
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', PositionalBinding = $false)]
param(
    [string[]]$SoftwareName,
    [string[]]$SoftwarePublisher,
    [string[]]$SoftwareVersion,
    [string[]]$AppxPackageName,
    [string[]]$PortablePath,
    [string]$InputFile,
    [switch]$Silent,
    [switch]$StopProcesses,
    [ValidateRange(1, 1440)]
    [int]$TimeoutMinutes = 60,
    [switch]$PassRestartCode,
    [switch]$CleanupFiles,
    [string[]]$CleanupFilesPath,
    [string[]]$CleanupRegistryPath,
    [switch]$Log,
    [string]$LogPath,
    [Alias('h', 'ShowHelp')]
    [switch]$Help
)

$ToolName = 'UnifiedUninstaller'
$ToolVersion = '0.0.0-dev' # set by the release build

$Results = [System.Collections.Generic.List[object]]::new()
$LogFile = $null
$LogDir = $null
$BmaCmd = $null
$RebootRequired = $false
$PassRestart = $false
$MsiComponents = @{}
$ShortcutRoots = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

#region Output and results

function Write-Line {
    param([AllowEmptyString()][string]$Text = '', [ValidateSet('Info', 'Ok', 'Warn', 'Fail', 'Error')][string]$Level = 'Info')

    # Error goes to stderr, all other levels to stdout; Ok green, Warn yellow, Fail and Error red
    if ($Level -eq 'Error') { [Console]::ForegroundColor = 'Red'; [Console]::Error.WriteLine($Text); [Console]::ResetColor() }
    elseif ($Level -eq 'Ok') { Write-Host $Text -ForegroundColor Green }
    elseif ($Level -eq 'Warn') { Write-Host $Text -ForegroundColor Yellow }
    elseif ($Level -eq 'Fail') { Write-Host $Text -ForegroundColor Red }
    else { Write-Host $Text }

    if ($script:LogFile) {
        try { [IO.File]::AppendAllText($script:LogFile, ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Text) + [Environment]::NewLine) }
        catch { $script:LogFile = $null; Write-Host "Log file disabled: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
}

function Add-Result {
    param(
        [Parameter(Mandatory)][ValidateSet('Software', 'AppX', 'Portable', 'Cleanup')][string]$Type,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('OK', 'Failed', 'Preview', 'Skipped')][string]$Status,
        [string]$Message = '',
        $Code = $null,
        [string]$Hint = '',
        [string]$Detail = ''
    )
    $script:Results.Add([pscustomobject]@{
        Type = $Type; Name = $Name; Status = $Status; Message = $Message; Code = $Code; Hint = $Hint; Detail = $Detail
    })
}

function Test-ShouldProcess {
    # Records a Preview/Skipped result when -WhatIf or a "No" at -Confirm blocks the action.
    param([string]$Target, [string]$Action, [string]$Type, [string]$Name)
    if ($script:Cmdlet.ShouldProcess($Target, $Action)) { return $true }
    $status = if ($WhatIfPreference) { 'Preview' } else { 'Skipped' }
    Add-Result -Type $Type -Name $Name -Status $status -Message $Action
    return $false
}

function Get-ExitCode {
    # Cleanup results only decide exit code 4; 1 and 2 are about the uninstalls themselves.
    # Restart: an uninstaller asked for a restart and -PassRestartCode is set.
    param([object[]]$Results, [bool]$Preview, [bool]$Restart)
    if ($Preview) { return 0 }
    if (@($Results | Where-Object { $_.Type -eq 'Cleanup' -and $_.Status -eq 'Failed' }).Count) { return 4 }
    $failed = @($Results | Where-Object { $_.Type -ne 'Cleanup' -and $_.Status -eq 'Failed' })
    $ok = @($Results | Where-Object { $_.Type -ne 'Cleanup' -and $_.Status -eq 'OK' })
    if ($failed.Count -and -not $ok.Count) { return 1 }
    if ($failed.Count) { return 2 }
    if ($Restart) { return 3010 }
    return 0
}

function Get-ExitCodeText {
    param([Nullable[int]]$Code, [bool]$IsMsi)
    if ($null -eq $Code) { return '' }
    # Windows has (localized) texts for Win32 and MSI codes. EXE uninstallers use their own codes.
    if ($IsMsi -or $Code -in 0, 2, 3, 5, 87, 740, 1223 -or ($Code -ge 1600 -and $Code -le 1660) -or $Code -eq 3010) {
        return ([ComponentModel.Win32Exception]::new($Code)).Message
    }
    return 'Vendor-specific exit code; see the vendor documentation or log.'
}

$ExitCodeHints = @{
    5    = 'Run as administrator or as SYSTEM.'
    740  = 'Run as administrator or as SYSTEM.'
    1603 = 'Generic MSI error: running programs, locked files, missing rights or a failing vendor custom action. Use -Log and -StopProcesses.'
    1612 = 'The MSI source/cache is missing. Provide the original setup again.'
    1618 = 'Another installation is running. Wait for it and retry.'
    1625 = 'Blocked by policy (AppLocker, SRP, Group Policy).'
}

#endregion

#region baramundi

function Get-BmaCmdPath {
    foreach ($view in 'Registry64', 'Registry32') {
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
            $key = $base.OpenSubKey('SOFTWARE\baramundi software AG\baramundi Management Agent')
            if (-not $key) { continue }
            $dir = [Environment]::ExpandEnvironmentVariables("$($key.GetValue('Path'))".Trim().Trim('"'))
            $key.Dispose()
            if (-not $dir) { continue }
            foreach ($candidate in $dir, (Join-Path $dir 'BMACmd.exe'), (Join-Path $dir 'bin\BMACmd.exe')) {
                if ($candidate -like '*BMACmd.exe' -and (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $candidate }
            }
        }
        catch { }
    }
    return $null
}

function Write-BmaLog {
    # Type: 1 = info, 2 = warning, 4 = error
    param([int]$Type, [string]$Text)
    if ($WhatIfPreference -or -not $script:BmaCmd) { return }

    $clean = ($Text -replace '\s*[\r\n]+\s*', ' ').Replace('"', "'")
    try {
        $p = Start-Process -FilePath $script:BmaCmd -ArgumentList ('/Cmd:Log /Type:{0} /Text:"{1}"' -f $Type, $clean) `
            -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop
        if ($p.ExitCode -ne 0) { Write-Line "baramundi BMACmd.exe returned exit code $($p.ExitCode)." Warn }
    }
    catch { Write-Line "baramundi BMACmd.exe failed: $($_.Exception.Message)" Warn }
}

function Write-EventLogEntry {
    # Application log, source UnifiedUninstaller. Registering the source once needs admin rights.
    param([int]$Type, [string]$Text)
    if ($WhatIfPreference) { return }
    $entryType, $eventId = switch ($Type) { 1 { 'Information', 1000 } 2 { 'Warning', 1001 } default { 'Error', 1002 } }
    $message = ($Text -replace ' \| ', [Environment]::NewLine)
    if ($message.Length -gt 30000) { $message = $message.Substring(0, 30000) }
    try {
        if (-not [Diagnostics.EventLog]::SourceExists($ToolName)) { [Diagnostics.EventLog]::CreateEventSource($ToolName, 'Application') }
        [Diagnostics.EventLog]::WriteEntry($ToolName, $message, $entryType, $eventId)
    }
    catch { Write-Line "Event log entry not written: $($_.Exception.Message)" }
}

function Write-StatusLog {
    # Type: 1 = info, 2 = warning, 4 = error
    param([int]$Type, [string]$Text)
    Write-EventLogEntry -Type $Type -Text $Text
    Write-BmaLog -Type $Type -Text $Text
}

#endregion

#region Configuration

function Split-RawListArgument {
    # Items of '-Name "A, B",C' in a raw Windows command line, quotes respected. $null if absent.
    param([string]$CommandLine, [string]$Name)
    $item = '(?:"(?<v>[^"]*)"|(?<v>[^\s",]+))'
    $pattern = '(?i)(?<=^|\s)-' + [regex]::Escape($Name) + '[\s:]+' + $item + '(?:\s*,\s*' + $item + ')*'
    $m = [regex]::Match($CommandLine, $pattern)
    if (-not $m.Success) { return $null }
    return @($m.Groups['v'].Captures | ForEach-Object { $_.Value })
}

function Repair-ListArgument {
    # powershell.exe -File and the PS2EXE .exe receive -Name "A","B" as the single string "A,B":
    # Windows drops the quotes. The raw command line still has them, so "A, Inc*","B" survives.
    param([string[]]$Values, [string]$Name, [string]$CommandLine = [Environment]::CommandLine)
    $items = @($Values | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() })
    if ($items.Count -eq 1 -and $items[0].Contains(',')) {
        $raw = Split-RawListArgument -CommandLine $CommandLine -Name $Name
        # Only trust the raw text if it is provably the same argument.
        if ($raw -and (($raw -join ',').Trim() -eq $items[0])) {
            $items = @($raw | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
    }
    return $items
}

function Stop-WithConfigError {
    param([string]$Message)
    Write-Line "Configuration error: $Message" Error
    Write-StatusLog -Type 4 -Text "$ToolName | ERROR | exit code 3 | $Message"
    exit 3
}

function Get-ListValue {
    # 0 values = any, 1 value = for all names, n values = by position
    param([string[]]$Values, [int]$Index)
    $items = @($Values)
    if (-not $items.Count) { return $null }
    if ($items.Count -eq 1) { return $items[0] }
    return $items[$Index]
}

function Test-CleanupPattern {
    # Fail fast on unusable patterns - before anything is uninstalled. Returns an error text or $null.
    param([string]$Path, [switch]$Registry)
    try {
        if ($Registry) { [void](ConvertTo-RegistryProviderPath $Path) }
        else { [void](Get-ExpandedPathPattern $Path) }
        return $null
    }
    catch { return $_.Exception.Message }
}

function Resolve-Plan {
    param([hashtable]$Cli)

    $plan = [pscustomobject]@{
        Groups = [System.Collections.Generic.List[object]]::new()
        Appx = @($Cli.AppxPackageName | Where-Object { $_ }); Portable = @($Cli.PortablePath | Where-Object { $_ })
        Silent = [bool]$Cli.Silent; StopProcesses = [bool]$Cli.StopProcesses; TimeoutMinutes = $Cli.TimeoutMinutes
        PassRestartCode = [bool]$Cli.PassRestartCode
        CleanupFiles = [bool]$Cli.CleanupFiles; CleanupFilesPath = @($Cli.CleanupFilesPath | Where-Object { $_ })
        CleanupRegistryPath = @($Cli.CleanupRegistryPath | Where-Object { $_ })
    }
    $names = @($Cli.SoftwareName | Where-Object { $_ })

    if ($Cli.InputFile) {
        if ($names.Count -or $plan.Appx.Count -or $plan.Portable.Count) {
            Stop-WithConfigError '-InputFile cannot be combined with -SoftwareName, -AppxPackageName or -PortablePath.'
        }
        if (-not (Test-Path -LiteralPath $Cli.InputFile -PathType Leaf)) { Stop-WithConfigError "Input file not found: $($Cli.InputFile)" }
        try { $json = Get-Content -LiteralPath $Cli.InputFile -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
        catch { Stop-WithConfigError "Invalid JSON in $($Cli.InputFile): $($_.Exception.Message)" }

        if ($json.Silent) { $plan.Silent = $true }
        if ($json.StopProcesses) { $plan.StopProcesses = $true }
        if ($json.PassRestartCode) { $plan.PassRestartCode = $true }
        if ($null -ne $json.TimeoutMinutes) {
            $t = 0
            if (-not [int]::TryParse("$($json.TimeoutMinutes)", [ref]$t) -or $t -lt 1 -or $t -gt 1440) { Stop-WithConfigError '"TimeoutMinutes" must be 1-1440.' }
            $plan.TimeoutMinutes = $t
        }
        $plan.Appx = @($json.Appx | Where-Object { $_ })
        $plan.Portable = @($json.Portable | Where-Object { $_ })
        foreach ($item in @($json.Software | Where-Object { $_ })) {
            if ([string]::IsNullOrWhiteSpace($item.Name)) { Stop-WithConfigError 'Every "Software" entry needs a "Name".' }
            if ($null -ne $item.UninstallArguments -and ($item.UninstallArguments -isnot [string] -or $item.UninstallArguments -match '[\r\n]')) {
                Stop-WithConfigError "`"UninstallArguments`" of '$($item.Name)' must be one line of text."
            }
            $plan.Groups.Add([pscustomobject]@{
                Name = "$($item.Name)".Trim(); Publisher = $item.Publisher; Version = $item.Version
                UninstallArguments = "$($item.UninstallArguments)".Trim()
                CleanupFiles = [bool]$item.CleanupFiles
                CleanupFilesPath = @($item.CleanupFilesPath | Where-Object { $_ })
                CleanupRegistryPath = @($item.CleanupRegistryPath | Where-Object { $_ })
            })
        }
    }
    else {
        foreach ($filter in 'SoftwarePublisher', 'SoftwareVersion') {
            $count = @($Cli[$filter] | Where-Object { $_ }).Count
            if ($count -and -not $names.Count) { Stop-WithConfigError "-$filter needs -SoftwareName." }
            if ($count -gt 1 -and $count -ne $names.Count) {
                Stop-WithConfigError "-$filter needs 0, 1 or exactly as many values as -SoftwareName ($($names.Count)), not $count."
            }
        }
        for ($i = 0; $i -lt $names.Count; $i++) {
            $plan.Groups.Add([pscustomobject]@{
                Name = $names[$i]; Publisher = Get-ListValue $Cli.SoftwarePublisher $i; Version = Get-ListValue $Cli.SoftwareVersion $i
                UninstallArguments = ''
                CleanupFiles = $false; CleanupFilesPath = @(); CleanupRegistryPath = @()
            })
        }
    }

    if (($plan.CleanupFiles -or $plan.CleanupFilesPath.Count -or $plan.CleanupRegistryPath.Count) -and -not $plan.Groups.Count) {
        Stop-WithConfigError 'Cleanup parameters need at least one -SoftwareName. To delete folders unconditionally use -PortablePath.'
    }
    if (-not ($plan.Groups.Count -or $plan.Appx.Count -or $plan.Portable.Count)) {
        Stop-WithConfigError 'Nothing to do. Use -SoftwareName, -AppxPackageName, -PortablePath or -InputFile (see -Help).'
    }

    $errors = @(
        foreach ($p in @($plan.CleanupFilesPath) + @($plan.Portable) + @($plan.Groups | ForEach-Object { $_.CleanupFilesPath })) { Test-CleanupPattern $p }
        foreach ($p in @($plan.CleanupRegistryPath) + @($plan.Groups | ForEach-Object { $_.CleanupRegistryPath })) { Test-CleanupPattern $p -Registry }
    ) | Where-Object { $_ }
    if ($errors) { Stop-WithConfigError ($errors -join ' | ') }

    return $plan
}

#endregion

#region Software discovery

function Get-UninstallEntries {
    $root = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $sources = [System.Collections.Generic.List[object]]::new()
    $machineViews = if ([Environment]::Is64BitOperatingSystem) { 'Registry64', 'Registry32' } else { , 'Default' }
    foreach ($view in $machineViews) { $sources.Add(@('LocalMachine', $view, $root, "HKLM ($view)")) }

    # HKCU is one of these hives when its user is logged on, so it is not read twice.
    try {
        $users = [Microsoft.Win32.RegistryKey]::OpenBaseKey('Users', 'Default')
        foreach ($sid in $users.GetSubKeyNames() -match '^S-1-5-21-[\d-]+$') { $sources.Add(@('Users', 'Default', "$sid\$root", "HKU\$sid")) }
        $users.Dispose()
    }
    catch { Write-Line "Cannot read HKEY_USERS: $($_.Exception.Message)" Warn }

    foreach ($s in $sources) {
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($s[0], $s[1])
            $key = $base.OpenSubKey($s[2])
            if (-not $key) { continue }
            foreach ($name in $key.GetSubKeyNames()) {
                $sub = $key.OpenSubKey($name)
                if (-not $sub) { continue }
                $displayName = "$($sub.GetValue('DisplayName'))".Trim()
                if ($displayName) {
                    [pscustomobject]@{
                        DisplayName = $displayName
                        DisplayVersion = "$($sub.GetValue('DisplayVersion'))"
                        Publisher = "$($sub.GetValue('Publisher'))"
                        UninstallString = "$($sub.GetValue('UninstallString'))".Trim()
                        QuietUninstallString = "$($sub.GetValue('QuietUninstallString'))".Trim()
                        InstallLocation = "$($sub.GetValue('InstallLocation'))".Trim().Trim('"')
                        DisplayIcon = "$($sub.GetValue('DisplayIcon'))".Trim()
                        WindowsInstaller = "$($sub.GetValue('WindowsInstaller'))" -eq '1'
                        KeyName = $name
                        Hive = $s[0]; View = $s[1]; KeyPath = "$($s[2])\$name"
                        Source = "$($s[3])\$name"
                    }
                }
                $sub.Dispose()
            }
            $key.Dispose()
        }
        catch { Write-Line "Cannot read $($s[3]): $($_.Exception.Message)" Warn }
    }
}

function Test-EntryPresent {
    param($Entry)
    try {
        $key = [Microsoft.Win32.RegistryKey]::OpenBaseKey($Entry.Hive, $Entry.View).OpenSubKey($Entry.KeyPath)
        if ($key) { $key.Dispose(); return $true }
        return $false
    }
    catch { return $true }
}

function Get-EntryIdentity {
    param($Entry)
    $code = Get-MsiProductCode $Entry.QuietUninstallString, $Entry.UninstallString, $Entry.KeyName
    if ($code) { return "MSI:$code" }
    if ($Entry.UninstallString -or $Entry.QuietUninstallString) { return "CMD:$($Entry.UninstallString)|$($Entry.QuietUninstallString)" }
    return $Entry.Source
}

function Test-EntryMatch {
    param($Entry, [string]$Name, [string]$Publisher, [string]$Version)
    return ($Entry.DisplayName -like $Name) -and
        (-not $Publisher -or $Entry.Publisher -like $Publisher) -and
        (-not $Version -or $Entry.DisplayVersion -like $Version)
}

function Get-MsiProductCode {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if ($c -match '(?i)\{[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}') { return $Matches[0].ToUpperInvariant() }
    }
    return $null
}

function ConvertTo-PackedGuid {
    # Windows Installer stores product codes "packed": {12345678-ABCD-EF01-2345-6789ABCDEF01}
    # becomes 87654321DCBA10FE32547698BADCFE10 (groups reversed, last two groups byte-swapped).
    param([string]$Guid)
    $g = $Guid.Trim('{}').Replace('-', '').ToUpperInvariant()
    $reversed = foreach ($part in $g.Substring(0, 8), $g.Substring(8, 4), $g.Substring(12, 4)) { -join $part[($part.Length - 1)..0] }
    $swapped = for ($i = 16; $i -lt 32; $i += 2) { "$($g[$i + 1])$($g[$i])" }
    return (-join $reversed) + (-join $swapped)
}

function Test-MsiProductRegistered {
    param([string]$ProductCode)
    return Test-Path -LiteralPath "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Classes\Installer\Products\$(ConvertTo-PackedGuid $ProductCode)"
}

function Get-MsiComponentPaths {
    # Key paths of all Windows Installer components, by packed product code. Windows Installer keeps
    # them in UserData\<SID>\Components\<component>, one value per product that uses the component.
    $map = @{}
    $view = if ([Environment]::Is64BitOperatingSystem) { 'Registry64' } else { 'Default' }
    try {
        $userData = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view).OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData')
        if (-not $userData) { return $map }
        foreach ($sid in $userData.GetSubKeyNames()) {
            $components = $userData.OpenSubKey("$sid\Components")
            if (-not $components) { continue }
            foreach ($name in $components.GetSubKeyNames()) {
                $key = $components.OpenSubKey($name)
                if (-not $key) { continue }
                foreach ($product in $key.GetValueNames()) {
                    if (-not $map.ContainsKey($product)) { $map[$product] = [System.Collections.Generic.List[object]]::new() }
                    $map[$product].Add([pscustomobject]@{ Sid = $sid; KeyPath = "$($key.GetValue($product))" })
                }
                $key.Dispose()
            }
            $components.Dispose()
        }
        $userData.Dispose()
    }
    catch { Write-Line "Cannot read the Windows Installer component list: $($_.Exception.Message)" Warn }
    return $map
}

function ConvertFrom-MsiKeyPath {
    # A component key path as the folder of a file, or as the registry key that holds a value.
    # Registry key paths look like 22:\SOFTWARE\Vendor\Product\Value (02/22 = HKLM 32/64-bit, 01/21 = HKCU).
    param([string]$KeyPath, [string]$Sid, [bool]$Is64BitOs = [Environment]::Is64BitOperatingSystem)
    if ($KeyPath -match '^[A-Za-z]:\\') {
        $folder = $KeyPath.Substring(0, $KeyPath.LastIndexOf('\'))
        if ($folder -match '^[A-Za-z]:\\.') { return [pscustomobject]@{ Kind = 'Folder'; Path = $folder } }
        return $null
    }
    if ($KeyPath -notmatch '^(?<root>[02][0-3]):\\?(?<key>.+)\\[^\\]*$') { return $null }
    $code = [int]$Matches.root; $root = $code % 20; $key = $Matches.key
    if ($key -notmatch '(?i)^SOFTWARE\\(?!WOW6432Node\\)[^\\]+\\[^\\]+') { return $null } # SOFTWARE\Vendor\Product at least
    if ($root -eq 2) {
        if ($Is64BitOs -and $code -lt 20) { $key = $key -replace '(?i)^SOFTWARE\\', 'SOFTWARE\WOW6432Node\' }
        return [pscustomobject]@{ Kind = 'Registry'; Path = "HKLM:\$key" }
    }
    if ($root -eq 1 -and $Sid -match '^S-1-5-21-[\d-]+$') { return [pscustomobject]@{ Kind = 'Registry'; Path = "HKU:\$Sid\$key" } }
    return $null
}

function Get-MsiLeftovers {
    # Folders and registry keys of removed MSI products that no other product and no permanent
    # component uses. Returns the top-most ones only.
    param([hashtable]$Components, [string[]]$Products, [string[]]$RemovedProducts)
    $packed = @($Products | Where-Object { $_ } | ForEach-Object { ConvertTo-PackedGuid $_ })
    if (-not $packed.Count) { return @() }
    $removed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $RemovedProducts) { if ($p) { [void]$removed.Add((ConvertTo-PackedGuid $p)) } }
    $own = @(foreach ($p in $packed) { foreach ($c in @($Components[$p])) { if ($c) { ConvertFrom-MsiKeyPath $c.KeyPath $c.Sid } } })
    if (-not $own.Count) { return @() }

    # Other products' key paths: a cheap text filter first (there can be 100,000 of them), exact checks later.
    $needles = @($own | ForEach-Object { if ($_.Kind -eq 'Folder') { $_.Path } else { $_.Path -replace '(?i)^.*?\\SOFTWARE\\(WOW6432Node\\)?', '' } } | Sort-Object -Unique)
    $near = '(?i)(?:' + (($needles | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?:\\|$)'
    $others = @(foreach ($p in $Components.Keys) {
            if ($removed.Contains($p)) { continue }
            foreach ($c in $Components[$p]) { if ($c.KeyPath -match $near) { ConvertFrom-MsiKeyPath $c.KeyPath $c.Sid } }
        })

    foreach ($kind in 'Folder', 'Registry') {
        $candidates = @($own | Where-Object Kind -eq $kind | ForEach-Object Path | Sort-Object { $_.Length }, { $_ } -Unique)
        if (-not $candidates.Count) { continue }
        $used = @($others | Where-Object Kind -eq $kind | ForEach-Object Path)
        $selected = [System.Collections.Generic.List[string]]::new()
        foreach ($c in $candidates) {
            if (Test-PathBelow $c $selected) { continue }
            if (@($used | Where-Object { Test-PathBelow $_ @($c) }).Count) { continue } # still used by another product
            $selected.Add($c)
            [pscustomobject]@{ Kind = $kind; Path = $c }
        }
    }
}

#endregion

#region Uninstall commands

function Split-CommandLine {
    param([string]$CommandLine)
    $line = [Environment]::ExpandEnvironmentVariables($CommandLine.Trim())
    if (-not $line) { throw 'Empty command line.' }

    if ($line[0] -eq '"') {
        $end = $line.IndexOf('"', 1)
        if ($end -lt 1) { throw "Missing closing quote: $CommandLine" }
        $file = $line.Substring(1, $end - 1); $arguments = $line.Substring($end + 1)
    }
    elseif ($line -match '(?i)^(?<f>.*?\.(?:exe|com|cmd|bat|msi))(?=\s|[/-]|$)(?<a>.*)$' -or $line -match '^(?<f>\S+)(?<a>.*)$') {
        # Unquoted paths may contain spaces: take everything up to the first executable extension.
        $file = $Matches.f; $arguments = $Matches.a
    }
    return [pscustomobject]@{ File = $file.Trim(); Arguments = $arguments.Trim() }
}

function Format-MsiArguments {
    param([string]$Arguments, [string]$ProductCode, [switch]$Silent, [string]$LogFile)
    $a = $Arguments.Trim()

    # "MsiExec.exe /I{GUID}" is the classic modify/repair entry: turn it into an uninstall.
    $a = ([regex]'(?i)(^|\s)([/-])(?:i|package)(?=[\s"{])').Replace($a, '$1$2x', 1)
    if ($a -notmatch '(?i)(^|\s)[/-](?:x|uninstall)(?=[\s"{])') {
        if ($ProductCode -and $a.IndexOf($ProductCode, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $a = ([regex]('(?i)' + [regex]::Escape($ProductCode))).Replace($a, "/x $ProductCode", 1)
        }
        elseif ($ProductCode) { $a = "/x $ProductCode $a" }
        elseif ($a -match '(?i)\.msi"?(\s|$)') { $a = "/x $a" }
    }
    if ($Silent) {
        if ($a -notmatch '(?i)(^|\s)[/-](?:q[nbrf]?[+!-]{0,2}|quiet|passive)(?=\s|$)') { $a += ' /qn' }
        if ($a -notmatch '(?i)(^|\s)[/-](?:norestart|promptrestart|forcerestart)(?=\s|$)') { $a += ' /norestart' }
    }
    if ($LogFile -and $a -notmatch '(?i)(^|\s)[/-]l') { $a += " /L*v `"$LogFile`"" }
    return $a.Trim()
}

function Get-FileVersionText {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    try {
        $v = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
        return "$($v.CompanyName) $($v.FileDescription) $($v.ProductName) $($v.InternalName) $($v.Comments) $($v.LegalCopyright)"
    }
    catch { return '' }
}

function Test-NsisFile {
    # NSIS installers carry the "NullsoftInst" header after the exe stub.
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $buffer = New-Object byte[] ([Math]::Min(8MB, $stream.Length))
            $read = $stream.Read($buffer, 0, $buffer.Length)
        }
        finally { $stream.Dispose() }
        $text = [Text.Encoding]::GetEncoding(28591).GetString($buffer, 0, $read)
        foreach ($needle in 'NullsoftInst', 'NullSoftInst', 'nsisinstall') { if ($text.Contains($needle)) { return $true } }
    }
    catch { }
    return $false
}

function Add-Switch {
    param([string]$Line, [string]$Switch)
    if ($Line -match ('(?i)(^|\s)' + [regex]::Escape($Switch) + '(?=\s|$)')) { return $Line }
    return "$Line $Switch"
}

function Get-VendorSilentCommand {
    # Silent switches for installer technologies that can be recognized reliably.
    param([string]$UninstallString)
    if (-not $UninstallString) { return $null }
    try { $cmd = Split-CommandLine $UninstallString } catch { return $null }
    $line = $UninstallString.Trim()
    $exeName = ($cmd.File -split '[\\/]')[-1]

    if ($cmd.File -match '(?i)\\Autodesk\\AdODIS\\V1\\Installer\.exe$' -and $line -match '(?i)(^|\s)-i\s+uninstall(\s|$)') {
        if ($line -notmatch '(?i)(^|\s)(-q|--quiet|--silent)(\s|$)') {
            $trigger = [regex]'(?i)(--?trigger_point\s+system)(?=\s|$)'
            $line = if ($trigger.IsMatch($line)) { $trigger.Replace($line, '$1 -q', 1) } else { "$line -q" }
        }
        return [pscustomobject]@{ Line = $line; Method = 'Autodesk ODIS (-q)' }
    }

    $versionText = Get-FileVersionText ([Environment]::ExpandEnvironmentVariables($cmd.File))
    if ($exeName -match '(?i)^unins\d{3}\.exe$' -or $versionText -match '(?i)\bInno Setup\b') {
        if ($line -notmatch '(?i)(^|\s)/(VERY)?SILENT(\s|$)') { $line += ' /VERYSILENT' }
        $line = Add-Switch (Add-Switch $line '/SUPPRESSMSGBOXES') '/NORESTART'
        return [pscustomobject]@{ Line = $line; Method = 'Inno Setup (/VERYSILENT /SUPPRESSMSGBOXES /NORESTART)' }
    }

    if ($versionText -match '(?i)\b(NSIS|Nullsoft)\b' -or (Test-NsisFile ([Environment]::ExpandEnvironmentVariables($cmd.File)))) {
        if ($line -cnotmatch '(^|\s)/S(\s|$)') {
            # /D= and _?= must stay the last arguments of an NSIS command line.
            $tail = [regex]::Match($line, '\s+(/D=|_\?=).*$')
            $line = if ($tail.Success) { $line.Substring(0, $tail.Index) + ' /S' + $line.Substring($tail.Index) } else { "$line /S" }
        }
        return [pscustomobject]@{ Line = $line; Method = 'NSIS (/S)' }
    }
    return $null
}

function Get-UninstallCommand {
    # ExtraArguments: switches the admin named for this product ("UninstallArguments" in JSON).
    # They are added to the UninstallString (or, for MSI, to the msiexec call) and count as silent.
    param($Entry, [switch]$Silent, [string]$MsiLogDir, [string]$ExtraArguments)

    $quiet = $Entry.QuietUninstallString
    $normal = $Entry.UninstallString
    $productCode = Get-MsiProductCode $quiet, $normal, $Entry.KeyName
    $looksMsi = "$quiet $normal" -match '(?i)\bmsiexec(\.exe)?\b|\.msi"?(\s|$)'
    # A GUID key name alone does not prove an MSI product (WiX Burn and InstallShield use them too).
    $isMsi = $productCode -and ($Entry.WindowsInstaller -or $looksMsi -or (Test-MsiProductRegistered $productCode))

    $line = $null; $method = $null
    $base = if ($normal) { $normal } else { $quiet }
    if ($ExtraArguments -and $base -and -not $isMsi -and $base -notmatch '(?i)\bmsiexec(\.exe)?\b|\.msi"?(\s|$)') {
        $line, $method = "$base $ExtraArguments", 'UninstallString + UninstallArguments'
    }
    elseif (-not $Silent) {
        if ($normal) { $line, $method = $normal, 'UninstallString' }
        elseif ($quiet) { $line, $method = $quiet, 'QuietUninstallString' }
    }
    elseif ($quiet) { $line, $method = $quiet, 'QuietUninstallString' }
    elseif ($normal -match '(?i)\bmsiexec(\.exe)?\b|\.msi"?(\s|$)') { $line, $method = $normal, 'MSI' }
    elseif (-not $isMsi) {
        $vendor = Get-VendorSilentCommand $normal
        if ($vendor) { $line, $method = $vendor.Line, $vendor.Method }
    }
    if (-not $line -and $isMsi) { $line, $method = "msiexec.exe /x $productCode", 'MSI (ProductCode)' }
    if (-not $line) { return $null }

    try { $cmd = Split-CommandLine $line } catch { return $null }

    $msiLog = $null
    if ($cmd.File -match '(?i)(^|\\)msiexec(\.exe)?$' -or $cmd.File -match '(?i)\.msi$') {
        $arguments = if ($cmd.File -match '(?i)\.msi$') { "/x `"$($cmd.File)`" $($cmd.Arguments)" } else { $cmd.Arguments }
        if ($MsiLogDir) {
            $logName = if ($productCode) { $productCode.Trim('{}') } else { Get-Date -Format 'yyyyMMdd_HHmmssfff' }
            $msiLog = "$($MsiLogDir.TrimEnd('\'))\MSI_$logName.log"
        }
        $file = "$env:SystemRoot\System32\msiexec.exe"
        $arguments = Format-MsiArguments -Arguments $arguments -ProductCode $productCode -Silent:$Silent -LogFile $msiLog
        if ($ExtraArguments) { $arguments = "$arguments $ExtraArguments"; $method = "$method + UninstallArguments" }
        $isMsiCommand = $true
    }
    elseif ($cmd.File -match '(?i)\.(cmd|bat)$') {
        $file = if ($env:ComSpec) { $env:ComSpec } else { 'cmd.exe' }
        $arguments = "/d /s /c `"`"$($cmd.File)`" $($cmd.Arguments)`""
        $isMsiCommand = $false
    }
    else { $file, $arguments, $isMsiCommand = $cmd.File, $cmd.Arguments, $false }

    $display = if ($file -match '\s') { "`"$file`"" } else { $file }
    return [pscustomobject]@{
        File = $file; Arguments = $arguments; IsMsi = $isMsiCommand; Method = $method; MsiLog = $msiLog
        Display = "$display $arguments".Trim()
    }
}

function Test-SetupProcess {
    # Self-extracting/self-copying uninstallers (NSIS, Inno) continue from %TEMP% after the
    # started process has exited. Only those children are awaited - not a browser it opened.
    param($Process)
    return ($Process.ExecutablePath -match '(?i)\\(System)?Temp\\') -or ($Process.Name -match '(?i)^(msiexec|Au_|Un_[A-Z]|unins\d{3})\.exe$|\.tmp$')
}

function Invoke-Uninstaller {
    param($Command, [int]$TimeoutMinutes, [switch]$Hidden)

    $start = Get-Date
    $deadline = $start.AddMinutes($TimeoutMinutes)
    $params = @{ FilePath = $Command.File; PassThru = $true; ErrorAction = 'Stop' }
    if ($Command.Arguments) { $params.ArgumentList = $Command.Arguments }
    if ($Hidden) { $params.WindowStyle = 'Hidden' }
    $dir = Split-Path -Parent $Command.File
    if ($dir -and (Test-Path -LiteralPath $dir -PathType Container)) { $params.WorkingDirectory = $dir }

    try { $process = Start-Process @params }
    catch { return [pscustomobject]@{ ExitCode = $null; Error = "Cannot start: $($_.Exception.Message)" } }
    $null = $process.Handle # keeps ExitCode readable after the process has exited

    if (-not $process.WaitForExit([int]($deadline - (Get-Date)).TotalMilliseconds)) {
        return [pscustomobject]@{ ExitCode = $null; Error = "Timeout after $TimeoutMinutes minutes; uninstaller (PID $($process.Id)) is still running." }
    }

    $tree = [System.Collections.Generic.HashSet[int]]::new()
    [void]$tree.Add($process.Id)
    while ($true) {
        $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, ExecutablePath, CreationDate -ErrorAction SilentlyContinue)
        do {
            $added = $false
            foreach ($p in $all) {
                if ($tree.Contains([int]$p.ParentProcessId) -and $p.CreationDate -ge $start -and $tree.Add([int]$p.ProcessId)) { $added = $true }
            }
        } while ($added)
        $waiting = @($all | Where-Object { $_.ProcessId -ne $process.Id -and $tree.Contains([int]$_.ProcessId) -and (Test-SetupProcess $_) })
        if (-not $waiting.Count) { break }
        if ((Get-Date) -gt $deadline) {
            return [pscustomobject]@{ ExitCode = $null; Error = "Timeout after $TimeoutMinutes minutes; setup process $($waiting[0].Name) (PID $($waiting[0].ProcessId)) is still running." }
        }
        Start-Sleep -Seconds 2
    }
    return [pscustomobject]@{ ExitCode = $process.ExitCode; Error = $null }
}

#endregion

#region Path safety and deletion

function Get-ExpandedPathPattern {
    param([string]$Path)
    $p = [Environment]::ExpandEnvironmentVariables($Path.Trim())
    if ($p -notmatch '^[A-Za-z]:\\') { throw "Not a local absolute path: $Path" }
    if ($p -match '^[A-Za-z]:\\*$') { throw "A drive root is never deleted: $Path" } # "C:" alone would mean the current folder
    $leaf = ($p.TrimEnd('\') -split '\\')[-1]
    if ($leaf -notmatch '[^*?\[\]]') { throw "The last part of a path needs literal text, not only wildcards: $Path" }
    return $p.TrimEnd('\')
}

function Get-UserProfilePaths {
    $list = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
    Get-ChildItem -LiteralPath $list -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' } | ForEach-Object {
        $path = [Environment]::ExpandEnvironmentVariables("$($_.GetValue('ProfileImagePath'))")
        if ($path -and (Test-Path -LiteralPath $path -PathType Container)) { $path }
    }
}

# Inside every user profile (also orphaned ones) these folders and all their parents are protected.
$ProfileFolders = 'AppData\Local\Programs', 'AppData\Local\Temp', 'AppData\Local\Microsoft\Windows', 'AppData\LocalLow',
    'AppData\Roaming\Microsoft\Windows\Start Menu\Programs', 'Desktop', 'Documents', 'Downloads', 'Favorites', 'Music',
    'Pictures', 'Videos', 'Saved Games', 'Contacts', 'Links', 'Searches', 'OneDrive*\Desktop', 'OneDrive*\Documents', 'OneDrive*\Pictures'

function Get-ProfilesDirectory {
    $dir = (Get-ItemProperty -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue).ProfilesDirectory
    if (-not $dir) { $dir = "$env:SystemDrive\Users" }
    return [Environment]::ExpandEnvironmentVariables($dir).TrimEnd('\')
}

function Get-ProtectedPaths {
    # Folders that are never deleted, and whose parents are never deleted.
    $paths = [System.Collections.Generic.List[string]]::new()
    foreach ($folder in [Enum]::GetValues([Environment+SpecialFolder])) { $paths.Add([Environment]::GetFolderPath($folder)) }
    foreach ($var in 'SystemDrive', 'windir', 'ProgramFiles', 'ProgramW6432', 'ProgramFiles(x86)', 'CommonProgramFiles',
        'CommonProgramW6432', 'CommonProgramFiles(x86)', 'ProgramData', 'PUBLIC', 'ALLUSERSPROFILE') {
        $paths.Add([Environment]::GetEnvironmentVariable($var))
    }
    foreach ($sub in 'Microsoft', 'Package Cache', 'Microsoft\Windows\Start Menu\Programs') { $paths.Add("$env:ProgramData\$sub") }
    foreach ($sub in 'WindowsApps', 'Microsoft', 'Windows Defender', 'Recovery', 'System Volume Information', '$Recycle.Bin', 'Boot') {
        $paths.Add("$env:ProgramFiles\$sub"); $paths.Add("${env:ProgramFiles(x86)}\$sub"); $paths.Add("$env:SystemDrive\$sub")
    }
    return @($paths | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') } | Sort-Object -Unique)
}

function Test-SafeDeletePath {
    # Returns why a (normalized, absolute) path must not be deleted, or $null if it may be.
    param([string]$Path, [string[]]$Protected, [string]$WindowsDir, [string]$ProfilesDir)
    $p = $Path.TrimEnd('\')
    if ($p -notmatch '^[A-Za-z]:\\[^\\]') { return 'not a folder below a drive root' }
    if ($WindowsDir -and ($p -ieq $WindowsDir -or $p.StartsWith("$WindowsDir\", [StringComparison]::OrdinalIgnoreCase))) { return 'inside the Windows folder' }
    foreach ($protectedPath in @($Protected) + $ProfilesDir) {
        if (-not $protectedPath) { continue }
        if ($p -ieq $protectedPath) { return 'protected folder' }
        if ($protectedPath.StartsWith("$p\", [StringComparison]::OrdinalIgnoreCase)) { return "contains the protected folder $protectedPath" }
    }
    if ($ProfilesDir -and $p.StartsWith("$ProfilesDir\", [StringComparison]::OrdinalIgnoreCase)) {
        $inProfile = ($p.Substring($ProfilesDir.Length + 1) -split '\\', 2)[1]
        if (-not $inProfile) { return 'user profile folder' }
        foreach ($folder in $ProfileFolders) {
            $parts = $folder -split '\\'
            for ($i = 0; $i -lt $parts.Count; $i++) {
                if ($inProfile -like ($parts[0..$i] -join '\')) { return "user profile folder ($folder)" }
            }
        }
    }
    return $null
}

function Get-SafeDeleteError {
    param([string]$Path)
    if (-not $script:ProtectedPaths) { $script:ProtectedPaths = Get-ProtectedPaths; $script:ProfilesDir = Get-ProfilesDirectory }
    try { $full = [IO.Path]::GetFullPath($Path) } catch { return 'invalid path' }
    return Test-SafeDeletePath -Path $full -Protected $script:ProtectedPaths -WindowsDir $env:windir.TrimEnd('\') -ProfilesDir $script:ProfilesDir
}

function Get-RealPath {
    # Long names instead of 8.3 names (PROGRA~1), and no links in the parent folders
    # (C:\Documents and Settings, All Users): every check then sees the folder that is deleted.
    param([string]$Path)
    $parts = [IO.Path]::GetFullPath($Path).TrimEnd('\') -split '\\'
    $real = $parts[0]
    for ($i = 1; $i -lt $parts.Count; $i++) {
        $found = @(([IO.DirectoryInfo]"$real\").GetFileSystemInfos($parts[$i]))
        if ($found.Count -ne 1) { throw "not found: $real\$($parts[$i])" }
        if ($i -lt $parts.Count - 1 -and ($found[0].Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "path goes through the link $($found[0].FullName)" }
        $real = "$real\$($found[0].Name)"
    }
    return $real
}

function Resolve-PathPattern {
    param([string]$Pattern)
    $p = Get-ExpandedPathPattern $Pattern
    if (Test-Path -LiteralPath $p) { return , $p }
    if (-not [Management.Automation.WildcardPattern]::ContainsWildcardCharacters($p)) { return @() }
    return @(Get-Item -Path $p -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName.TrimEnd('\') } | Sort-Object -Unique)
}

function Remove-PathSafely {
    # Remove-Item -Recurse in Windows PowerShell follows junctions into their targets.
    # This removes links themselves and only recurses into real folders.
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $isLink = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
    if ($item -is [IO.DirectoryInfo] -and -not $isLink) {
        foreach ($child in $item.GetFileSystemInfos()) { Remove-PathSafely $child.FullName }
    }
    if ($item.Attributes -band [IO.FileAttributes]::ReadOnly) { $item.Attributes = $item.Attributes -band -bnot [IO.FileAttributes]::ReadOnly }
    if ($item -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($item.FullName, $false) } else { [IO.File]::Delete($item.FullName) }
}

function Get-UsedFolders {
    # Folders that software which stays installed still uses: never delete these or their parents.
    param([object[]]$Entries)
    foreach ($e in $Entries) {
        if ($e.InstallLocation) { $e.InstallLocation.TrimEnd('\') }
        foreach ($cmd in $e.UninstallString, ($e.DisplayIcon -replace ',\s*-?\d+$', '')) {
            if (-not $cmd) { continue }
            try { $file = (Split-CommandLine $cmd).File } catch { continue }
            if ($file -match '^[A-Za-z]:\\' -and $file -notmatch '(?i)\\msiexec\.exe$') { Split-Path -Parent $file }
        }
    }
}

function Remove-Folder {
    # Deletes one resolved path with every safety check. Returns $true when it is gone.
    # SkipUnsafe: for folders found automatically, a refused folder is kept without an error.
    param([string]$Path, [string]$Type, [string[]]$UsedFolders, [switch]$StopProcesses, [switch]$RemoveEmptyParent, [switch]$SkipUnsafe)

    $reason = $null
    try { $Path = Get-RealPath $Path } catch { $reason = $_.Exception.Message }
    if (-not $reason) { $reason = Get-SafeDeleteError $Path }
    if (-not $reason) {
        try { if ((Get-Acl -LiteralPath $Path).Owner -match 'TrustedInstaller') { $reason = 'owned by Windows (TrustedInstaller)' } } catch { }
    }
    if (-not $reason) {
        $user = @($UsedFolders | Where-Object { $_ -ieq $Path -or $_.StartsWith("$Path\", [StringComparison]::OrdinalIgnoreCase) }) | Select-Object -First 1
        if ($user) { $reason = "still used by installed software ($user)" }
    }
    if ($reason -and $SkipUnsafe) { Write-Line "  Kept: $Path - $reason"; return $false }
    if ($reason) {
        Write-Line "  Not deleted: $Path - $reason" Warn
        Add-Result -Type $Type -Name $Path -Status Failed -Message "Not deleted: $reason"
        return $false
    }
    if ($StopProcesses) { Stop-ProcessesInFolder $Path }
    if (-not (Test-ShouldProcess -Target $Path -Action 'Delete recursively' -Type $Type -Name $Path)) { return $false }

    try {
        Remove-PathSafely $Path
        Write-Line "  Deleted: $Path"
        Add-Result -Type $Type -Name $Path -Status OK -Message 'Deleted'
        [void]$script:ShortcutRoots.Add($Path)
    }
    catch {
        Write-Line "  Delete failed: $Path - $($_.Exception.Message)" Fail
        Add-Result -Type $Type -Name $Path -Status Failed -Message $_.Exception.Message
        return $false
    }

    $parent = Split-Path -Parent $Path
    if ($RemoveEmptyParent -and $parent -and -not (Get-SafeDeleteError $parent) -and
        -not @(Get-ChildItem -LiteralPath $parent -Force -ErrorAction SilentlyContinue).Count -and
        $script:Cmdlet.ShouldProcess($parent, 'Delete empty parent folder')) {
        try { [IO.Directory]::Delete($parent, $false); Write-Line "  Deleted empty parent folder: $parent" }
        catch { Write-Line "  Empty parent folder kept: $parent - $($_.Exception.Message)" Warn }
    }
    return $true
}

function Invoke-FileCleanup {
    param([string[]]$Patterns, [string[]]$UsedFolders, [string]$Type = 'Cleanup', [switch]$StopProcesses, [switch]$SkipUnsafe)
    foreach ($pattern in @($Patterns | Where-Object { $_ } | Sort-Object -Unique)) {
        try { $targets = @(Resolve-PathPattern $pattern) }
        catch { Add-Result -Type $Type -Name $pattern -Status Failed -Message $_.Exception.Message; continue }
        if (-not $targets.Count) { Write-Line "  Not present: $pattern"; continue }
        foreach ($target in $targets) {
            [void](Remove-Folder -Path $target -Type $Type -UsedFolders $UsedFolders -StopProcesses:$StopProcesses -RemoveEmptyParent -SkipUnsafe:$SkipUnsafe)
        }
    }
}

function Stop-ProcessesInFolder {
    param([string]$Folder)
    if (-not $Folder -or (Get-SafeDeleteError $Folder)) { return } # never stop everything below e.g. Program Files
    $prefix = $Folder.TrimEnd('\') + '\'
    foreach ($p in @(Get-CimInstance Win32_Process -Property ProcessId, Name, ExecutablePath -ErrorAction SilentlyContinue)) {
        if ($p.ProcessId -eq $PID -or -not $p.ExecutablePath -or -not $p.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not $script:Cmdlet.ShouldProcess("$($p.Name) (PID $($p.ProcessId))", 'Stop process')) { continue }
        try { Stop-Process -Id $p.ProcessId -Force -Confirm:$false -ErrorAction Stop; Write-Line "  Stopped process: $($p.Name) (PID $($p.ProcessId))" }
        catch { Write-Line "  Cannot stop $($p.Name) (PID $($p.ProcessId)): $($_.Exception.Message)" Warn }
    }
}

#endregion

#region Registry cleanup

function ConvertTo-RegistryProviderPath {
    # Allow-list: SOFTWARE\<Vendor>[\...] (also WOW6432Node) and single, exactly named Uninstall entries.
    param([string]$Path)
    $hives = @{ HKLM = 'HKEY_LOCAL_MACHINE'; HKEY_LOCAL_MACHINE = 'HKEY_LOCAL_MACHINE'; HKCU = 'HKEY_CURRENT_USER'; HKEY_CURRENT_USER = 'HKEY_CURRENT_USER'; HKU = 'HKEY_USERS'; HKEY_USERS = 'HKEY_USERS' }
    if ($Path.Trim() -notmatch '^(?<hive>[A-Za-z_]+):?\\(?<sub>.+?)\\?$' -or -not $hives.ContainsKey($Matches.hive)) {
        throw "Registry path must start with HKLM:\, HKCU:\ or HKU:\ - $Path"
    }
    $hive = $hives[$Matches.hive]; $sub = $Matches.sub
    $inner = $sub
    if ($hive -eq 'HKEY_USERS') {
        $sid, $inner = $sub -split '\\', 2
        if (-not $inner -or $sid -notmatch '^(S-1-5-21-[\d-]+|S-1-5-21-\*|\*)$') {
            throw "HKU paths need a user SID or * as first part, for example HKU:\*\Software\Vendor - $Path"
        }
    }
    $wild = [Management.Automation.WildcardPattern]::ContainsWildcardCharacters
    $uninstall = '(?i)^SOFTWARE\\(WOW6432Node\\)?Microsoft\\Windows\\CurrentVersion\\Uninstall\\(?<leaf>[^\\]+)$'
    if ($inner -match $uninstall) {
        if ($wild.Invoke($Matches.leaf)) { throw "Uninstall entries must be named exactly, without wildcards - $Path" }
    }
    elseif ($inner -match '(?i)^SOFTWARE\\(WOW6432Node\\)?(?<vendor>[^\\]+)(\\.*)?$') {
        $vendor = $Matches.vendor
        if ($wild.Invoke($vendor)) { throw "The vendor key must not contain wildcards - $Path" }
        if ($vendor -in 'Microsoft', 'Classes', 'Policies', 'Clients', 'RegisteredApplications', 'WOW6432Node', 'ODBC') {
            throw "Protected registry key SOFTWARE\$vendor - $Path"
        }
    }
    else { throw "Only keys below SOFTWARE\<Vendor> can be cleaned up - $Path" }
    return "Registry::$hive\$sub"
}

function Invoke-RegistryCleanup {
    param([string[]]$Paths)
    foreach ($path in @($Paths | Where-Object { $_ } | Sort-Object -Unique)) {
        try {
            $provider = ConvertTo-RegistryProviderPath $path
            $keys = @(Get-Item -Path $provider -ErrorAction SilentlyContinue)
        }
        catch { Add-Result -Type Cleanup -Name $path -Status Failed -Message $_.Exception.Message; continue }
        if (-not $keys.Count) { Write-Line "  Not present: $path"; continue }

        foreach ($key in $keys) {
            $name = $key.Name
            if (-not (Test-ShouldProcess -Target $name -Action 'Delete registry key recursively' -Type Cleanup -Name $name)) { continue }
            try {
                Remove-Item -LiteralPath $key.PSPath -Recurse -Force -Confirm:$false -ErrorAction Stop
                Write-Line "  Deleted: $name"
                Add-Result -Type Cleanup -Name $name -Status OK -Message 'Deleted'
            }
            catch {
                Write-Line "  Delete failed: $name - $($_.Exception.Message)" Fail
                Add-Result -Type Cleanup -Name $name -Status Failed -Message $_.Exception.Message
                continue
            }
            # Remove the vendor key too if this was its last product - but only inside the allow-list.
            $parent = $key.PSParentPath
            try { $parentAllowed = [bool](ConvertTo-RegistryProviderPath ($parent -replace '^.*?::', '')) } catch { $parentAllowed = $false }
            $parentKey = if ($parentAllowed) { Get-Item -LiteralPath $parent -ErrorAction SilentlyContinue }
            if ($parentKey -and $parentKey.SubKeyCount -eq 0 -and $parentKey.ValueCount -eq 0 -and $script:Cmdlet.ShouldProcess($parentKey.Name, 'Delete empty parent key')) {
                Remove-Item -LiteralPath $parent -Force -Confirm:$false -ErrorAction SilentlyContinue
                Write-Line "  Deleted empty parent key: $($parentKey.Name)"
            }
        }
    }
}

#endregion

#region Shortcuts

function Test-PathBelow {
    param([string]$Path, [string[]]$Roots)
    foreach ($root in $Roots) {
        $r = $root.TrimEnd('\')
        if ($Path -ieq $r -or $Path.StartsWith("$r\", [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Remove-DeadShortcuts {
    # Removes .lnk files whose target is gone and was inside a removed or uninstalled folder.
    param([string[]]$Roots)
    $validRoots = @($Roots | Where-Object { $_ -and -not (Get-SafeDeleteError $_) })
    if (-not $validRoots.Count) { return }

    $folders = @("$env:PUBLIC\Desktop", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs")
    foreach ($userProfile in Get-UserProfilePaths) {
        $folders += "$userProfile\Desktop", "$userProfile\OneDrive*\Desktop", "$userProfile\AppData\Roaming\Microsoft\Windows\Start Menu\Programs",
            "$userProfile\AppData\Roaming\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"
    }
    try { $shell = New-Object -ComObject WScript.Shell } catch { Write-Line "Shortcut cleanup skipped: $($_.Exception.Message)" Warn; return }

    $shown = $false
    foreach ($link in @(Get-ChildItem -Path $folders -Filter *.lnk -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        try { $target = $shell.CreateShortcut($link.FullName).TargetPath } catch { continue }
        # Empty target = advertised MSI shortcut, which Windows Installer removes itself.
        if (-not $target -or -not (Test-PathBelow $target $validRoots) -or (Test-Path -LiteralPath $target)) { continue }
        if (-not (Test-ShouldProcess -Target $link.FullName -Action 'Delete shortcut' -Type Cleanup -Name $link.FullName)) { continue }
        try {
            Remove-Item -LiteralPath $link.FullName -Force -Confirm:$false -ErrorAction Stop
            if (-not $shown) { Write-Line 'Shortcuts'; $shown = $true }
            Write-Line "  Deleted: $($link.FullName)"
            Add-Result -Type Cleanup -Name $link.FullName -Status OK -Message 'Shortcut deleted'
            $dir = $link.DirectoryName
            try { if ($dir -match '\\Start Menu\\Programs\\.+' -and -not @(Get-ChildItem -LiteralPath $dir -Force).Count) { [IO.Directory]::Delete($dir, $false) } } catch { }
        }
        catch { Add-Result -Type Cleanup -Name $link.FullName -Status Failed -Message $_.Exception.Message }
    }
    if ($shown) { Write-Line '' }
}

#endregion

#region Orphaned references

function Get-CommandFile {
    # The absolute file of a command line, or $null.
    param([string]$CommandLine)
    if (-not $CommandLine) { return $null }
    try { $file = (Split-CommandLine $CommandLine).File } catch { return $null }
    if ($file -match '^[A-Za-z]:\\') { return $file }
    return $null
}

function Test-OrphanedTarget {
    # True if the file was inside a removed folder and is gone now.
    param([string]$File, [string[]]$Roots)
    return [bool]($File -and (Test-PathBelow $File $Roots) -and -not (Test-Path -LiteralPath $File))
}

function Remove-OrphanedItem {
    param([string]$Kind, [string]$Name, [string]$Target, [scriptblock]$Remove)
    if (-not $script:OrphanHeader) { Write-Line 'Orphaned references'; $script:OrphanHeader = $true }
    if (-not (Test-ShouldProcess -Target $Name -Action "Remove orphaned $Kind (target $Target is gone)" -Type Cleanup -Name $Name)) { return }
    try {
        & $Remove
        Write-Line "  Removed: $Name"
        Add-Result -Type Cleanup -Name $Name -Status OK -Message "Orphaned $Kind removed"
    }
    catch {
        Write-Line "  Cannot remove: $Name - $($_.Exception.Message)" Fail
        Add-Result -Type Cleanup -Name $Name -Status Failed -Message $_.Exception.Message
    }
}

function Remove-OrphanedReferences {
    # Removes entries that start a file which was inside a removed folder and is gone now:
    # Run/RunOnce values, App Paths, uninstall entries, services, scheduled tasks and firewall rules.
    # Each scope is checked and cleaned before the next, so keys shared by both registry views are seen once.
    param([string[]]$Roots)
    $validRoots = @($Roots | Where-Object { $_ -and -not (Get-SafeDeleteError $_) })
    if (-not $validRoots.Count) { return }
    $script:OrphanHeader = $false

    $scopes = [System.Collections.Generic.List[object]]::new()
    $views = if ([Environment]::Is64BitOperatingSystem) { 'Registry64', 'Registry32' } else { , 'Default' }
    foreach ($view in $views) {
        $label = if ($view -eq 'Registry32') { 'HKLM\SOFTWARE\WOW6432Node' } else { 'HKLM\SOFTWARE' }
        $scopes.Add(@([Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view), 'SOFTWARE', $label))
    }
    try {
        $users = [Microsoft.Win32.RegistryKey]::OpenBaseKey('Users', 'Default')
        foreach ($sid in $users.GetSubKeyNames() -match '^S-1-5-21-[\d-]+$') { $scopes.Add(@($users, "$sid\Software", "HKU\$sid\Software")) }
    }
    catch { Write-Line "Cannot read HKEY_USERS: $($_.Exception.Message)" Warn }

    $cv = 'Microsoft\Windows\CurrentVersion'
    foreach ($s in $scopes) {
        $base, $prefix, $label = $s
        try {
            foreach ($run in 'Run', 'RunOnce') {
                $key = $base.OpenSubKey("$prefix\$cv\$run", $true)
                if (-not $key) { continue }
                foreach ($value in $key.GetValueNames()) {
                    $file = Get-CommandFile "$($key.GetValue($value))"
                    if (-not (Test-OrphanedTarget $file $validRoots)) { continue }
                    Remove-OrphanedItem -Kind "$run entry" -Name "$label\$cv\$run\$value" -Target $file -Remove {
                        $key.DeleteValue($value)
                        foreach ($approved in 'Run', 'Run32') {
                            $k = $base.OpenSubKey("$prefix\$cv\Explorer\StartupApproved\$approved", $true)
                            if ($k) { $k.DeleteValue($value, $false); $k.Dispose() }
                        }
                    }.GetNewClosure()
                }
                $key.Dispose()
            }
            foreach ($list in 'App Paths', 'Uninstall') {
                $key = $base.OpenSubKey("$prefix\$cv\$list", $true)
                if (-not $key) { continue }
                foreach ($name in $key.GetSubKeyNames()) {
                    $sub = $key.OpenSubKey($name)
                    if (-not $sub) { continue }
                    $file = if ($list -eq 'App Paths') { [Environment]::ExpandEnvironmentVariables("$($sub.GetValue(''))".Trim().Trim('"')) }
                    else { Get-CommandFile $(if ("$($sub.GetValue('UninstallString'))") { "$($sub.GetValue('UninstallString'))" } else { "$($sub.GetValue('QuietUninstallString'))" }) }
                    $sub.Dispose()
                    if (-not (Test-OrphanedTarget $file $validRoots)) { continue }
                    $kind = if ($list -eq 'App Paths') { 'App Paths entry' } else { 'uninstall entry' }
                    Remove-OrphanedItem -Kind $kind -Name "$label\$cv\$list\$name" -Target $file -Remove { $key.DeleteSubKeyTree($name) }.GetNewClosure()
                }
                $key.Dispose()
            }
        }
        catch { Write-Line "Cannot check $label for orphaned entries: $($_.Exception.Message)" Warn }
    }

    foreach ($service in @(Get-CimInstance Win32_Service -Property Name, PathName -ErrorAction SilentlyContinue)) {
        $file = Get-CommandFile $service.PathName
        if (-not (Test-OrphanedTarget $file $validRoots)) { continue }
        $serviceName = $service.Name
        Remove-OrphanedItem -Kind 'service' -Name "Service $serviceName" -Target $file -Remove {
            $out = & sc.exe delete $serviceName 2>&1
            if ($LASTEXITCODE -ne 0) { throw "sc.exe delete returned $LASTEXITCODE`: $out" }
        }.GetNewClosure()
    }

    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop) } catch { $tasks = @() }
    foreach ($task in $tasks) {
        $files = @($task.Actions | Where-Object { $_.Execute } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_.Execute.Trim().Trim('"')) })
        # Only when every program the task starts is gone.
        if (-not $files.Count -or @($files | Where-Object { -not (Test-OrphanedTarget $_ $validRoots) }).Count) { continue }
        $taskName = $task.TaskName; $taskPath = $task.TaskPath
        Remove-OrphanedItem -Kind 'scheduled task' -Name "Scheduled task $taskPath$taskName" -Target $files[0] -Remove {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false -ErrorAction Stop
        }.GetNewClosure()
    }

    # Local firewall rules only; rules from Group Policy are stored elsewhere and stay.
    $rules = 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'
    $ruleKey = Get-Item -LiteralPath $rules -ErrorAction SilentlyContinue
    foreach ($id in @(if ($ruleKey) { $ruleKey.GetValueNames() })) {
        if ("$($ruleKey.GetValue($id))" -notmatch '\|App=(?<app>[^|]+)\|') { continue }
        $file = [Environment]::ExpandEnvironmentVariables($Matches.app)
        if (-not (Test-OrphanedTarget $file $validRoots)) { continue }
        $ruleId = $id
        Remove-OrphanedItem -Kind 'firewall rule' -Name "Firewall rule $ruleId" -Target $file -Remove {
            Remove-NetFirewallRule -Name $ruleId -ErrorAction Stop
        }.GetNewClosure()
    }
    if ($script:OrphanHeader) { Write-Line '' }
}

#endregion

#region Workflow

function Invoke-AppxRemoval {
    param([string[]]$Patterns)
    if (-not $Patterns.Count) { return }
    Write-Line 'AppX packages'
    try { $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop) }
    catch { $provisioned = @(); Add-Result -Type AppX -Name 'Provisioned package search' -Status Failed -Message $_.Exception.Message }
    try { $installed = @(Get-AppxPackage -AllUsers -ErrorAction Stop) }
    catch { $installed = @(); Add-Result -Type AppX -Name 'Package search' -Status Failed -Message $_.Exception.Message }

    foreach ($pattern in $Patterns) {
        # Provisioned copy first, so new user profiles do not get the app back.
        $found = @($provisioned | Where-Object { $_.DisplayName -like $pattern } | ForEach-Object {
                [pscustomobject]@{ Name = "$($_.DisplayName) (provisioned)"; Remove = { param($p) Remove-AppxProvisionedPackage -Online -PackageName $p -ErrorAction Stop | Out-Null }; Id = $_.PackageName } }) +
            @($installed | Where-Object { $_.Name -like $pattern } | ForEach-Object {
                [pscustomobject]@{ Name = $_.PackageFullName; Remove = { param($p) Remove-AppxPackage -Package $p -AllUsers -ErrorAction Stop }; Id = $_.PackageFullName } })
        if (-not $found.Count) { Write-Line "  No package matches '$pattern'."; continue }
        foreach ($pkg in $found) {
            if (-not (Test-ShouldProcess -Target $pkg.Name -Action 'Remove AppX package for all users' -Type AppX -Name $pkg.Name)) { continue }
            try { & $pkg.Remove $pkg.Id; Write-Line "  Removed: $($pkg.Name)" Ok; Add-Result -Type AppX -Name $pkg.Name -Status OK }
            catch { Write-Line "  Failed: $($pkg.Name) - $($_.Exception.Message)" Fail; Add-Result -Type AppX -Name $pkg.Name -Status Failed -Message $_.Exception.Message }
        }
    }
    Write-Line ''
}

function Invoke-SoftwareGroup {
    param($Group, [int]$Number, [int]$Count, [object[]]$Entries, $Plan, $Processed, $Removed)

    $matched = @($Entries | Where-Object { Test-EntryMatch $_ $Group.Name $Group.Publisher $Group.Version } | Sort-Object DisplayName, DisplayVersion)
    Write-Line ("Software {0}/{1}: name '{2}', publisher '{3}', version '{4}' - {5} found" -f $Number, $Count, $Group.Name,
        $(if ($Group.Publisher) { $Group.Publisher } else { '*' }), $(if ($Group.Version) { $Group.Version } else { '*' }), $matched.Count)

    $planned = $false; $succeeded = $false; $failed = $false
    $locations = [System.Collections.Generic.List[string]]::new()
    $products = [System.Collections.Generic.List[string]]::new() # MSI product codes for the component cleanup

    foreach ($entry in $matched) {
        $name = "$($entry.DisplayName) $($entry.DisplayVersion)".Trim()
        $id = Get-EntryIdentity $entry
        if (-not $Processed.Add($id)) {
            # Matched by an earlier filter as well: its result counts here too.
            if ($Removed.Contains($id)) { $planned = $succeeded = $true } else { $failed = $true }
            continue
        }
        if (-not $WhatIfPreference -and -not (Test-EntryPresent $entry)) {
            Write-Line "  $name - already removed"
            [void]$Removed.Add($id)
            if ($entry.InstallLocation) { $locations.Add($entry.InstallLocation) }
            if ($id -like 'MSI:*') { $products.Add($id.Substring(4)) }
            continue
        }

        $command = Get-UninstallCommand -Entry $entry -Silent:$Plan.Silent -MsiLogDir $script:LogDir -ExtraArguments $Group.UninstallArguments
        if (-not $command) {
            $why = if ($Plan.Silent) { 'no known silent uninstall method' } else { 'no uninstall command' }
            Write-Line "  $name - skipped: $why ($($entry.Source))" Warn
            Add-Result -Type Software -Name $name -Status Failed -Message "Skipped: $why" -Detail $entry.Source
            $failed = $true
            continue
        }
        $planned = $true
        if ($Plan.StopProcesses -and $entry.InstallLocation) { Stop-ProcessesInFolder $entry.InstallLocation }
        if (-not (Test-ShouldProcess -Target $name -Action "Uninstall ($($command.Method)): $($command.Display)" -Type Software -Name $name)) {
            if ($WhatIfPreference) {
                [void]$Removed.Add($id)
                if ($entry.InstallLocation) { $locations.Add($entry.InstallLocation) }
                if ($id -like 'MSI:*') { $products.Add($id.Substring(4)) }
            }
            continue
        }

        Write-Line "  $name - uninstalling ($($command.Method))"
        Write-Line "    $($command.Display)"
        $run = Invoke-Uninstaller -Command $command -TimeoutMinutes $Plan.TimeoutMinutes -Hidden:$Plan.Silent
        $code = $run.ExitCode
        $text = if ($run.Error) { $run.Error } else { Get-ExitCodeText $code $command.IsMsi }
        # 1605/1614 = "unknown product": only fine if the entry is really gone (a per-user MSI run as SYSTEM also returns 1605).
        $ok = $code -in 0, 1641, 3010 -or ($command.IsMsi -and $code -in 1605, 1614 -and -not (Test-EntryPresent $entry))
        if ($code -in 1641, 3010) { $script:RebootRequired = $true }

        if ($ok) {
            Write-Line "    OK (exit code $code)" Ok
            Add-Result -Type Software -Name $name -Status OK -Code $code -Message $text
            $succeeded = $true
            [void]$Removed.Add($id)
            if ($entry.InstallLocation) { $locations.Add($entry.InstallLocation) }
            if ($id -like 'MSI:*') { $products.Add($id.Substring(4)) }
            foreach ($root in (Get-UsedFolders @($entry))) { [void]$script:ShortcutRoots.Add($root) }
        }
        else {
            $hint = if ($null -ne $code) { $ExitCodeHints[[int]$code] }
            Write-Line "    FAILED (exit code $code): $text" Fail
            if ($hint) { Write-Line "    Hint: $hint" Warn }
            Add-Result -Type Software -Name $name -Status Failed -Code $code -Message $text -Hint $hint -Detail $command.MsiLog
            $failed = $true
        }
    }
    Write-Line ''
    $eligible = $(if ($WhatIfPreference) { $planned } else { $succeeded }) -and -not $failed
    return [pscustomobject]@{ Group = $Group; Eligible = $eligible; Locations = @($locations); Products = @($products) }
}

function Get-MsiCleanupTargets {
    # Leftover component folders and registry keys of these MSI products that exist and may be cleaned.
    param([string[]]$Products, [string[]]$RemovedProducts)
    if (-not @($Products).Count -or -not $script:MsiComponents.Count) { return [pscustomobject]@{ Files = @(); Registry = @() } }
    $leftovers = @(Get-MsiLeftovers -Components $script:MsiComponents -Products $Products -RemovedProducts $RemovedProducts)
    $files = @($leftovers | Where-Object Kind -eq 'Folder' | ForEach-Object Path | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
    $keys = @($leftovers | Where-Object Kind -eq 'Registry' | ForEach-Object Path | Where-Object {
            -not [Management.Automation.WildcardPattern]::ContainsWildcardCharacters($_) -and -not (Test-CleanupPattern $_ -Registry) -and
            (Test-Path -LiteralPath (ConvertTo-RegistryProviderPath $_))
        })
    return [pscustomobject]@{ Files = $files; Registry = $keys }
}

function Invoke-Cleanup {
    param([object[]]$GroupResults, $Plan, [object[]]$Remaining, [string[]]$RemovedProducts)

    $used = @(Get-UsedFolders $Remaining | Sort-Object -Unique)
    $jobs = @(foreach ($r in $GroupResults) {
            $g = $r.Group
            $msi = if ($g.CleanupFiles) { Get-MsiCleanupTargets $r.Products $RemovedProducts }
            [pscustomobject]@{ Label = "'$($g.Name)'"; Eligible = $r.Eligible; Registry = $g.CleanupRegistryPath
                Files = @($g.CleanupFilesPath) + @(if ($g.CleanupFiles) { $r.Locations | Where-Object { Test-Path -LiteralPath $_ } })
                MsiFiles = @($msi.Files); MsiRegistry = @($msi.Registry) }
        })
    if ($Plan.CleanupFiles -or $Plan.CleanupFilesPath.Count -or $Plan.CleanupRegistryPath.Count) {
        $msi = if ($Plan.CleanupFiles) { Get-MsiCleanupTargets @($GroupResults | ForEach-Object { $_.Products }) $RemovedProducts }
        $jobs += [pscustomobject]@{
            Label = 'all software'; Eligible = $GroupResults.Count -and -not @($GroupResults | Where-Object { -not $_.Eligible }).Count
            Registry = $Plan.CleanupRegistryPath
            Files = @($Plan.CleanupFilesPath) + @(if ($Plan.CleanupFiles) { $GroupResults | ForEach-Object { $_.Locations } | Where-Object { Test-Path -LiteralPath $_ } })
            MsiFiles = @($msi.Files); MsiRegistry = @($msi.Registry)
        }
    }

    foreach ($job in $jobs) {
        $files = @($job.Files | Where-Object { $_ })
        $keys = @($job.Registry | Where-Object { $_ })
        $msiFiles = @($job.MsiFiles | Where-Object { $_ -and $files -notcontains $_ })
        $msiKeys = @($job.MsiRegistry | Where-Object { $_ })
        if (-not ($files.Count -or $keys.Count -or $msiFiles.Count -or $msiKeys.Count)) { continue }
        if (-not $job.Eligible) { Write-Line "Cleanup for $($job.Label) skipped: the uninstall did not fully succeed." Warn; continue }
        Write-Line "Cleanup for $($job.Label)"
        Invoke-FileCleanup -Patterns $files -UsedFolders $used -StopProcesses:$Plan.StopProcesses
        if ($msiFiles.Count -or $msiKeys.Count) { Write-Line '  Windows Installer components:' }
        Invoke-FileCleanup -Patterns $msiFiles -UsedFolders $used -StopProcesses:$Plan.StopProcesses -SkipUnsafe
        Invoke-RegistryCleanup -Paths (@($keys) + @($msiKeys))
        Write-Line ''
    }
}

function Complete-Run {
    $exitCode = Get-ExitCode -Results $script:Results -Preview $WhatIfPreference -Restart ($RebootRequired -and $PassRestart)
    $ok = @($script:Results | Where-Object { $_.Status -eq 'OK' })
    $failed = @($script:Results | Where-Object { $_.Status -eq 'Failed' })
    $preview = @($script:Results | Where-Object { $_.Status -eq 'Preview' })

    Write-Line ('-' * 72)
    if ($WhatIfPreference) { Write-Line "Preview: $($preview.Count) planned action(s), nothing was changed." }
    Write-Line "Succeeded: $($ok.Count)   Failed: $($failed.Count)"
    foreach ($r in $ok) { Write-Line "  OK      $($r.Type): $($r.Name)" Ok }
    foreach ($r in $failed) {
        $code = if ($null -ne $r.Code) { " (exit code $($r.Code))" } else { '' }
        Write-Line "  FAILED  $($r.Type): $($r.Name)$code - $($r.Message)" Error
        if ($r.Hint) { Write-Line "          Hint: $($r.Hint)" Error }
        if ($r.Detail) { Write-Line "          Details: $($r.Detail)" Error }
    }
    if ($RebootRequired) { Write-Line 'A restart is required to complete the uninstall.' Warn }

    $status = switch ($exitCode) {
        0 { if (-not ($ok.Count -or $failed.Count -or $preview.Count)) { 'Nothing found' } elseif ($RebootRequired) { 'Success, restart required' } else { 'Success' } }
        1 { 'Nothing succeeded' }
        2 { 'Partly successful' }
        4 { 'Cleanup error' }
        3010 { 'Success, restart required' }
    }
    $bmaType = if ($exitCode -eq 0 -and -not $RebootRequired) { 1 } elseif ($exitCode -in 0, 2, 3010) { 2 } else { 4 }
    $level = @{ 1 = 'Ok'; 2 = 'Warn'; 4 = 'Fail' }[$bmaType]
    Write-Line "Result: $status (exit code $exitCode)" $level
    $bmaText = "$ToolName | $status | exit code $exitCode"
    if ($ok.Count) { $bmaText += " | OK: $(($ok | ForEach-Object Name) -join ', ')" }
    if ($failed.Count) { $bmaText += " | Failed: $(($failed | ForEach-Object { "$($_.Name): $($_.Code) $($_.Message)" }) -join '; ')" }
    Write-StatusLog -Type $bmaType -Text $bmaText
    return $exitCode
}

function ConvertTo-PsLiteral {
    param($Value)
    if ($Value -is [switch] -or $Value -is [bool]) { if ($Value) { return '$true' } else { return '$false' } }
    if ($Value -is [int]) { return "$Value" }
    if ($Value -is [array]) { return (@($Value | ForEach-Object { ConvertTo-PsLiteral $_ }) -join ',') }
    return "'" + ("$Value" -replace "'", "''") + "'"
}

#endregion

#region Main

if ($MyInvocation.InvocationName -eq '.') { return } # dot-sourced by the tests: load functions only

$Cmdlet = $PSCmdlet
$ProtectedPaths = $null

Write-Host @'
 _   _       _  __ _          _ _   _       _           _        _ _
| | | |_ __ (_)/ _(_) ___  __| | | | |_ __ (_)_ __  ___| |_ __ _| | | ___ _ __
| | | | '_ \| | |_| |/ _ \/ _` | | | | '_ \| | '_ \/ __| __/ _` | | |/ _ \ '__|
| |_| | | | | |  _| |  __/ (_| | |_| | | | | | | | \__ \ || (_| | | |  __/ |
 \___/|_| |_|_|_| |_|\___|\__,_|\___/|_| |_|_|_| |_|___/\__\__,_|_|_|\___|_|

Copyright (c) 2026 Fabio Rummel | https://github.com/fabio-r28/UnifiedUninstaller

'@

if ($Help) {
    $null = New-Item -Path "Function:\$ToolName" -Value $MyInvocation.MyCommand.ScriptBlock -Force
    Get-Help $ToolName -Detailed | Out-String -Width 120 | Write-Host
    exit 0
}

$listParams = 'SoftwareName', 'SoftwarePublisher', 'SoftwareVersion', 'AppxPackageName', 'PortablePath', 'CleanupFilesPath', 'CleanupRegistryPath'
foreach ($name in $listParams) {
    if ($PSBoundParameters.ContainsKey($name)) { $PSBoundParameters[$name] = @(Repair-ListArgument -Values $PSBoundParameters[$name] -Name $name) }
}

# A 32-bit PowerShell on 64-bit Windows (e.g. started by a 32-bit agent) sees redirected registry
# and folders, and cannot remove provisioned AppX packages: run the script again in 64-bit.
if ($PSCommandPath -and [Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $command = "& " + (ConvertTo-PsLiteral $PSCommandPath)
    foreach ($p in $PSBoundParameters.GetEnumerator()) {
        $literal = ConvertTo-PsLiteral $p.Value
        if ($literal) { $command += " -$($p.Key):$literal" }
    }
    Write-Host '32-bit PowerShell detected: restarting in 64-bit PowerShell.'
    & "$env:windir\sysnative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("$command; exit `$LASTEXITCODE")))
    exit $LASTEXITCODE
}

try {
    $BmaCmd = Get-BmaCmdPath
    if (($Log -or $LogPath) -and -not $WhatIfPreference) {
        $LogDir = if ($LogPath) { [Environment]::ExpandEnvironmentVariables($LogPath) } else { Join-Path $env:ProgramData "$ToolName\Logs" }
        try { $null = [IO.Directory]::CreateDirectory($LogDir) }
        catch { Stop-WithConfigError "Cannot create log folder $LogDir - $($_.Exception.Message)" }
        $LogFile = Join-Path $LogDir "$ToolName.log"
        [IO.File]::AppendAllText($LogFile, [Environment]::NewLine)
    }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Write-Line "$ToolName $ToolVersion | user: $($identity.Name) | admin: $isAdmin | $(if ([Environment]::Is64BitProcess) { '64' } else { '32' })-bit"
    if ($BmaCmd) { Write-Line "baramundi agent found: $BmaCmd" }
    if ($WhatIfPreference) { Write-Line 'PREVIEW MODE: nothing is changed, no log file is written.' Warn }
    if (-not $isAdmin) { Write-Line 'Not running as administrator: machine-wide software and AppX packages cannot be removed.' Warn }
    Write-Line ''

    $cli = @{}
    foreach ($name in $listParams + 'InputFile') { $cli[$name] = @($PSBoundParameters[$name] | Where-Object { $_ }) }
    $cli.InputFile = $InputFile; $cli.Silent = $Silent; $cli.StopProcesses = $StopProcesses
    $cli.TimeoutMinutes = $TimeoutMinutes; $cli.CleanupFiles = $CleanupFiles; $cli.PassRestartCode = $PassRestartCode
    $plan = Resolve-Plan $cli
    $PassRestart = $plan.PassRestartCode
    $cleanupFilesUsed = $plan.CleanupFiles -or @($plan.Groups | Where-Object CleanupFiles).Count

    Invoke-AppxRemoval -Patterns $plan.Appx

    $groupResults = @()
    if ($plan.Groups.Count) {
        $entries = @(Get-UninstallEntries)
        # Read before the uninstalls: Windows Installer forgets a product's components when it is removed.
        $msiMatched = $cleanupFilesUsed -and @($entries | Where-Object {
                $e = $_; (Get-EntryIdentity $e) -like 'MSI:*' -and @($plan.Groups | Where-Object { Test-EntryMatch $e $_.Name $_.Publisher $_.Version }).Count
            }).Count
        if ($msiMatched) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            $MsiComponents = Get-MsiComponentPaths
            Write-Line ("Windows Installer components read for the cleanup ({0:N1} s)." -f $watch.Elapsed.TotalSeconds)
            Write-Line ''
        }
        $processed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $removed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        for ($i = 0; $i -lt $plan.Groups.Count; $i++) {
            $groupResults += Invoke-SoftwareGroup -Group $plan.Groups[$i] -Number ($i + 1) -Count $plan.Groups.Count -Entries $entries -Plan $plan -Processed $processed -Removed $removed
        }
        # Failed, skipped or declined entries stay "in use": their folders are never cleaned up.
        $remaining = @(Get-UninstallEntries | Where-Object { -not $removed.Contains((Get-EntryIdentity $_)) })
    }

    if ($plan.Portable.Count) {
        Write-Line 'Portable apps'
        Invoke-FileCleanup -Patterns $plan.Portable -UsedFolders @(Get-UsedFolders $(if ($plan.Groups.Count) { $remaining } else { @(Get-UninstallEntries) })) -Type Portable -StopProcesses:$plan.StopProcesses
        Write-Line ''
    }
    if ($plan.Groups.Count) {
        $removedProducts = @($removed | Where-Object { $_ -like 'MSI:*' } | ForEach-Object { $_.Substring(4) })
        Invoke-Cleanup -GroupResults $groupResults -Plan $plan -Remaining $remaining -RemovedProducts $removedProducts
    }
    if ($ShortcutRoots.Count) { Remove-DeadShortcuts -Roots @($ShortcutRoots) }
    if ($ShortcutRoots.Count -and ($cleanupFilesUsed -or $plan.Portable.Count)) { Remove-OrphanedReferences -Roots @($ShortcutRoots) }

    exit (Complete-Run)
}
catch {
    Write-Line "Unexpected error: $($_.Exception.Message) ($($_.InvocationInfo.PositionMessage))" Error
    Write-StatusLog -Type 4 -Text "$ToolName | ERROR | exit code 5 | $($_.Exception.Message)"
    exit 5
}

#endregion
