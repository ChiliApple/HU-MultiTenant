#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests zur Nacharbeit 2.6.28: Hilfetext der Ampel in der Ansicht Einfach (Functions\UI-Security.ps1) nennt
    Regeln, die wegen Recht oder Technik nicht pruefbar waren, und unvollstaendig gelesene erfuellte Regeln.
.NOTES
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Eigenes, leeres APPDATA/LOCALAPPDATA, kein Netz, nur kuenstliche Daten.
#>

BeforeAll {
    $script:Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628-Nach-' + [guid]::NewGuid().ToString('N'))
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    # eigenes, leeres Profil VOR dem Laden von HU.Notify - sonst gingen auf einem echten Admin-PC Testkarten an echte Kanaele
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'; $env:LOCALAPPDATA = Join-Path $script:TestRoot 'local'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null
    Set-StrictMode -Version 1.0
    function script:Read-Utf8N([string]$P) { return [IO.File]::ReadAllText($P, [Text.Encoding]::UTF8) }
}
AfterAll {
    Remove-Module HU.TeamsJobs, HU.Notify -Force -ErrorAction SilentlyContinue
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Hilfetext der Ampel nennt die neue gelbe Ampel' {
    BeforeAll {
        $src = Read-Utf8N (Join-Path $script:Repo 'Functions\UI-Security.ps1')
        $script:WhyCode = [regex]::Match($src, '(?s)\$whyParts = @\(\).*?\$why = [^\r\n]*').Value
        # der Code liest $l (gleiche Variable wie der Parameter, PowerShell unterscheidet Gross/Klein nicht)
        function script:Get-WhyText($L) { . ([scriptblock]::Create($script:WhyCode)); return $why }
        function script:New-L([int]$Dev = 0, [int]$Crit = 0, [int]$Tech = 0, [int]$Part = 0, [string]$Color = 'Gelb') {
            [pscustomobject]@{ Color = $Color; Deviations = $Dev; CriticalNotCheckable = $Crit; CriticalNotRun = 0; NotCheckableTech = $Tech; IncompleteOk = $Part }
        }
    }
    It 'Code-Stelle gefunden' { $script:WhyCode | Should -Match 'NotCheckableTech' ; $script:WhyCode | Should -Match 'IncompleteOk' }
    It 'Recht oder Technik und unvollstaendig gelesen stehen als Satz im Hilfetext' {
        Get-WhyText (New-L -Tech 2) | Should -Be 'Gelb: 2 Regel(n) wegen Recht oder Technik nicht pruefbar, offen ist nichts. '
        Get-WhyText (New-L -Part 1) | Should -Be 'Gelb: 1 erfuellte Regel(n) nicht vollstaendig gelesen, offen ist nichts. '
        Get-WhyText (New-L -Crit 1 -Tech 3 -Part 2) | Should -Be 'Gelb: 1 kritische Regel(n) nicht pruefbar, 3 Regel(n) wegen Recht oder Technik nicht pruefbar, 2 erfuellte Regel(n) nicht vollstaendig gelesen, offen ist nichts. '
    }
    It 'kein Zusatz bei offenen Regeln, bei Gruen oder ohne Grund' {
        Get-WhyText (New-L -Dev 1 -Tech 2) | Should -Be ''
        Get-WhyText (New-L -Color 'Gruen') | Should -Be ''
        Get-WhyText (New-L) | Should -Be ''
    }
}
