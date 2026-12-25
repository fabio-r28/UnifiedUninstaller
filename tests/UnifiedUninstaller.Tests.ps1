# Pester 5 tests. Run: Invoke-Pester ./tests
# Pure logic only - they run on Windows PowerShell 5.1 and on PowerShell 7 (also Linux).

BeforeAll {
    . (Join-Path $PSScriptRoot '..\src\UnifiedUninstaller.ps1')
    $env:SystemRoot = 'C:\Windows' # fixed value, so expectations match on every OS
    $script:Cmdlet = [pscustomobject]@{} | Add-Member -MemberType ScriptMethod -Name ShouldProcess -Value { $true } -PassThru
    $Guid = '{90120000-0030-0000-0000-0000000FF1CE}'
}

Describe 'Repair-ListArgument (cmd.exe, baramundi, -File and .exe callers)' {
    It 'splits "A, Inc*","B*" at the comma between the quoted values only' {
        $cl = 'UnifiedUninstaller.exe -SoftwareName "A, Inc*","B*" -Silent'
        Repair-ListArgument -Values 'A, Inc*,B*' -Name SoftwareName -CommandLine $cl | Should -Be @('A, Inc*', 'B*')
    }
    It 'splits an unquoted list' {
        Repair-ListArgument -Values 'A,B' -Name SoftwareName -CommandLine 'x.exe -SoftwareName A,B' | Should -Be @('A', 'B')
    }
    It 'keeps one quoted value that contains a comma' {
        Repair-ListArgument -Values 'A,B' -Name SoftwareName -CommandLine 'x.exe -SoftwareName "A,B"' | Should -Be @('A,B')
    }
    It 'keeps the value when the raw command line belongs to another program' {
        Repair-ListArgument -Values 'Foo, Inc*' -Name SoftwareName -CommandLine 'powershell.exe' | Should -Be @('Foo, Inc*')
    }
    It 'keeps the value when the raw text does not match (e.g. -Command with single quotes)' {
        $cl = "powershell.exe -Command & .\x.ps1 -SoftwareName 'A, B'"
        Repair-ListArgument -Values 'A, B' -Name SoftwareName -CommandLine $cl | Should -Be @('A, B')
    }
    It 'leaves real arrays from PowerShell alone' {
        Repair-ListArgument -Values 'A', 'B' -Name SoftwareName -CommandLine 'x' | Should -Be @('A', 'B')
    }
    It 'handles paths with spaces and does not confuse similar parameter names' {
        $cl = 'x.exe -CleanupFilesPath "C:\Program Files\A","C:\B" -CleanupFiles'
        Repair-ListArgument -Values 'C:\Program Files\A,C:\B' -Name CleanupFilesPath -CommandLine $cl | Should -Be @('C:\Program Files\A', 'C:\B')
    }
}

Describe 'MSI helpers' {
    It 'packs a product code like Windows Installer' {
        ConvertTo-PackedGuid $Guid | Should -Be '00002109030000000000000000F01FEC'
    }
    It 'finds the product code in the first candidate that has one' {
        Get-MsiProductCode '', 'MsiExec.exe /I{90120000-0030-0000-0000-0000000ff1ce}' | Should -Be $Guid
    }
    It 'turns the /I modify entry into a silent uninstall' {
        Format-MsiArguments -Arguments "/I$Guid" -ProductCode $Guid -Silent | Should -Be "/x$Guid /qn /norestart"
    }
    It 'puts /x directly in front of the product code' {
        Format-MsiArguments -Arguments "/qn $Guid" -ProductCode $Guid -Silent | Should -Be "/qn /x $Guid /norestart"
    }
    It 'keeps existing UI and restart options and adds a log' {
        Format-MsiArguments -Arguments "/X$Guid /passive REBOOT=R /promptrestart" -ProductCode $Guid -Silent -LogFile 'C:\L\m.log' |
            Should -Be "/X$Guid /passive REBOOT=R /promptrestart /L*v `"C:\L\m.log`""
    }
}

Describe 'Split-CommandLine' {
    It 'reads a quoted executable' {
        $c = Split-CommandLine '"C:\Program Files\App\uninst.exe" /S /D=x'
        $c.File | Should -Be 'C:\Program Files\App\uninst.exe'
        $c.Arguments | Should -Be '/S /D=x'
    }
    It 'reads an unquoted path with spaces up to the extension' {
        $c = Split-CommandLine 'C:\Program Files (x86)\App\unins000.exe /SILENT'
        $c.File | Should -Be 'C:\Program Files (x86)\App\unins000.exe'
        $c.Arguments | Should -Be '/SILENT'
    }
    It 'handles MsiExec.exe/I{GUID} without a space' {
        (Split-CommandLine "MsiExec.exe/I$Guid").File | Should -Be 'MsiExec.exe'
    }
}

Describe 'Get-UninstallCommand' {
    BeforeAll {
        function New-Entry([hashtable]$Values) {
            $e = @{ DisplayName = 'App'; UninstallString = ''; QuietUninstallString = ''; KeyName = 'App'; WindowsInstaller = $false }
            foreach ($k in $Values.Keys) { $e[$k] = $Values[$k] }
            [pscustomobject]$e
        }
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("wuu-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        $nsis = Join-Path $dir 'uninst.exe'
        [IO.File]::WriteAllBytes($nsis, [Text.Encoding]::ASCII.GetBytes('MZ....NullsoftInst....'))
        $plain = Join-Path $dir 'remove.exe'
        [IO.File]::WriteAllBytes($plain, [Text.Encoding]::ASCII.GetBytes('MZ....nothing....'))
        Mock Test-MsiProductRegistered { $false }
    }
    AfterAll { Remove-Item -LiteralPath $dir -Recurse -Force }

    It 'prefers QuietUninstallString in silent mode' {
        $c = Get-UninstallCommand -Silent -Entry (New-Entry @{ UninstallString = '"C:\A\u.exe"'; QuietUninstallString = '"C:\A\u.exe" /quiet' })
        $c.Method | Should -Be 'QuietUninstallString'
        $c.Display | Should -Be 'C:\A\u.exe /quiet'
    }
    It 'builds a silent msiexec call with log for an MSI product' {
        $e = New-Entry @{ UninstallString = "MsiExec.exe /I$Guid"; KeyName = $Guid; WindowsInstaller = $true }
        $c = Get-UninstallCommand -Silent -Entry $e -MsiLogDir 'C:\Logs'
        $c.IsMsi | Should -BeTrue
        $c.File | Should -Be 'C:\Windows\System32\msiexec.exe'
        $c.Arguments | Should -Be "/x$Guid /qn /norestart /L*v `"C:\Logs\MSI_90120000-0030-0000-0000-0000000FF1CE.log`""
    }
    It 'keeps existing MSI switches written with - or two modifiers' {
        Format-MsiArguments -Arguments "/x$Guid /qb-! -l*v C:\x.log -norestart" -Silent -LogFile 'C:\y.log' | Should -Be "/x$Guid /qb-! -l*v C:\x.log -norestart"
    }
    It 'does not treat a GUID key name with an EXE uninstaller as MSI' {
        $e = New-Entry @{ UninstallString = "`"$plain`" /uninstall"; KeyName = $Guid }
        Get-UninstallCommand -Silent -Entry $e | Should -BeNullOrEmpty
    }
    It 'uses msiexec /x when the GUID is a registered MSI product (InstallShield)' {
        Mock Test-MsiProductRegistered { $true }
        $e = New-Entry @{ UninstallString = "`"$plain`" -runfromtemp -removeonly"; KeyName = $Guid }
        (Get-UninstallCommand -Silent -Entry $e).Arguments | Should -Be "/x $Guid /qn /norestart"
    }
    It 'recognizes Inno Setup by file name' {
        $c = Get-UninstallCommand -Silent -Entry (New-Entry @{ UninstallString = '"C:\App\unins000.exe"' })
        $c.Arguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    }
    It 'recognizes NSIS by its header and keeps _?= last' {
        $c = Get-UninstallCommand -Silent -Entry (New-Entry @{ UninstallString = "`"$nsis`" _?=C:\App" })
        $c.Method | Should -Be 'NSIS (/S)'
        $c.Arguments | Should -Be '/S _?=C:\App'
    }
    It 'adds -q to Autodesk ODIS after the trigger point' {
        $u = '"C:\Program Files\Autodesk\AdODIS\V1\Installer.exe" -i uninstall --trigger_point system -m C:\x.xml'
        (Get-UninstallCommand -Silent -Entry (New-Entry @{ UninstallString = $u })).Arguments |
            Should -Be '-i uninstall --trigger_point system -q -m C:\x.xml'
    }
    It 'skips unknown EXE uninstallers in silent mode' {
        Get-UninstallCommand -Silent -Entry (New-Entry @{ UninstallString = "`"$plain`"" }) | Should -BeNullOrEmpty
    }
    It 'runs the normal UninstallString without -Silent' {
        (Get-UninstallCommand -Entry (New-Entry @{ UninstallString = "`"$plain`" /x"; QuietUninstallString = 'q.exe' })).Arguments | Should -Be '/x'
    }
    It 'adds UninstallArguments to the UninstallString and treats it as silent' {
        $e = New-Entry @{ UninstallString = "`"$plain`" -remove"; QuietUninstallString = "`"$plain`" -q" }
        $c = Get-UninstallCommand -Silent -Entry $e -ExtraArguments '/s /v"/qn"'
        $c.Method | Should -Be 'UninstallString + UninstallArguments'
        $c.Arguments | Should -Be '-remove /s /v"/qn"'
    }
    It 'adds UninstallArguments to the msiexec call of an MSI product' {
        $e = New-Entry @{ UninstallString = "MsiExec.exe /X$Guid"; KeyName = $Guid; WindowsInstaller = $true }
        $c = Get-UninstallCommand -Silent -Entry $e -ExtraArguments 'REBOOT=ReallySuppress'
        $c.Arguments | Should -Be "/X$Guid /qn /norestart REBOOT=ReallySuppress"
        $c.Method | Should -Be 'MSI + UninstallArguments'
    }
    It 'wraps .cmd files in cmd.exe' {
        $c = Get-UninstallCommand -Entry (New-Entry @{ UninstallString = '"C:\App\remove.cmd" all' })
        $c.Arguments | Should -Be '/d /s /c ""C:\App\remove.cmd" all"'
    }
}

Describe 'Windows Installer component cleanup' {
    It 'turns key path <KeyPath> into <Expected>' -ForEach @(
        @{ KeyPath = 'C:\Program Files\Contoso\App\app.exe'; Expected = 'Folder C:\Program Files\Contoso\App' }
        @{ KeyPath = 'C:\Program Files\Contoso\App\'; Expected = 'Folder C:\Program Files\Contoso\App' }
        @{ KeyPath = '22:\SOFTWARE\Contoso\App\Version'; Expected = 'Registry HKLM:\SOFTWARE\Contoso\App' }
        @{ KeyPath = '02:\SOFTWARE\Contoso\App\Version'; Expected = 'Registry HKLM:\SOFTWARE\WOW6432Node\Contoso\App' }
        @{ KeyPath = '01:\Software\Contoso\App\Value'; Expected = 'Registry HKU:\S-1-5-21-1-2-3-1001\Software\Contoso\App' }
        @{ KeyPath = '22:\SOFTWARE\Contoso\Version'; Expected = '' }
        @{ KeyPath = '00:\CLSID\{1}\InprocServer32\'; Expected = '' }
        @{ KeyPath = 'C?\Program Files\Contoso\a.exe'; Expected = '' }
        @{ KeyPath = 'C:\a.exe'; Expected = '' }
        @{ KeyPath = ''; Expected = '' }
    ) {
        $r = ConvertFrom-MsiKeyPath $KeyPath 'S-1-5-21-1-2-3-1001' $true
        "$(if ($r) { "$($r.Kind) $($r.Path)" })" | Should -Be $Expected
    }
    It 'cleans only folders and keys that no other product or permanent component uses' {
        $a = '{11111111-1111-1111-1111-111111111111}'; $b = '{22222222-2222-2222-2222-222222222222}'
        function C([string[]]$Paths) { , @($Paths | ForEach-Object { [pscustomobject]@{ Sid = 'S-1-5-18'; KeyPath = $_ } }) }
        $map = @{
            (ConvertTo-PackedGuid $a) = C 'C:\P\Contoso\App\a.exe', 'C:\P\Contoso\App\bin\b.dll', 'C:\P\Contoso\Shared\s.dll', 'C:\P\Contoso\Perm\p.dll', '22:\SOFTWARE\Contoso\App\V'
            (ConvertTo-PackedGuid $b) = C 'C:\P\Contoso\Shared\t.dll'
            '00000000000000000000000000000000' = C 'C:\P\Contoso\Perm\q.dll'
        }
        $r = @(Get-MsiLeftovers -Components $map -Products $a -RemovedProducts $a)
        @($r | ForEach-Object { "$($_.Kind) $($_.Path)" }) | Should -Be @('Folder C:\P\Contoso\App', 'Registry HKLM:\SOFTWARE\Contoso\App')
        $r = @(Get-MsiLeftovers -Components $map -Products $a -RemovedProducts $a, $b)
        @($r | Where-Object Kind -eq Folder | ForEach-Object Path) | Should -Be @('C:\P\Contoso\App', 'C:\P\Contoso\Shared')
    }
}

Describe 'Orphaned references' {
    It 'takes the file of a command line' {
        Get-CommandFile '"C:\App\a.exe" /min' | Should -Be 'C:\App\a.exe'
        Get-CommandFile 'rundll32.exe C:\App\a.dll,Run' | Should -BeNullOrEmpty
    }
    It 'counts a missing file below a removed folder as orphaned' {
        Test-OrphanedTarget 'C:\WuuGone\a.exe' @('C:\WuuGone') | Should -BeTrue
        Test-OrphanedTarget 'C:\Other\a.exe' @('C:\WuuGone') | Should -BeFalse
        Test-OrphanedTarget '' @('C:\WuuGone') | Should -BeFalse
    }
}

Describe 'Test-SafeDeletePath' {
    BeforeAll {
        $protected = 'C:\Program Files', 'C:\Program Files (x86)', 'C:\ProgramData', 'C:\ProgramData\Microsoft', 'C:\Program Files\Common Files'
        function Get-DeleteBlocker([string]$Path) { Test-SafeDeletePath -Path $Path -Protected $protected -WindowsDir 'C:\Windows' -ProfilesDir 'C:\Users' }
    }
    It 'blocks <Path>' -ForEach @(
        @{ Path = 'C:\' }, @{ Path = 'D:\' }, @{ Path = '\\server\share\app' }, @{ Path = 'C:\Program Files' },
        @{ Path = 'C:\Program Files\Common Files' }, @{ Path = 'C:\ProgramData\Microsoft' }, @{ Path = 'C:\Users' },
        @{ Path = 'C:\Users\Public' }, @{ Path = 'C:\Users\old-user' }, @{ Path = 'C:\Users\bob\AppData' },
        @{ Path = 'C:\Users\bob\AppData\Local' }, @{ Path = 'C:\Users\bob\AppData\Roaming\Microsoft' },
        @{ Path = 'C:\Users\bob\AppData\Roaming\Microsoft\Windows\Start Menu\Programs' }, @{ Path = 'C:\Users\bob\Desktop' },
        @{ Path = 'C:\Users\bob\OneDrive - Contoso' }, @{ Path = 'C:\Users\bob\OneDrive - Contoso\Documents' },
        @{ Path = 'C:\Windows' }, @{ Path = 'C:\Windows\Temp\app' }
    ) {
        Get-DeleteBlocker $Path | Should -Not -BeNullOrEmpty
    }
    It 'allows <Path>' -ForEach @(
        @{ Path = 'C:\Program Files\Vendor\App' }, @{ Path = 'C:\Program Files\Vendor' }, @{ Path = 'C:\Users\bob\AppData\Local\Tool' },
        @{ Path = 'C:\Users\bob\AppData\Roaming\Vendor' }, @{ Path = 'C:\Users\bob\Desktop\Tool' },
        @{ Path = 'C:\Users\bob\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Vendor' },
        @{ Path = 'C:\ProgramData\Vendor\' }, @{ Path = 'C:\Tools\PuTTY' }, @{ Path = 'C:\Windowsy\app' }
    ) {
        Get-DeleteBlocker $Path | Should -BeNullOrEmpty
    }
}

Describe 'Get-ExpandedPathPattern' {
    It 'rejects <Path>' -ForEach @(
        @{ Path = 'Program Files\App' }, @{ Path = 'C:\Program Files\*' }, @{ Path = 'C:\Program Files\Vendor\*\' }, @{ Path = 'C:\*\?' }, @{ Path = 'C:\' }, @{ Path = 'D:\\' }
    ) {
        { Get-ExpandedPathPattern $Path } | Should -Throw
    }
    It 'accepts per-user wildcards with a literal last part' {
        Get-ExpandedPathPattern 'C:\Users\*\AppData\Local\Tool\' | Should -Be 'C:\Users\*\AppData\Local\Tool'
    }
}

Describe 'ConvertTo-RegistryProviderPath' {
    It 'blocks <Path>' -ForEach @(
        @{ Path = 'HKLM:\SYSTEM\ControlSet001' }, @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Services\x' },
        @{ Path = 'HKLM:\SOFTWARE\Classes\*' }, @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\*' }, @{ Path = 'HKLM:\SOFTWARE\WOW6432Node' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Office' }, @{ Path = 'HKLM:\SOFTWARE\Policies\Vendor' }, @{ Path = 'HKLM:\SOFTWARE' },
        @{ Path = 'HKLM:\SOFTWARE\Vend*\App' }, @{ Path = 'HKCR:\Vendor.File' }, @{ Path = 'HKU:\.DEFAULT\Software\Vendor' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' }, @{ Path = 'C:\SOFTWARE\Vendor' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{*' }, @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\App*' },
        @{ Path = 'HKLM:\SOFTWARE\ODBC\ODBC.INI' }
    ) {
        { ConvertTo-RegistryProviderPath $Path } | Should -Throw
    }
    It 'allows <Path>' -ForEach @(
        @{ Path = 'HKLM:\SOFTWARE\Vendor\Product'; Expected = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Vendor\Product' },
        @{ Path = 'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Vendor'; Expected = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Vendor' },
        @{ Path = 'HKCU:\Software\Vendor\*'; Expected = 'Registry::HKEY_CURRENT_USER\Software\Vendor\*' },
        @{ Path = 'HKU:\*\Software\Vendor\Product\'; Expected = 'Registry::HKEY_USERS\*\Software\Vendor\Product' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso App'; Expected = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso App' }
    ) {
        ConvertTo-RegistryProviderPath $Path | Should -Be $Expected
    }
}

Describe 'Remove-PathSafely' {
    It 'deletes a tree with read-only files but not the target of a link inside it' {
        $base = Join-Path ([IO.Path]::GetTempPath()) ("wuu-" + [guid]::NewGuid())
        $victim = Join-Path $base 'victim'; $tree = Join-Path $base 'tree'
        New-Item -ItemType Directory -Path $victim, (Join-Path $tree 'sub') | Out-Null
        Set-Content -LiteralPath (Join-Path $victim 'keep.txt') -Value 'keep'
        $ro = Join-Path $tree 'sub\ro.txt'; Set-Content -LiteralPath $ro -Value 'x'
        (Get-Item -LiteralPath $ro).Attributes = 'ReadOnly'
        $linkType = if ($IsLinux -or $IsMacOS) { 'SymbolicLink' } else { 'Junction' }
        New-Item -ItemType $linkType -Path (Join-Path $tree 'link') -Target $victim | Out-Null

        Remove-PathSafely $tree

        Test-Path -LiteralPath $tree | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $victim 'keep.txt') | Should -BeTrue
        Remove-Item -LiteralPath $base -Recurse -Force
    }
}

Describe 'Get-ExitCode' {
    BeforeAll { function New-Result($Type, $Status) { [pscustomobject]@{ Type = $Type; Status = $Status } } }
    It 'returns <Expected> for <Case>' -ForEach @(
        @{ Case = 'nothing found'; Expected = 0; Items = @() }
        @{ Case = 'all OK'; Expected = 0; Items = @(@('Software', 'OK'), @('AppX', 'OK')) }
        @{ Case = 'only failures'; Expected = 1; Items = @(, @('Software', 'Failed')) }
        @{ Case = 'failure plus cleanup OK'; Expected = 1; Items = @(@('Software', 'Failed'), @('Cleanup', 'OK')) }
        @{ Case = 'mixed'; Expected = 2; Items = @(@('Software', 'Failed'), @('Portable', 'OK')) }
        @{ Case = 'cleanup failed'; Expected = 4; Items = @(@('Software', 'OK'), @('Cleanup', 'Failed')) }
    ) {
        Get-ExitCode -Results @($Items | ForEach-Object { New-Result $_[0] $_[1] }) -Preview $false | Should -Be $Expected
    }
    It 'returns 0 in preview mode' {
        Get-ExitCode -Results @(New-Result 'Software' 'Failed') -Preview $true | Should -Be 0
    }
    It 'returns 3010 for a needed restart only on full success' {
        Get-ExitCode -Results @(New-Result 'Software' 'OK') -Preview $false -Restart $true | Should -Be 3010
        Get-ExitCode -Results @((New-Result 'Software' 'OK'), (New-Result 'Software' 'Failed')) -Preview $false -Restart $true | Should -Be 2
        Get-ExitCode -Results @(New-Result 'Software' 'OK') -Preview $true -Restart $true | Should -Be 0
    }
}

Describe 'Resolve-Plan' {
    BeforeAll { Mock Stop-WithConfigError { throw "CONFIG: $Message" } }

    It 'maps publishers and versions by position' {
        $plan = Resolve-Plan @{ SoftwareName = 'A*', 'B*'; SoftwarePublisher = 'PA', 'PB'; SoftwareVersion = '1.*'; TimeoutMinutes = 60 }
        $plan.Groups[1].Publisher | Should -Be 'PB'
        $plan.Groups[1].Version | Should -Be '1.*'
    }
    It 'rejects a count mismatch' {
        { Resolve-Plan @{ SoftwareName = 'A', 'B', 'C'; SoftwarePublisher = 'P1', 'P2' } } | Should -Throw '*0, 1 or exactly*'
    }
    It 'rejects an unsafe cleanup pattern before anything runs' {
        { Resolve-Plan @{ SoftwareName = 'A'; CleanupRegistryPath = 'HKLM:\SYSTEM\ControlSet001' } } | Should -Throw '*SOFTWARE*'
    }
    It 'rejects cleanup without software' {
        { Resolve-Plan @{ CleanupFilesPath = 'C:\x\y' } } | Should -Throw '*-PortablePath*'
    }
    It 'rejects -InputFile together with -SoftwareName' {
        { Resolve-Plan @{ SoftwareName = 'A'; InputFile = 'x.json' } } | Should -Throw '*cannot be combined*'
    }
    It 'reads UTF-8 JSON without BOM including umlauts' {
        $name = "M$([char]0xFC)ller*"
        $file = Join-Path ([IO.Path]::GetTempPath()) ("wuu-" + [guid]::NewGuid() + '.json')
        $json = '{ "Silent": true, "Software": [ { "Name": "' + $name + '", "CleanupRegistryPath": [ "HKLM:\\SOFTWARE\\Vendor\\App" ] } ], "Appx": [ "Contoso.App" ], "Portable": [ "C:\\Tools\\App" ] }'
        [IO.File]::WriteAllText($file, $json, [Text.UTF8Encoding]::new($false))
        $plan = Resolve-Plan @{ InputFile = $file; TimeoutMinutes = 60 }
        Remove-Item -LiteralPath $file
        $plan.Groups[0].Name | Should -Be $name
        $plan.Silent | Should -BeTrue
        $plan.Appx | Should -Be @('Contoso.App')
        $plan.Portable | Should -Be @('C:\Tools\App')
    }
    It 'accepts a JSON file without "Software" and checks TimeoutMinutes' {
        $file = Join-Path ([IO.Path]::GetTempPath()) ("wuu-" + [guid]::NewGuid() + '.json')
        [IO.File]::WriteAllText($file, '{ "Appx": [ "Contoso.App" ] }')
        (Resolve-Plan @{ InputFile = $file; TimeoutMinutes = 60 }).Groups.Count | Should -Be 0
        [IO.File]::WriteAllText($file, '{ "TimeoutMinutes": -5, "Appx": [ "Contoso.App" ] }')
        { Resolve-Plan @{ InputFile = $file; TimeoutMinutes = 60 } } | Should -Throw '*1-1440*'
        Remove-Item -LiteralPath $file
    }
    It 'reads UninstallArguments and PassRestartCode from JSON' {
        $file = Join-Path ([IO.Path]::GetTempPath()) ("wuu-" + [guid]::NewGuid() + '.json')
        [IO.File]::WriteAllText($file, '{ "PassRestartCode": true, "Software": [ { "Name": "A*", "UninstallArguments": " /quiet " }, { "Name": "B*" } ] }')
        $plan = Resolve-Plan @{ InputFile = $file; TimeoutMinutes = 60 }
        $plan.PassRestartCode | Should -BeTrue
        $plan.Groups[0].UninstallArguments | Should -Be '/quiet'
        $plan.Groups[1].UninstallArguments | Should -Be ''
        [IO.File]::WriteAllText($file, '{ "Software": [ { "Name": "A*", "UninstallArguments": [ "/a", "/b" ] } ] }')
        { Resolve-Plan @{ InputFile = $file; TimeoutMinutes = 60 } } | Should -Throw '*one line of text*'
        Remove-Item -LiteralPath $file
    }
    It 'accepts the shipped example file' {
        $plan = Resolve-Plan @{ InputFile = (Join-Path $PSScriptRoot '..\examples\uninstall.json'); TimeoutMinutes = 60 }
        $plan.Groups.Count | Should -BeGreaterThan 0
    }
}

Describe 'Small helpers' {
    It 'matches entries by name, publisher and version' {
        $e = [pscustomobject]@{ DisplayName = '7-Zip 23.01 (x64)'; Publisher = 'Igor Pavlov'; DisplayVersion = '23.01' }
        Test-EntryMatch $e '7-Zip*' 'Igor*' '23.*' | Should -BeTrue
        Test-EntryMatch $e '7-Zip*' $null '24.*' | Should -BeFalse
    }
    It 'quotes values for the 64-bit restart' {
        ConvertTo-PsLiteral @("it's", 'B') | Should -Be "'it''s','B'"
        ConvertTo-PsLiteral ([switch]$true) | Should -Be '$true'
    }
    It 'checks whether a path is below a root' {
        Test-PathBelow 'C:\App\bin\a.exe' @('C:\App\') | Should -BeTrue
        Test-PathBelow 'C:\Apps\a.exe' @('C:\App') | Should -BeFalse
    }
}
