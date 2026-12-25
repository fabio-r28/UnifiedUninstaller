# End-to-end test against the built exe. Needs admin and CHANGES THE MACHINE:
# run it only on a disposable VM or CI runner.  .\tests\e2e.ps1 -Exe .\dist\UnifiedUninstaller.exe
param([string]$Exe = (Join-Path $PSScriptRoot '..\dist\UnifiedUninstaller.exe'))
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$root = 'C:\WuuE2E'
$app = "$root\Vendor\App"
$arp = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
$failures = 0

function Invoke-Exe([string]$Arguments) {
    $p = Start-Process -FilePath $Exe -ArgumentList $Arguments -Wait -PassThru -NoNewWindow -RedirectStandardOutput "$root\out.txt" -RedirectStandardError "$root\err.txt"
    $out = (Get-Content "$root\out.txt", "$root\err.txt" -Raw) -join "`n"
    Write-Host "> $Arguments`n$out`n(exit code $($p.ExitCode))"
    return [pscustomobject]@{ Code = $p.ExitCode; Output = $out }
}
function Assert([bool]$Condition, [string]$Text) {
    if ($Condition) { Write-Host "PASS  $Text" -ForegroundColor Green } else { Write-Host "FAIL  $Text" -ForegroundColor Red; $script:failures++ }
}
function New-Shortcut([string]$Path, [string]$Target) {
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($Path); $s.TargetPath = $Target; $s.Save()
}
function New-ArpEntry([string]$Name, [hashtable]$Values) {
    $k = New-Item -Path "$arp\$Name" -Force
    foreach ($v in $Values.GetEnumerator()) { $null = New-ItemProperty -Path $k.PSPath -Name $v.Key -Value $v.Value -Force }
}

Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $app, "$root\Keep", "$root\Portable\Tool" -Force | Out-Null
Set-Content "$root\Keep\keep.txt" 'must survive'
Set-Content "$app\app.exe" 'fake'
New-Item -ItemType Junction -Path "$app\junction" -Target "$root\Keep" | Out-Null
Set-Content "$app\uninstall.cmd" "@reg delete `"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\WuuE2E`" /f >nul`r`n@echo done> $root\uninstalled.txt`r`n@exit /b 3010"
New-ArpEntry 'WuuE2E' @{ DisplayName = 'WuuE2E Test App'; Publisher = 'WuuE2E Corp'; DisplayVersion = '1.0'
    UninstallString = "`"$app\uninstall.cmd`" /interactive"; QuietUninstallString = "`"$app\uninstall.cmd`""; InstallLocation = $app }
New-Item -Path 'HKLM:\SOFTWARE\WuuE2EVendor\App' -Force | New-ItemProperty -Name Setting -Value 1 | Out-Null
New-Shortcut "$env:PUBLIC\Desktop\WuuE2E App.lnk" "$app\app.exe"
New-Shortcut "$env:PUBLIC\Desktop\WuuE2E Other.lnk" "$env:windir\notepad.exe"
# An uninstaller that leaves its entry behind, and references that only point into the install folder.
Set-Content "$app\ghost.cmd" '@exit /b 0'
New-ArpEntry 'WuuE2EGhost' @{ DisplayName = 'WuuE2E Test App Helper'; Publisher = 'WuuE2E Corp'; InstallLocation = $app
    UninstallString = "`"$app\ghost.cmd`" /ui"; QuietUninstallString = "`"$app\ghost.cmd`"" }
$runKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$appPaths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\WuuE2E.exe'
$null = New-ItemProperty $runKey -Name WuuE2E -Value "`"$app\app.exe`" /min" -Force
$null = New-ItemProperty $runKey -Name WuuE2EKeep -Value "`"$root\Keep\keep.exe`"" -Force
$null = New-Item $appPaths -Value "$app\app.exe" -Force
$null = & sc.exe create WuuE2E binPath= "$app\app.exe" start= demand
$null = Register-ScheduledTask -TaskName WuuE2E -Action (New-ScheduledTaskAction -Execute "$app\app.exe") -Force
$null = New-NetFirewallRule -Name WuuE2E -DisplayName WuuE2E -Program "$app\app.exe" -Action Allow

# 1. Preview changes nothing
$r = Invoke-Exe '-SoftwareName "WuuE2E Test*","Nothing*" -Silent -CleanupFiles -WhatIf'
Assert ($r.Code -eq 0) 'preview exits with 0'
Assert ((Test-Path "$arp\WuuE2E") -and (Test-Path $app)) 'preview changed nothing'

# 2. Unsafe registry cleanup is rejected before anything runs
$r = Invoke-Exe '-SoftwareName "WuuE2E Test*" -Silent -CleanupRegistryPath "HKLM:\SYSTEM\ControlSet001"'
Assert ($r.Code -eq 3) 'unsafe registry path -> exit code 3'
Assert (Test-Path "$arp\WuuE2E") 'nothing was uninstalled after the configuration error'

# 3. Wrong command lines end with exit code 3 (PS2EXE itself would return 0 on a binding error)
$r = Invoke-Exe '-SoftwareName "WuuE2E Test*" "WuuE2E Corp" -Silent -WhatIf'
Assert ($r.Code -eq 3) 'stray positional value -> exit code 3'
$r = Invoke-Exe '-SoftwareName "WuuE2E Test*" -Silent -CleanupRegistry -WhatIf'
Assert ($r.Code -eq 3) 'unknown parameter (prefix of -CleanupRegistryPath) -> exit code 3'
$r = Invoke-Exe '-SoftwareName "WuuE2E Test*" -Silent -TimeoutMinutes abc -WhatIf'
Assert ($r.Code -eq 3) 'invalid -TimeoutMinutes -> exit code 3'
Assert (Test-Path "$arp\WuuE2E") 'nothing was uninstalled after the wrong command lines'

# 4. Real uninstall with cleanup
$r = Invoke-Exe "-SoftwareName `"WuuE2E Test*`" -SoftwarePublisher `"WuuE2E*`" -Silent -CleanupFiles -CleanupRegistryPath `"HKLM:\SOFTWARE\WuuE2EVendor\App`" -LogPath $root\Logs"
Assert ($r.Code -eq 0) 'uninstall exits with 0 (3010 = success, restart required)'
Assert (Test-Path "$root\uninstalled.txt") 'QuietUninstallString was run'
Assert (-not (Test-Path "$arp\WuuE2E")) 'uninstall entry is gone'
Assert (-not (Test-Path $app)) 'install folder deleted'
Assert (-not (Test-Path "$root\Vendor")) 'empty parent folder deleted'
Assert (Test-Path "$root\Keep\keep.txt") 'junction target survived'
Assert (-not (Test-Path 'HKLM:\SOFTWARE\WuuE2EVendor')) 'registry key and empty vendor key deleted'
Assert (-not (Test-Path "$env:PUBLIC\Desktop\WuuE2E App.lnk")) 'dead shortcut deleted'
Assert (Test-Path "$env:PUBLIC\Desktop\WuuE2E Other.lnk") 'unrelated shortcut kept'
Assert ((Get-Content "$root\Logs\UnifiedUninstaller.log" -Raw) -match 'restart required') 'log file written'
Assert (-not (Test-Path "$arp\WuuE2EGhost")) 'leftover uninstall entry removed'
Assert (-not (Get-ItemProperty $runKey -Name WuuE2E -ErrorAction SilentlyContinue)) 'orphaned Run entry removed'
Assert ([bool](Get-ItemProperty $runKey -Name WuuE2EKeep -ErrorAction SilentlyContinue)) 'unrelated Run entry kept'
Assert (-not (Test-Path $appPaths)) 'orphaned App Paths entry removed'
Assert (-not (Get-CimInstance Win32_Service -Filter "Name='WuuE2E'")) 'orphaned service removed'
Assert (-not (Get-ScheduledTask -TaskName WuuE2E -ErrorAction SilentlyContinue)) 'orphaned scheduled task removed'
Assert (-not (Get-NetFirewallRule -Name WuuE2E -ErrorAction SilentlyContinue)) 'orphaned firewall rule removed'
$event = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'UnifiedUninstaller' } -MaxEvents 1 -ErrorAction SilentlyContinue
Assert ($event -and $event.Message -match 'WuuE2E Test App') 'event log entry written'

# 5. Unknown EXE uninstaller is skipped with -Silent
Set-Content "$root\unknown.exe" 'MZ not an installer'
New-ArpEntry 'WuuE2EUnknown' @{ DisplayName = 'WuuE2E Unknown'; UninstallString = "`"$root\unknown.exe`"" }
$r = Invoke-Exe '-SoftwareName "WuuE2E Unknown" -Silent'
Assert ($r.Code -eq 1 -and $r.Output -match 'no known silent uninstall method') 'unknown uninstaller skipped -> exit code 1'
Remove-Item "$arp\WuuE2EUnknown" -Force

# 6. Portable app, and a protected folder
Set-Content "$root\Portable\Tool\tool.exe" 'fake'
New-Shortcut "$env:PUBLIC\Desktop\WuuE2E Tool.lnk" "$root\Portable\Tool\tool.exe"
$r = Invoke-Exe "-PortablePath `"$root\Portable\Tool`""
Assert ($r.Code -eq 0 -and -not (Test-Path "$root\Portable\Tool")) 'portable folder deleted'
Assert (-not (Test-Path "$env:PUBLIC\Desktop\WuuE2E Tool.lnk")) 'portable shortcut deleted'
$r = Invoke-Exe '-PortablePath "C:\Program Files","C:\Users\*\AppData\Local"'
Assert ($r.Code -eq 1 -and (Test-Path 'C:\Program Files')) 'protected folders refused'

# 7. Windows Installer components: folders and keys that only this product used are cleaned up,
#    even without InstallLocation. Fake component list as Windows Installer keeps it.
$msiCode = '{A1B2C3D4-0000-4000-8000-00000000E2E0}'
$msiPacked = '4D3C2B1A000000040800000000002E0E'; $otherPacked = '4D3C2B1A000000040800000000002E1E'
$components = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Components'
New-Item -ItemType Directory -Path "$root\MsiApp\bin", "$root\MsiShared" -Force | Out-Null
Set-Content "$root\MsiApp\app.exe", "$root\MsiApp\bin\lib.dll", "$root\MsiApp\created-later.log", "$root\MsiShared\own.dll", "$root\MsiShared\other.dll" 'fake'
New-Item -Path 'HKLM:\SOFTWARE\WuuE2EMsiVendor\MsiApp' -Force | New-ItemProperty -Name Version -Value 1 | Out-Null
$fake = [ordered]@{
    'E2E0000000000000000000000000C001' = @{ $msiPacked = "$root\MsiApp\app.exe" }
    'E2E0000000000000000000000000C002' = @{ $msiPacked = "$root\MsiApp\bin\lib.dll" }
    'E2E0000000000000000000000000C003' = @{ $msiPacked = '22:\SOFTWARE\WuuE2EMsiVendor\MsiApp\Version' }
    'E2E0000000000000000000000000C004' = @{ $msiPacked = "$root\MsiShared\own.dll" }
    'E2E0000000000000000000000000C005' = @{ $otherPacked = "$root\MsiShared\other.dll" }
}
foreach ($c in $fake.GetEnumerator()) {
    $k = New-Item -Path "$components\$($c.Key)" -Force
    foreach ($v in $c.Value.GetEnumerator()) { $null = New-ItemProperty -Path $k.PSPath -Name $v.Key -Value $v.Value -Force }
}
Set-Content "$root\msi-remove.cmd" "@reg delete `"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$msiCode`" /f >nul`r`n@exit /b 0"
New-ArpEntry $msiCode @{ DisplayName = 'WuuE2E Msi App'; UninstallString = "`"$root\msi-remove.cmd`""; QuietUninstallString = "`"$root\msi-remove.cmd`"" }
$r = Invoke-Exe '-SoftwareName "WuuE2E Msi*" -Silent -CleanupFiles'
Assert ($r.Code -eq 0) 'MSI uninstall with component cleanup exits with 0'
Assert (-not (Test-Path "$root\MsiApp")) 'component folder deleted without InstallLocation'
Assert (-not (Test-Path 'HKLM:\SOFTWARE\WuuE2EMsiVendor')) 'component registry key deleted'
Assert (Test-Path "$root\MsiShared\other.dll") 'folder shared with another product kept'
Remove-Item -Path "$components\E2E0000000000000000000000000C00*" -Recurse -Force

# 8. UninstallArguments from JSON, and exit code 3010 with PassRestartCode
Set-Content "$root\args.cmd" "@echo %*> $root\args.txt`r`n@reg delete `"HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\WuuE2EArgs`" /f >nul`r`n@exit /b 3010"
New-ArpEntry 'WuuE2EArgs' @{ DisplayName = 'WuuE2E Args App'; UninstallString = "`"$root\args.cmd`" /remove" }
Set-Content "$root\args.json" '{ "Silent": true, "PassRestartCode": true, "Software": [ { "Name": "WuuE2E Args*", "UninstallArguments": "/quiet /norestart" } ] }'
$r = Invoke-Exe "-InputFile `"$root\args.json`""
Assert ($r.Code -eq 3010) 'restart needed with PassRestartCode -> exit code 3010'
Assert ((Get-Content "$root\args.txt" -Raw) -match '/remove /quiet /norestart') 'UninstallArguments passed to the uninstaller'
$r = Invoke-Exe '-SoftwareName "NoSuchApp*" -PassRestartCode -WhatIf'
Assert ($r.Code -eq 0) '-PassRestartCode accepted on the command line'

Remove-Item $root, "$env:PUBLIC\Desktop\WuuE2E Other.lnk", 'HKLM:\SOFTWARE\WuuE2EMsiVendor' -Recurse -Force -ErrorAction SilentlyContinue
Remove-ItemProperty $runKey -Name WuuE2E, WuuE2EKeep -ErrorAction SilentlyContinue
if ($failures) { throw "$failures end-to-end check(s) failed." }
Write-Host 'All end-to-end checks passed.' -ForegroundColor Green
