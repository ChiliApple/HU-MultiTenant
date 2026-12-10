#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests zur Nacharbeit 2.6.28: geschuetzte Parameternamen bei geplanten Skriptmeldungen (Core\HU.TeamsJobs.psm1),
    gleiche Pruefung wie Quick Script und Fernbedienung (Core\HU.QSParams.ps1).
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

Describe 'Geplante Skriptmeldung: geschuetzte Parameternamen' {
    BeforeAll {
        Import-Module (Join-Path $script:Repo 'Core\HU.Notify.psm1') -Force -DisableNameChecking
        $nf = & (Get-Module HU.Notify) { $script:NotifyFile }
        if (-not "$nf".StartsWith($script:TestRoot)) { throw "Teams-Ziele zeigen nicht in den Testordner ($nf) - Abbruch, damit keine echten Karten gesendet werden" }
        Import-Module (Join-Path $script:Repo 'Core\HU.TeamsJobs.psm1') -Force -DisableNameChecking
        function script:New-TestApp([string]$Name, [switch]$NoParams) {
            $app = Join-Path $script:TestRoot $Name
            New-Item -Path (Join-Path $app 'Core') -ItemType Directory -Force | Out-Null
            foreach ($f in 'HU.Notify.psm1', 'HU.Graph.psm1', 'HU.QSParams.ps1', 'HU.QSRuntime.ps1') {
                if ($NoParams -and $f -eq 'HU.QSParams.ps1') { continue }
                Copy-Item (Join-Path $script:Repo "Core\$f") (Join-Path $app 'Core')
            }
            Set-Content -LiteralPath (Join-Path $app 'Core\HU.Auth.psm1') -Encoding UTF8 -Value "function Get-GraphToken { param(`$TenantKey, `$Settings) 'tok-test' }`nExport-ModuleMember -Function Get-GraphToken"
            return $app
        }
        $script:App = New-TestApp 'app'
        $script:Set = [pscustomobject]@{ tenants = @([pscustomobject]@{ key = 'a' }) }
        function script:Get-Code([string]$Param, [string]$Marker) { "# @param $Param|string|Wert|x`nSet-Content -LiteralPath '$Marker' -Value 1" }
    }
    It 'geschuetzter Name: klarer Fehler, Skript startet nicht' {
        foreach ($n in 'Token', 'TenantKey', 'Settings') {
            $m = Join-Path $script:TestRoot "lauf-$n.txt"
            $r = Invoke-HUTeamsScript -Code (Get-Code $n $m) -Name 'Test' -Tenants @('a') -Settings $script:Set -AppRoot $script:App
            (@($r.Errors) -join ' | ') | Should -Match "Parameter '$n' ist nicht erlaubt \(geschuetzter Name\) - Skript nicht gestartet" -Because $n
            Test-Path -LiteralPath $m | Should -BeFalse -Because $n
        }
    }
    It 'gespeicherter Auftrag mit geschuetztem Namen endet mit Fehler und nennt den Parameter' {
        $m = Join-Path $script:TestRoot 'lauf-auftrag.txt'
        New-Item -Path (Join-Path $script:App 'Config') -ItemType Directory -Force | Out-Null
        @{ snippets = @(@{ name = 'Geschuetzt'; code = (Get-Code 'Token' $m) }) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $script:App 'Config\quick-snippets.json') -Encoding UTF8
        $h = Get-HUTeamsCodeHash (Get-HUTeamsSnippetCode -AppRoot $script:App -Name 'Geschuetzt')
        $j = New-HUTeamsJob -Name 'Geschuetzt' -Kind Script -Options @{ snippet = 'Geschuetzt'; snippetHash = $h }; $j.Id = ''
        $r = Invoke-HUTeamsJob -Job $j -Settings $script:Set -AppRoot $script:App
        $r.Code | Should -Not -Be 0
        $r.Success | Should -BeFalse
        $r.Message | Should -Match "Parameter 'Token' ist nicht erlaubt"
        Test-Path -LiteralPath $m | Should -BeFalse
    }
    It 'normaler Name: Skript laeuft (Gegenprobe)' {
        $m = Join-Path $script:TestRoot 'lauf-ok.txt'
        $r = Invoke-HUTeamsScript -Code (Get-Code 'Tage' $m) -Name 'Test' -Tenants @('a') -Settings $script:Set -AppRoot $script:App
        @($r.Errors).Count | Should -Be 0
        Test-Path -LiteralPath $m | Should -BeTrue
    }
    It 'fehlt HU.QSParams.ps1, wird abgelehnt (nichts gelockert)' {
        $app2 = New-TestApp 'app-ohne' -NoParams
        $m = Join-Path $script:TestRoot 'lauf-ohne.txt'
        $r = Invoke-HUTeamsScript -Code (Get-Code 'Tage' $m) -Name 'Test' -Tenants @('a') -Settings $script:Set -AppRoot $app2
        @($r.Errors).Count | Should -BeGreaterThan 0
        Test-Path -LiteralPath $m | Should -BeFalse
    }
}
