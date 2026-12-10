#Requires -Version 5.1
# Geheimnis-Abfrage: nie Get-Credential oder Read-Host in der App (unter PowerShell 7 Konsolenabfrage in der versteckten Konsole,
# die App wartete dann unsichtbar beim Signieren, 2.6.27). Pull.ps1 laeuft in einer sichtbaren Konsole und ist ausgenommen.
BeforeAll {
    $script:Root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
    $script:Dateien = @(Get-ChildItem -LiteralPath $script:Root -Recurse -Include '*.ps1', '*.psm1' -File |
            Where-Object { $rel = $_.FullName.Substring("$($script:Root)".Length).TrimStart('\'); $rel -notmatch '^(\.github|Tools|Templates|Extensions|skills)\\' -and $_.Name -ne 'Pull.ps1' })
    function script:Get-Befehle([string]$Pfad, [string[]]$Namen) {
        $tok = $null; $err = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Pfad, [ref]$tok, [ref]$err)
        return @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $Namen -contains "$($n.GetCommandName())" }, $true))
    }
}

Describe 'Geheimnis-Abfrage ohne Konsole' {
    It 'kein Get-Credential, Read-Host oder Out-GridView im Programmcode (ausser Pull.ps1)' {
        $script:Dateien.Count | Should -BeGreaterThan 10
        $funde = @(foreach ($f in $script:Dateien) {
                foreach ($b in (Get-Befehle $f.FullName @('Get-Credential', 'Read-Host', 'Out-GridView'))) { "$($f.Name):$($b.Extent.StartLineNumber) $($b.GetCommandName())" }
            })
        $funde | Should -BeNullOrEmpty
    }
    It 'Token-Abfrage beim Signieren nutzt das eigene Fenster Read-HUSecret' {
        $f = Join-Path $script:Root 'Functions\UI-Update.ps1'
        $tok = $null; $err = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tok, [ref]$err)
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Save-GitHubTokenFromPrompt' }, $true)
        $fn | Should -Not -BeNullOrEmpty
        $fn.Extent.Text | Should -Match 'Read-HUSecret'
    }
    It 'Read-HUSecret: Fenster mit PasswordBox, Speichern und Abbrechen, Rueckgabe PSCredential' {
        $f = Join-Path $script:Root 'Functions\UI-Common.ps1'
        $tok = $null; $err = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tok, [ref]$err)
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-HUSecret' }, $true)
        $fn | Should -Not -BeNullOrEmpty
        $t = $fn.Extent.Text
        $t | Should -Match '<PasswordBox x:Name="pwd"'
        $t | Should -Match 'x:Name="btnOk"'
        $t | Should -Match 'IsCancel="True"'
        $t | Should -Match 'PSCredential'
        # XAML ohne Theme laden (Styles durch leere ersetzt): Aufbau muss gueltig sein
        $x = [regex]::Match($t, "(?s)@'\r?\n(.*?)\r?\n'@").Groups[1].Value
        $x | Should -Not -BeNullOrEmpty
        $x = $x -replace 'Style="\{StaticResource [A-Za-z]+\}"', '' -replace '<!--HU:THEME-->', ''
        Add-Type -AssemblyName PresentationFramework
        $xr = [System.Xml.XmlReader]::Create((New-Object System.IO.StringReader $x))
        $win = [Windows.Markup.XamlReader]::Load($xr)
        $win | Should -Not -BeNullOrEmpty
        $win.FindName('pwd').GetType().Name | Should -Be 'PasswordBox'
    }
}
