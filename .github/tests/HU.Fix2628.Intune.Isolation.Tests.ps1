#Requires -Version 5.1
<#
.SYNOPSIS
    Waechter (Fix-Runde 2.6.28): Die Tests der Windows-Updates duerfen nichts ausserhalb ihres Test-Ordners anlegen,
    weder im umgelenkten APPDATA noch im echten Benutzerprofil (%APPDATA%\HU-MultiTenant\WinUpdates-vorher).
.DESCRIPTION
    Startet HU.WinUpdate.Tests.ps1 und HU.WinUpdate.TQ.Tests.ps1 in einem eigenen Prozess (gleiche PowerShell, gleiches Pester)
    mit APPDATA und LOCALAPPDATA auf einem leeren Temp-Ordner. Vorher und nachher werden die Dateien dort und im echten
    Ordner (GetFolderPath, folgt keiner Umlenkung) gezaehlt. Neue Dateien sind ein Fehler.
#>

BeforeAll {
    Set-StrictMode -Version 1.0
    $script:TestsDir = $PSScriptRoot
    $script:IsoList = {
        param([string]$Dir)
        if (-not (Test-Path -LiteralPath $Dir)) { return @() }
        return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    }
}

Describe 'Testisolation: Windows-Update-Tests schreiben nur in ihren Test-Ordner' {
    It 'nach einem Lauf der WinUpdate-Tests ist im umgelenkten APPDATA und im echten Profil nichts Neues' {
        $home2 = Join-Path ([IO.Path]::GetTempPath()) ('HU-Fix2628-Iso-' + [guid]::NewGuid().ToString('N'))
        $app = Join-Path $home2 'appdata'; $loc = Join-Path $home2 'localappdata'
        New-Item -ItemType Directory -Path $app, $loc -Force | Out-Null
        $real = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'HU-MultiTenant\WinUpdates-vorher'
        $realBefore = @(& $script:IsoList $real)
        $appBefore = @(& $script:IsoList $app)
        $runner = Join-Path $home2 'run.ps1'
        $out = Join-Path $home2 'result.txt'
        Set-Content -LiteralPath $runner -Encoding ASCII -Value @'
param([string]$PesterPsd1, [string]$Files, [string]$Out)
Import-Module $PesterPsd1 -Force
$c = New-PesterConfiguration
$c.Run.Path = @($Files -split '\|')
$c.Run.PassThru = $true
$c.Output.Verbosity = 'None'
$r = Invoke-Pester -Configuration $c
Set-Content -LiteralPath $Out -Value ('{0};{1}' -f $r.PassedCount, $r.FailedCount) -Encoding ASCII
'@
        $pester = Join-Path (Get-Module Pester).ModuleBase 'Pester.psd1'
        $files = (@('HU.WinUpdate.Tests.ps1', 'HU.WinUpdate.TQ.Tests.ps1') | ForEach-Object { Join-Path $script:TestsDir $_ }) -join '|'
        $exe = (Get-Process -Id $PID).Path
        $oldApp = $env:APPDATA; $oldLoc = $env:LOCALAPPDATA
        try {
            $env:APPDATA = $app; $env:LOCALAPPDATA = $loc
            $null = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $runner -PesterPsd1 $pester -Files $files -Out $out 2>&1
        } finally { $env:APPDATA = $oldApp; $env:LOCALAPPDATA = $oldLoc }
        try {
            Test-Path -LiteralPath $out | Should -BeTrue -Because 'der Testlauf im eigenen Prozess muss ein Ergebnis schreiben'
            $p = "$(Get-Content -LiteralPath $out -Raw)".Trim() -split ';'
            [int]$p[0] | Should -BeGreaterThan 0
            $newApp = @(& $script:IsoList $app | Where-Object { $appBefore -notcontains $_ })
            $newApp -join '; ' | Should -BeNullOrEmpty -Because 'Tests muessen mit -BackupRoot bzw. eigenem Temp-Ordner arbeiten'
            $newReal = @(& $script:IsoList $real | Where-Object { $realBefore -notcontains $_ })
            $newReal -join '; ' | Should -BeNullOrEmpty -Because 'nichts darf im echten Benutzerprofil entstehen'
        } finally { Remove-Item -LiteralPath $home2 -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
