#Requires -Version 5.1
<#
.SYNOPSIS
    Waechter-Tests 2.6.31 (Oberflaeche WIN-Updates): Nach dem Doppelklick in der Uebersicht ist links "Geraete" markiert,
    und ein Klick auf die schon markierte Ansicht hebt die Einschraenkung auf eine Version wieder auf.
#>

BeforeAll {
    $root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
    $script:Ui = [IO.File]::ReadAllText((Join-Path $root 'Functions\UI-WinUpdates.ps1'))
}

Describe 'WIN-Updates: Geraeteliste einer Version (2.6.31)' {
    It 'Doppelklick in der Uebersicht markiert links Geraete und setzt die Einschraenkung erst danach' {
        $m = [regex]::Match($script:Ui, '(?s)Add_MouseDoubleClick\(\{.*?\}\)')
        $m.Success | Should -BeTrue
        $a = $m.Value.IndexOf("Select-HUWuView 'devices'")
        $b = $m.Value.IndexOf('$script:WuDevFilter = $ver')
        $a | Should -BeGreaterThan 0
        $b | Should -BeGreaterThan $a
    }
    It 'Klick auf die schon markierte Ansicht hebt die Einschraenkung auf' {
        $m = [regex]::Match($script:Ui, '(?s)\[''lstWuView''\]\.Add_PreviewMouseLeftButtonUp\(\{.*?\r?\n        \}\)')
        $m.Success | Should -BeTrue
        $m.Value | Should -Match '\$script:WuDevFilter = '''''
        $m.Value | Should -Match 'Update-HUWuView'
        $m.Value | Should -Match '-eq \$script:WuView'
    }
    It 'der Hinweis nennt den Weg zurueck' {
        $script:Ui | Should -Match 'links auf ''Ger\$\(\[char\]0xE4\)te'' klicken zeigt wieder alle'
    }
}
