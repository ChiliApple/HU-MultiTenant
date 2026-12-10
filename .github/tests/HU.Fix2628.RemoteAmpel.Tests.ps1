#Requires -Version 5.1
<#
.SYNOPSIS
    Pester-Tests zur Nacharbeit 2.6.28: Ampel einer Teilauswahl am Handy wie am PC (Core\HU.RemoteRun.ps1 liefert je Zelle
    'nicht vollstaendig gelesen', Core\HU.RemoteWeb.ps1 rechnet wie Get-HUSecLight).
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

Describe 'Ampel am Handy wie am PC (Teilauswahl)' {
    BeforeAll {
        . (Join-Path $script:Repo 'Core\HU.Remote.ps1')
        . (Join-Path $script:Repo 'Core\HU.RemoteRun.ps1')
        . (Join-Path $script:Repo 'Core\HU.RemoteWeb.ps1')
    }
    It 'Zellen tragen "nicht vollstaendig gelesen" (i) mit, sonst false' {
        function global:Get-HUSecRules { @([pscustomobject]@{ Id = 'A01'; Sev = 'Hoch'; Area = 'Entra'; Title = 'X' }, [pscustomobject]@{ Id = 'A02'; Sev = 'Hoch'; Area = 'Entra'; Title = 'Y' }, [pscustomobject]@{ Id = 'A03'; Sev = 'Hoch'; Area = 'Entra'; Title = 'Z' }) }
        function global:Get-HUSecWhy($Id) { '' }
        function global:Get-HUSecItemsLabel($Id) { '' }
        function global:Test-HUSecItemsExport($Id) { $true }
        function global:Invoke-HUSecCatalog { param($TenantKey, $Settings, $RuleIds)
            @([pscustomobject]@{ RuleId = 'A01'; Status = 'OK'; Reason = ''; Count = $null; Detail = 'teilweise'; Complete = $false },
                [pscustomobject]@{ RuleId = 'A02'; Status = 'OK'; Reason = ''; Count = $null; Detail = 'alles'; Complete = $true },
                [pscustomobject]@{ RuleId = 'A03'; Status = 'NichtPruefbar'; Reason = 'Recht'; Count = $null; Detail = 'kein Recht' }) }
        function global:Get-HUSecLight { param($Results, $Key) [pscustomobject]@{ Color = 'Gelb'; Ok = 2; Checked = 2 } }
        try {
            $S = New-HURemoteState
            $S.Tenants = @([pscustomobject]@{ key = 'a'; name = 'A' })
            $d = Get-HURemoteSecData $S ([pscustomobject]@{})
            $c = @{}; foreach ($x in @($d.cells)) { $c["$($x.r)"] = $x }
            $c['A01'].i | Should -BeTrue
            $c['A02'].i | Should -BeFalse
            $c['A03'].i | Should -BeFalse
            $c['A03'].x | Should -Be 'Recht'
        } finally { foreach ($f in 'Get-HUSecRules', 'Get-HUSecWhy', 'Invoke-HUSecCatalog', 'Get-HUSecLight', 'Get-HUSecItemsLabel', 'Test-HUSecItemsExport') { Remove-Item "function:global:$f" -ErrorAction SilentlyContinue } }
    }
    It 'sxLight macht gelb bei Recht/Technik nicht pruefbar und bei unvollstaendig gelesenem OK, wie Get-HUSecLight' {
        $fn = [regex]::Match($script:HURemoteJs, '(?s)function sxLight\(key, rules\) \{.*?\n  \}').Value
        $fn | Should -Not -BeNullOrEmpty
        $fn | Should -Match "c\.s === 'NichtPruefbar' && \(c\.x === 'Recht' \|\| c\.x === 'Technisch'\)"
        $fn | Should -Match "if \(c\.i\) \{ weak\+\+; \}"
        $fn | Should -Match "dev > 0 \|\| weak > 0 \? 'Gelb'"
        # gleiche Gruende wie am PC (Lizenz, nicht anwendbar und Handpruefung zaehlen nicht)
        $pc = Read-Utf8N (Join-Path $script:Repo 'Core\HU.SecCatalog.psm1')
        $pc | Should -Match "\`$_\.Status -eq 'NichtPruefbar' -and `"\`$\(\`$_\.Reason\)`" -in 'Recht', 'Technisch'"
        $pc | Should -Match "\`$_\.Complete -eq \`$false"
        $fn | Should -Not -Match 'Lizenz|Manuell|NichtAnwendbar'
    }
}
