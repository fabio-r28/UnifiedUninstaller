# Third-party notices

The script itself (`src/UnifiedUninstaller.ps1`) has no third-party code. At run time it uses only
Windows PowerShell 5.1 and .NET Framework 4.x, which are part of Windows.

## PS2EXE

The released `UnifiedUninstaller.exe` is built with [PS2EXE](https://github.com/MScholtes/PS2EXE)
(version pinned in `.github/workflows/build.yml`) and contains its host code. The build changes three lines
of that host code: when PowerShell rejects the command line, the exe exits with code 3 instead of 0, and
`-?` and `/?` run the script with `-Help` instead of showing the short Get-Help view.

- Copyright: Markus Scholtes, Ingo Karstein
- License: Microsoft Limited Public License (Ms-LPL), see https://github.com/MScholtes/PS2EXE/blob/master/LICENSE
