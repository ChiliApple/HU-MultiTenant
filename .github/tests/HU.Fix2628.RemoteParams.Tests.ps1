#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests: geschuetzte Parameternamen (gemeinsame Liste in Core\HU.QSParams.ps1) fuer Quick Script und Fernbedienung.
.NOTES
    Zielmaschine: CI (Windows PowerShell 5.1 und PowerShell 7). Eigenes, leeres APPDATA/LOCALAPPDATA, kein Netz.
#>

BeforeAll {
    $script:Repo = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('HU-Fix2628-Params-' + [guid]::NewGuid().ToString('N'))
    $script:OldAppData = $env:APPDATA; $script:OldLocal = $env:LOCALAPPDATA
    $env:APPDATA = Join-Path $script:TestRoot 'appdata'; $env:LOCALAPPDATA = Join-Path $script:TestRoot 'local'
    New-Item -Path $env:APPDATA, $env:LOCALAPPDATA -ItemType Directory -Force | Out-Null
    Set-StrictMode -Version 1.0
    . (Join-Path $script:Repo 'Core\HU.QSParams.ps1')
    function script:Read-Utf8T([string]$P) { return [IO.File]::ReadAllText($P, [Text.Encoding]::UTF8) }
}
AfterAll {
    $env:APPDATA = $script:OldAppData; $env:LOCALAPPDATA = $script:OldLocal
    Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Geschuetzte Parameternamen: gemeinsame Liste' {
    It 'Laufvariablen, interne Namen und PowerShell-Namen sind gesperrt' {
        foreach ($n in 'TenantKey', 'tenantkey', 'Token', 'Settings', 'Tenants', 'Schule', 'AppRoot', '__Params', '__x', 'true', 'False', 'null', 'PSItem', 'PSVersionTable', 'WhatIfPreference', 'ErrorActionPreference', 'Host', 'Input', '_') {
            Test-HUQSParamNameBlocked $n | Should -BeTrue -Because $n
        }
    }
    It 'normale Namen bleiben erlaubt' {
        foreach ($n in 'DryRun', 'Tage', 'Gruppe', 'Modus', 'TenantKeys', 'MyToken', 'Benutzer', 'Export') {
            Test-HUQSParamNameBlocked $n | Should -BeFalse -Because $n
        }
    }
    It 'Meldung nennt den ersten gesperrten Namen (aus dem @param-Kopf)' {
        $code = "# @param Tage|int|Tage|30`n# @param TenantKey|string|Tenant|x`n# @param true|bool|Wahr|true`n'x'"
        $defs = @(Get-HUQSParams $code)
        $defs.Count | Should -Be 3
        Get-HUQSParamNameError $defs | Should -Be "Parameter 'TenantKey' ist nicht erlaubt (geschuetzter Name)"
        Get-HUQSParamNameError @(Get-HUQSParams "# @param true|bool|W|true") | Should -Match "'true'"
        Get-HUQSParamNameError @('Tage', '__Tenants') | Should -Match "'__Tenants'"
        Get-HUQSParamNameError @(Get-HUQSParams "# @param Tage|int|Tage|30") | Should -Be ''
        Get-HUQSParamNameError @() | Should -Be ''
    }
    It 'keines der mitgelieferten Beispiel-Snippets wird abgelehnt' {
        $j = (Read-Utf8T (Join-Path $script:Repo 'Config\quick-snippets.example.json')) | ConvertFrom-Json
        $sn = @($j.snippets)
        $sn.Count | Should -BeGreaterThan 0
        foreach ($s in $sn) {
            Get-HUQSParamNameError @(Get-HUQSParams "$($s.code)") | Should -Be '' -Because "$($s.name)"
        }
    }
}

Describe 'Geschuetzte Parameternamen: Quick Script am PC' {
    It 'Start-HUQSRun prueft die Namen, bevor ein Runspace entsteht' {
        $err = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Repo 'Functions\UI-QuickScript.ps1'), [ref]$null, [ref]$err)
        $fn = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Start-HUQSRun' }, $true))[0]
        $fn | Should -Not -BeNullOrEmpty
        $t = $fn.Extent.Text
        $iChk = $t.IndexOf('Get-HUQSParamNameError')
        $iRs = $t.IndexOf('CreateRunspace')
        $iChk | Should -BeGreaterThan 0
        $iRs | Should -BeGreaterThan $iChk
        # die Werte, die in den Lauf gehen (__Params), werden mitgeprueft
        $t.Substring($iChk - 20, 200) | Should -Match 'pv\.Keys'
        # nach der Meldung geht es nicht weiter
        $t.Substring($iChk, 600) | Should -Match 'if \(\$pnErr\) \{[^\r\n]*return \}'
    }
}

Describe 'Geschuetzte Parameternamen: Fernbedienung nutzt dieselbe Liste' {
    It 'HU.Remote.ps1 allein in frischem Runspace: Liste aus HU.QSParams.ps1, gesperrt bleibt gesperrt' {
        $ps = [powershell]::Create()
        try {
            [void]$ps.AddScript({
                    param($f)
                    Set-StrictMode -Version 1.0
                    . $f
                    $d = { param($n) , @([pscustomobject]@{ Name = $n; Type = 'string'; Label = $n; Default = ''; Choices = @() }) }
                    [pscustomobject]@{
                        Loaded = [bool](Get-Command Test-HUQSParamNameBlocked -ErrorAction SilentlyContinue)
                        Token  = (Test-HURemoteParams (& $d 'Token') @{}).Ok
                        Under  = (Test-HURemoteParams (& $d '__Tk') @{}).Ok
                        Pref   = (Test-HURemoteParams (& $d 'WhatIfPreference') @{}).Ok
                        Tage   = (Test-HURemoteParams (& $d 'Tage') @{ Tage = '5' }).Ok
                        Msg    = (Test-HURemoteParams (& $d 'Settings') @{}).Error
                    }
                }).AddArgument((Join-Path $script:Repo 'Core\HU.Remote.ps1'))
            $r = @($ps.Invoke())[0]
            @($ps.Streams.Error).Count | Should -Be 0
        } finally { $ps.Dispose() }
        $r.Loaded | Should -BeTrue
        $r.Token | Should -BeFalse
        $r.Under | Should -BeFalse
        $r.Pref | Should -BeFalse
        $r.Tage | Should -BeTrue
        $r.Msg | Should -Be "Parameter 'Settings' ist nicht erlaubt (geschuetzter Name)"
    }
    It 'fehlt HU.QSParams.ps1 neben HU.Remote.ps1, wird jeder Parameter abgelehnt (nichts gelockert)' {
        $d = Join-Path $script:TestRoot 'nur-remote'
        New-Item -Path $d -ItemType Directory -Force | Out-Null
        Copy-Item (Join-Path $script:Repo 'Core\HU.Remote.ps1') $d
        $ps = [powershell]::Create()
        try {
            [void]$ps.AddScript({
                    param($f)
                    . $f
                    $defs = @([pscustomobject]@{ Name = 'Tage'; Type = 'int'; Label = 'Tage'; Default = '5'; Choices = @() })
                    [pscustomobject]@{ Loaded = [bool](Get-Command Test-HUQSParamNameBlocked -ErrorAction SilentlyContinue); R = (Test-HURemoteParams $defs @{}); Empty = (Test-HURemoteParams @() @{}).Ok }
                }).AddArgument((Join-Path $d 'HU.Remote.ps1'))
            $r = @($ps.Invoke())[0]
        } finally { $ps.Dispose() }
        $r.Loaded | Should -BeFalse
        $r.R.Ok | Should -BeFalse
        $r.R.Error | Should -Match 'nicht geladen'
        $r.Empty | Should -BeTrue
    }
    It 'keine eigene Liste mehr in HU.Remote.ps1' {
        $src = Read-Utf8T (Join-Path $script:Repo 'Core\HU.Remote.ps1')
        $src | Should -Not -Match 'HURemoteBlockedParams'
        $src | Should -Match 'Test-HUQSParamNameBlocked'
    }
}
