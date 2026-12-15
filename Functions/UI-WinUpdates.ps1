#Requires -Version 5.1
<#
.SYNOPSIS
    Reiter "Wartung", Ansicht "WIN-Updates" (ab 2.6.3; lesen, anlegen, aendern, zuweisen, loeschen): Windows-Versionen und Patchstand der Geraete,
    Update-Ringe und Update-Profile ueber alle angehakten Tenants.
.DESCRIPTION
    Daten: Core\HU.WinUpdate.psm1 (Get-HUWuInventory), im Hintergrund je Tenant gelesen und zwischengespeichert.
    Ansichten: Uebersicht (Versionen x Tenants), Ringe und Profile, Geraete (Filter, Doppelklick in der Uebersicht
    zeigt die Geraete dieser Version). Export als CSV.
.NOTES
    Dot-Source aus Main.ps1. Zielmaschine: der PC, auf dem HU-MultiTenant laeuft.
#>

$script:WuRaw = @{}          # Tenant -> @{ Inv; Time }
$script:WuView = 'matrix'
$script:WuDevFilter = ''     # Version, auf die die Geraeteliste eingeschraenkt ist (aus der Uebersicht)
$script:WuDevTenant = ''     # dazu der Tenant (Schluessel) der Zeile, aus der der Doppelklick kam
$script:WuRows = @()
$script:WuGroups = @{}       # Key (Art|name) -> zusammengefasster Eintrag (Ringe und Profile)
$script:WuSelKey = ''        # markierter Eintrag in Ringe und Profile
$script:WuSelPending = $null # Umbenennen laeuft: @{ Old; New } - die Markierung zieht mit, sobald der alte Name weg ist
$script:WuProgress = @{}     # Tenant -> @{ Time; Sums } (Summenberichte, Spalte Fortschritt)
$script:WuProgRows = @()     # offene Geraete eines Feature-Updates (Ansicht 'progress')
$script:WuProgTitle = ''     # wofuer die Geraeteliste gilt
$script:WuProgPending = $null # laufende Abfrage der Geraeteliste: @{ Title }
$script:WuChoices = $null    # Zielversionen und beschleunigbare Updates aus dem Katalog
$script:WuChoicesError = ''  # warum die Auswahl nicht gelesen werden konnte (074 B18)
$script:WuLoadTries = 0      # Neustarts des Lesens ohne Ergebnis hintereinander (074 B18)
$script:WuSetCtl = @{}       # Eingabefelder im Bereich Einstellungen

function Show-HUWuMode([bool]$On) {
    $c = $script:Controls
    $c['pnlWuLeft'].Visibility = $(if ($On) { 'Visible' } else { 'Collapsed' })
    $c['pnlWuRight'].Visibility = $c['pnlWuLeft'].Visibility
    Set-HUToggleLook $c['btnRemModeWu'] $On
    if ($On) {
        if (-not $c['spWuTenants'].Children.Count) { Update-HUWuTenantChecks }
        # sofort lesen; Stand aelter als 15 Minuten wird beim Oeffnen erneuert
        $old = @($script:WuRaw.Values | Where-Object { $_.Time -lt (Get-Date).AddMinutes(-15) }).Count
        Start-HUWuLoad -Force:($old -gt 0)
        Update-HUWuView
    }
}

function Update-HUWuTenantChecks {
    $sp = $script:Controls['spWuTenants']
    $sp.Children.Clear()
    $saved = @(Get-HUStateValue 'wuTenants' @())
    if (-not $saved.Count) { $saved = @($script:Settings.tenants | ForEach-Object { "$($_.key)" }) }
    foreach ($t in @($script:Settings.tenants)) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Content = "$($t.displayName)"; $cb.Tag = "$($t.key)"
        $cb.Foreground = Get-HUBrush '#CCCCCC' 'Fg'; $cb.FontSize = 11
        $cb.Margin = [System.Windows.Thickness]::new(0, 1, 10, 1)
        $cb.IsChecked = ($saved -contains "$($t.key)")
        $cb.Add_Checked({ if (-not $script:TenantToggleBusy) { Save-HUWuTenants } })
        $cb.Add_Unchecked({ if (-not $script:TenantToggleBusy) { Save-HUWuTenants } })
        [void]$sp.Children.Add($cb)
    }
    if (@($script:Settings.tenants).Count -gt 1) { Add-HUTenantAllToggle $sp { Save-HUWuTenants } }
}

function Get-HUWuTenants { return @(Get-HUCheckedTenants $script:Controls['spWuTenants']) }

function Save-HUWuTenants {
    Set-HUStateValue 'wuTenants' @(Get-HUWuTenants)
    Start-HUWuLoad
    Update-HUWuView
}

# Im Hintergrund lesen: nur Tenants ohne Stand (oder alle mit -Force). Der Update-Katalog ist fuer alle gleich.
function Start-HUWuLoad([switch]$Force) {
    $want = @(Get-HUWuTenants)
    if ($Force) { foreach ($k in $want) { $script:WuRaw.Remove($k) } }
    $need = @($want | Where-Object { -not $script:WuRaw[$_] })
    if (-not $need.Count) { return }
    if (Test-HUJobRunning 'WuLoad') { return }
    $cat = $null
    foreach ($v in $script:WuRaw.Values) { if ($v.Inv.Catalog -and $v.Inv.Catalog.Count) { $cat = $v.Inv.Catalog; break } }
    $script:Controls['lblWuState'].Text = "Lese Windows-Updates aus $($need.Count) Tenant(s) ..."
    Set-HUWuRunDot $true
    [void](Start-HUJob -Name 'WuLoad' -Quiet -Output $script:Controls['rtbRem'] -Vars @{ Need = $need; Cat = $cat; NeedChoices = (-not $script:WuChoices) } -Code {
            $c = $Cat
            foreach ($k in $Need) {
                try {
                    $inv = Get-HUWuInventory -TenantKey $k -Settings $Settings -Catalog $c
                    if (-not $c -and $inv.Catalog -and $inv.Catalog.Count) { $c = $inv.Catalog }
                    foreach ($e in @($inv.Errors)) { Write-HULog -Message "Windows-Updates: $e" -Level 'WARN' -Tenant $k }
                    Write-HULog -Message "Windows-Updates: $(@($inv.Devices).Count) Geraet(e), $(@($inv.Policies).Count) Ring(e)/Profil(e)" -Level 'INFO' -Tenant $k
                    $inv
                } catch {
                    Write-HULog -Message "Windows-Updates: $($_.Exception.Message)" -Level 'ERROR' -Tenant $k
                    [pscustomobject]@{ Tenant = $k; Devices = @(); Policies = @(); Catalog = $c; Errors = @("$($_.Exception.Message)") }
                }
            }
            # Zielversionen und beschleunigbare Updates (fuer + Feature-Update / + Expedite) - einmal je Sitzung.
            # 074 B18: klappt es beim ersten Tenant nicht, der Reihe nach beim naechsten; der Grund geht an die Oberflaeche
            if ($NeedChoices) {
                $why = @()
                foreach ($k in @($Need)) {
                    try { [pscustomobject]@{ WuChoices = (Get-HUWuCatalogChoices -TenantKey $k -Settings $Settings) }; $why = @(); break }
                    catch { $why += "$($_.Exception.Message)"; Write-HULog -Message "Katalog-Auswahl: $($_.Exception.Message)" -Level 'WARN' -Tenant $k }
                }
                if ($why.Count) { [pscustomobject]@{ WuChoicesError = ($why | Select-Object -Last 1) } }
            }
        } -OnDone {
            param($Result, $Errors)
            $got = 0
            foreach ($r in @($Result | Where-Object { $_ -and $_.PSObject.Properties['Tenant'] -and $_.PSObject.Properties['Devices'] })) { $script:WuRaw["$($r.Tenant)"] = @{ Inv = $r; Time = Get-Date }; $got++ }
            foreach ($r in @($Result | Where-Object { $_ -and $_.PSObject.Properties['WuChoices'] })) { $script:WuChoices = $r.WuChoices; $script:WuChoicesError = '' }
            foreach ($r in @($Result | Where-Object { $_ -and $_.PSObject.Properties['WuChoicesError'] })) { $script:WuChoicesError = "$($r.WuChoicesError)" }
            Update-HUWuView
            # 074 B18: hoechstens 3-mal hintereinander ohne Ergebnis neu starten - sonst Dauerschleife mit Graph-Last
            if ($got) { $script:WuLoadTries = 0 } else { $script:WuLoadTries++ }
            if (@(Get-HUWuTenants | Where-Object { -not $script:WuRaw[$_] }).Count) {
                if ($script:WuLoadTries -lt 3) { Start-HUWuLoad }
                else { $script:WuLoadTries = 0; Write-HULog -Message 'Windows-Updates: Lesen dreimal ohne Ergebnis abgebrochen - Protokoll pruefen, dann "Neu laden"' -Level 'ERROR'; $script:Controls['lblWuState'].Text = 'Lesen ohne Ergebnis abgebrochen - siehe Protokoll' }
            }
        })
}

function Get-HUWuInventories { return @(foreach ($k in @(Get-HUWuTenants)) { if ($script:WuRaw[$k]) { $script:WuRaw[$k].Inv } }) }

function Get-HUWuTenantNames {
    $n = @{}; foreach ($t in @($script:Settings.tenants)) { $n["$($t.key)"] = $(if ("$($t.displayName)") { "$($t.displayName)" } else { "$($t.key)" }) }
    return $n
}

# Vorfilter (Haken oben): Patchstand, Sync, Besitz, Windows 10
function Test-HUWuDeviceFilter($D) {
    $c = $script:Controls
    $n = $script:HUWuStateChecks["$(Get-HUWuStateOf $D)"]; if (-not $n) { $n = 'chkWuUnknown' }
    if (-not $c[$n].IsChecked) { return $false }
    if ($c['chkWuCompany'].IsChecked -and "$($D.Besitz)" -ne 'company') { return $false }
    if ($c['chkWuWin10'].IsChecked -and "$($D.Version)" -notlike 'Windows 10*') { return $false }
    return $true
}

# Haken je Zustand (Schluessel aus Get-HUWuStates im Kern). Neuer Zustand: hier und in der XAML einen Haken ergaenzen.
$script:HUWuStateChecks = [ordered]@{ ueberfaellig = 'chkWuOld'; frist = 'chkWuGrace'; aktuell = 'chkWuCurrent'; keinsync = 'chkWuNoSync'; unbekannt = 'chkWuUnknown' }

# Spalte "Frist" der Geraeteliste: bis wann die Frist laeuft bzw. seit wann sie um ist
function Get-HUWuDueText($D) {
    switch ("$(Get-HUWuStateOf $D)") {
        'frist' { if ($D.PSObject.Properties['FristBis'] -and $D.FristBis) { return "bis $(([datetime]$D.FristBis).ToString('dd.MM.yyyy'))" } }
        'ueberfaellig' { if ($D.PSObject.Properties['UeberfaelligTage'] -and $null -ne $D.UeberfaelligTage) { return "um seit $([int]$D.UeberfaelligTage) T." } }
    }
    return ''
}

# Zeilen -> DataTable; Spalten mit nur ganzen Zahlen werden Int32 (richtige Sortierung). -1 bei Fehlende Updates = unbekannt
function ConvertTo-HUWuDataTable([object[]]$Rows) {
    $dt = New-Object System.Data.DataTable
    $rows = @($Rows | Where-Object { $_ })
    if (-not $rows.Count) { return , $dt }   # Komma: sonst rollt PowerShell die Tabelle in Zeilen aus
    $cols = @($rows[0].PSObject.Properties | ForEach-Object { $_.Name })
    # 074 B8: Tenant-Namen mit . ( ) [ ] , / usw. ergeben in WPF einen falschen Bindungspfad (leere Zellen) -
    # solche Spalten heissen intern c0, c1 ...; die Ueberschrift kommt aus Caption (AutoGeneratingColumn)
    $cn = @{}; $i = 0
    foreach ($n in $cols) { $cn[$n] = $(if ($n -match '^[A-Za-z0-9_ %-]+$') { $n } else { "c$i" }); $i++ }
    foreach ($n in $cols) {
        $num = $true
        foreach ($r in $rows) { $v = $r.$n; if ($null -ne $v -and "$v" -ne '' -and -not ($v -is [int] -or $v -is [long] -or $v -is [double])) { $num = $false; break } }
        $col = $dt.Columns.Add($cn[$n], $(if ($num) { [int] } else { [string] })); $col.Caption = $n
    }
    foreach ($r in $rows) {
        $dr = $dt.NewRow()
        foreach ($n in $cols) { $v = $r.$n; $k = $cn[$n]; $dr[$k] = $(if ($dt.Columns[$k].DataType -eq [int]) { if ($null -eq $v -or "$v" -eq '') { [DBNull]::Value } else { [int]$v } } else { "$v" }) }
        [void]$dt.Rows.Add($dr)
    }
    return , $dt
}

# Wert einer Zeile (DataRowView) lesen
function Get-HUWuCell($Item, [string]$Name) {
    if ($Item -is [System.Data.DataRowView]) {
        if ($Item.Row.Table.Columns.Contains($Name)) { return "$($Item[$Name])" }
        # Spalten mit Umlaut oder Sonderzeichen heissen intern c0, c1 ... (074 B8) - dann ueber die Ueberschrift suchen
        foreach ($col in $Item.Row.Table.Columns) { if ([string]::Equals("$($col.Caption)", $Name, [StringComparison]::Ordinal)) { return "$($Item[$col.ColumnName])" } }
        return $null
    }
    if ($Item -and $Item.PSObject.Properties[$Name]) { return "$($Item.$Name)" }
    return $null
}

function Test-HUWuDriverFilter($D) {
    $c = $script:Controls
    $cb = switch ("$($D.Status)") { 'pruefen' { $c['chkDrvReview'] } 'freigegeben' { $c['chkDrvApproved'] } 'ausgesetzt' { $c['chkDrvSuspended'] } 'abgelehnt' { $c['chkDrvDeclined'] } default { $c['chkDrvReview'] } }
    if (-not $cb.IsChecked) { return $false }
    if ($c['chkDrvRecommended'].IsChecked -and "$($D.Kategorie)" -ne 'empfohlen') { return $false }
    if ($c['chkDrvApplicable'].IsChecked -and [int]$D.Geraete -le 0) { return $false }
    if ($c['chkDrvRecent'].IsChecked -and "$($D.Datum)" -and "$($D.Datum)" -lt (Get-Date).AddMonths(-12).ToString('yyyy-MM-dd')) { return $false }
    return $true
}

# Kopf eines Tenants (Uebersicht und Geraeteliste): Satz zum neuesten Sicherheitsupdate und zur Frist, darunter je Zustand eine Kachel.
# Namen, Farben und Hilfetexte kommen aus Get-HUWuStates im Kern.
function New-HUWuTenantHead($Inv, [hashtable]$Names) {
    $ae = [char]0xE4; $ue = [char]0xFC
    $s = Get-HUWuSummary $Inv
    $sp = New-Object System.Windows.Controls.StackPanel
    $bd = New-Object System.Windows.Controls.Border
    $bd.Background = Get-HUBrush '#2D2D30' 'Bg'; $bd.CornerRadius = [System.Windows.CornerRadius]::new(6)
    $bd.Padding = [System.Windows.Thickness]::new(14, 10, 14, 10); $bd.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
    $in = New-Object System.Windows.Controls.StackPanel
    # neuestes Sicherheitsupdate der haeufigsten Version
    $top = @(@($Inv.Devices) | Group-Object Version | Sort-Object Count -Descending | Select-Object -First 1)[0]
    $lt = ''; if ($top -and $Inv.Catalog) { $b0 = @($top.Group)[0].BuildNr; if ($b0) { $lt = "$(Get-HUWuLatestText $Inv.Catalog ([int]$b0))" } }
    $dat = ''; if ($lt -match 'vom (\d{2}\.\d{2}\.\d{4})$') { $dat = $Matches[1] }
    $tn = "$(if ($Names.ContainsKey("$($Inv.Tenant)")) { $Names["$($Inv.Tenant)"] } else { $Inv.Tenant })"
    $t0 = New-Object System.Windows.Controls.TextBlock; $t0.FontSize = 11; $t0.Foreground = Get-HUBrush '#AAAAAA' 'Fg'; $t0.Text = $tn
    $t1 = New-Object System.Windows.Controls.TextBlock; $t1.FontSize = 15; $t1.FontWeight = 'SemiBold'; $t1.Foreground = Get-HUBrush '#FFFFFF' 'Fg'; $t1.TextWrapping = 'Wrap'
    $t1.Text = "$(if ($dat) { "Neuestes Sicherheitsupdate vom ${dat}: " })$([int]$s.States['aktuell']) von $($s.Total) Ger${ae}ten sind aktuell"
    $t2 = New-Object System.Windows.Controls.TextBlock; $t2.FontSize = 12; $t2.Foreground = Get-HUBrush '#AAAAAA' 'Fg'; $t2.TextWrapping = 'Wrap'; $t2.Margin = [System.Windows.Thickness]::new(0, 2, 0, 0)
    $fr = $(if ($Inv.PSObject.Properties['Frist'] -and $Inv.Frist) { "$($Inv.Frist.Days) Tage laut $($Inv.Frist.Source)" } else { '' })
    $t2.Text = $(if ($s.Due) { "Frist l${ae}uft bis $(([datetime]$s.Due).ToString('dd.MM.'))$(if ($fr) { " ($fr)" }). Danach gelten Ger${ae}te ohne dieses Update als ${ue}berf${ae}llig." }
        elseif ($fr) { "Frist je Update: $fr. Derzeit l${ae}uft f${ue}r kein Ger${ae}t eine Frist." } else { '' })
    $t2.ToolTip = "Die Frist kommt aus dem zugewiesenen Update-Ring: Aufschub + Frist + Nachfrist f${ue}r Qualit${ae}tsupdates, gerechnet ab dem Erscheinen des Updates. Bei mehreren Ringen gilt der l${ae}ngste, ohne zugewiesenen Ring gelten 10 Tage."
    [void]$in.Children.Add($t0); [void]$in.Children.Add($t1); if ($t2.Text) { [void]$in.Children.Add($t2) }
    $bd.Child = $in; [void]$sp.Children.Add($bd)
    # Kacheln je Zustand
    $row = New-Object System.Windows.Controls.WrapPanel; $row.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
    foreach ($st in @(Get-HUWuStates)) {
        $z = [int]$s.States[$st.Key]
        if ($st.Key -eq 'unbekannt' -and -not $z) { continue }
        $g = New-Object System.Windows.Controls.Grid; $g.Width = 168; $g.Margin = [System.Windows.Thickness]::new(0, 0, 10, 6); $g.ToolTip = "$($st.Name): $($st.Tip)"
        $bg = New-Object System.Windows.Controls.Border; $bg.Background = Get-HUBrush '#2D2D30' 'Bg'; $bg.CornerRadius = [System.Windows.CornerRadius]::new(6)
        $tint = New-Object System.Windows.Controls.Border; $tint.Background = Get-HUBrush "$($st.Accent)" 'Fg'; $tint.Opacity = 0.16; $tint.CornerRadius = [System.Windows.CornerRadius]::new(6)
        $k = New-Object System.Windows.Controls.StackPanel; $k.Margin = [System.Windows.Thickness]::new(12, 8, 12, 8)
        $lb = New-Object System.Windows.Controls.TextBlock; $lb.FontSize = 12; $lb.Foreground = Get-HUBrush "$($st.Accent)" 'Fg'; $lb.Text = "$($st.Name)"
        $nb = New-Object System.Windows.Controls.TextBlock; $nb.FontSize = 24; $nb.FontWeight = 'Bold'; $nb.Foreground = Get-HUBrush "$($st.Accent)" 'Fg'; $nb.Text = "$z"
        [void]$k.Children.Add($lb); [void]$k.Children.Add($nb)
        [void]$g.Children.Add($bg); [void]$g.Children.Add($tint); [void]$g.Children.Add($k)
        [void]$row.Children.Add($g)
    }
    [void]$sp.Children.Add($row)
    return $sp
}

# Balken je Windows-Version eines Tenants: ein Abschnitt je Zustand, so breit wie sein Anteil, mit der Zahl darin.
# $Rows = Zeilen aus Get-HUWuMatrix (schon gefiltert). Klick auf eine Zeile zeigt deren Geraete.
function New-HUWuVersionBars([object[]]$Rows, [string]$TenantKey) {
    $ae = [char]0xE4
    $states = @(Get-HUWuStates)
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Margin = [System.Windows.Thickness]::new(0, 2, 0, 14)
    $mk = {
        $g = New-Object System.Windows.Controls.Grid
        foreach ($w in 250, -1, 70) { $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $(if ($w -lt 0) { [System.Windows.GridLength]::new(1.0, [System.Windows.GridUnitType]::Star) } else { [System.Windows.GridLength]::new([double]$w) }); $g.ColumnDefinitions.Add($cd) }
        $g
    }
    # Kopfzeile mit Legende
    $h = & $mk; $h.Margin = [System.Windows.Thickness]::new(0, 0, 0, 4)
    $h1 = New-Object System.Windows.Controls.TextBlock; $h1.Text = 'Version'; $h1.FontSize = 11; $h1.Foreground = Get-HUBrush '#AAAAAA' 'Fg'
    $h2 = New-Object System.Windows.Controls.TextBlock; $h2.FontSize = 11
    foreach ($st in $states) {
        $r = New-Object System.Windows.Documents.Run "$([char]0x25A0) $($st.Name)   "; $r.Foreground = Get-HUBrush "$($st.Accent)" 'Fg'; [void]$h2.Inlines.Add($r)
    }
    $h3 = New-Object System.Windows.Controls.TextBlock; $h3.Text = "Ger${ae}te"; $h3.FontSize = 11; $h3.Foreground = Get-HUBrush '#AAAAAA' 'Fg'; $h3.HorizontalAlignment = 'Right'
    [System.Windows.Controls.Grid]::SetColumn($h2, 1); [System.Windows.Controls.Grid]::SetColumn($h3, 2)
    [void]$h.Children.Add($h1); [void]$h.Children.Add($h2); [void]$h.Children.Add($h3); [void]$sp.Children.Add($h)
    foreach ($r in @($Rows | Where-Object { $_ -and "$($_.TenantKey)" -eq $TenantKey })) {
        $line = New-Object System.Windows.Controls.Border; $line.Background = [System.Windows.Media.Brushes]::Transparent; $line.Padding = [System.Windows.Thickness]::new(0, 3, 0, 3)
        $line.Cursor = [System.Windows.Input.Cursors]::Hand; $line.Tag = "$TenantKey`t$($r.Version)"
        $tot = [int]$r.Geraete
        $tip = @("$($r.Version): $tot Ger${ae}te") + @(foreach ($st in $states) { "$($st.Name): $([int]$r.($st.Name))" }) + @($(if ("$($r.'Neuester Patch')") { "Neuester Patch: $($r.'Neuester Patch')" }), "Support: $($r.Support)", "Klick zeigt die Ger${ae}te dieser Zeile.") | Where-Object { $_ }
        $line.ToolTip = ($tip -join "`n")
        $g = & $mk
        $v = New-Object System.Windows.Controls.TextBlock; $v.Text = "$($r.Version)"; $v.FontSize = 12; $v.FontWeight = 'SemiBold'; $v.Foreground = Get-HUBrush '#E0E0E0' 'Fg'; $v.VerticalAlignment = 'Center'; $v.TextTrimming = 'CharacterEllipsis'
        $bar = New-Object System.Windows.Controls.Grid; $bar.Height = 22
        if ("$($r.Support)" -like 'abgelaufen*') {
            $seg = New-Object System.Windows.Controls.Border; $seg.Background = Get-HUBrush '#EF9A9A' 'Fg'
            $tx = New-Object System.Windows.Controls.TextBlock; $tx.Text = 'Version ohne Support'; $tx.FontSize = 11; $tx.Foreground = Get-HUBrush '#1E1E1E' 'Bg'; $tx.VerticalAlignment = 'Center'; $tx.Margin = [System.Windows.Thickness]::new(6, 0, 0, 0)
            $seg.Child = $tx; [void]$bar.Children.Add($seg)
        } else {
            foreach ($st in $states) {
                $z = [int]$r.($st.Name)
                if ($z -le 0) { continue }
                $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = [System.Windows.GridLength]::new([double]$z, [System.Windows.GridUnitType]::Star)
                $bar.ColumnDefinitions.Add($cd)
                $seg = New-Object System.Windows.Controls.Border; $seg.Background = Get-HUBrush "$($st.Accent)" 'Fg'; $seg.ClipToBounds = $true
                $tx = New-Object System.Windows.Controls.TextBlock; $tx.Text = "$z"; $tx.FontSize = 11; $tx.Foreground = Get-HUBrush '#1E1E1E' 'Bg'; $tx.VerticalAlignment = 'Center'; $tx.Margin = [System.Windows.Thickness]::new(6, 0, 0, 0)
                $seg.Child = $tx
                [System.Windows.Controls.Grid]::SetColumn($seg, $bar.ColumnDefinitions.Count - 1); [void]$bar.Children.Add($seg)
            }
        }
        $n = New-Object System.Windows.Controls.TextBlock; $n.Text = "$tot"; $n.FontSize = 12; $n.FontWeight = 'SemiBold'; $n.Foreground = Get-HUBrush '#E0E0E0' 'Fg'; $n.HorizontalAlignment = 'Right'; $n.VerticalAlignment = 'Center'
        [System.Windows.Controls.Grid]::SetColumn($bar, 1); [System.Windows.Controls.Grid]::SetColumn($n, 2)
        [void]$g.Children.Add($v); [void]$g.Children.Add($bar); [void]$g.Children.Add($n)
        $line.Child = $g
        $line.Add_MouseLeftButtonUp({
                param($s, $e)
                $p = "$($s.Tag)" -split "`t", 2
                if ($p.Count -lt 2) { return }
                # links "Geraete" markieren; das Markieren leert die Einschraenkung, deshalb wird sie danach gesetzt
                $script:WuView = 'devices'; Select-HUWuView 'devices'
                $script:WuDevFilter = $p[1]; $script:WuDevTenant = $p[0]
                Update-HUWuView
            })
        [void]$sp.Children.Add($line)
    }
    return $sp
}

# Uebersicht (statt der Tabelle): je Tenant Kopf, Kacheln und Balken je Version. Geraeteliste: nur Kopf und Kacheln ueber der Tabelle.
function Update-HUWuHead([object[]]$Invs, [hashtable]$Names, [object[]]$Rows = @()) {
    $c = $script:Controls
    $pn = $c['pnlWuHead']; $ov = $c['pnlWuOver']; $sv = $c['svWuOver']
    if (-not $pn -or -not $ov -or -not $sv) { return }
    $pn.Children.Clear(); $ov.Children.Clear()
    $list = @($Invs | Where-Object { $_ -and @($_.Devices).Count })
    $matrix = ($script:WuView -eq 'matrix')
    $sv.Visibility = $(if ($matrix) { 'Visible' } else { 'Collapsed' })
    $c['gridWu'].Visibility = $(if ($matrix) { 'Collapsed' } else { 'Visible' })
    $pn.Visibility = $(if ($script:WuView -eq 'devices' -and $list.Count) { 'Visible' } else { 'Collapsed' })
    if ($matrix) {
        if (-not $list.Count) {
            $t = New-Object System.Windows.Controls.TextBlock; $t.Text = 'Keine Daten zu dieser Auswahl.'; $t.Foreground = Get-HUBrush '#AAAAAA' 'Fg'; $t.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
            [void]$ov.Children.Add($t); return
        }
        foreach ($i in $list) {
            [void]$ov.Children.Add((New-HUWuTenantHead $i $Names))
            [void]$ov.Children.Add((New-HUWuVersionBars @($Rows) "$($i.Tenant)"))
        }
    }
    elseif ($script:WuView -eq 'devices') {
        foreach ($i in $list) { $h = New-HUWuTenantHead $i $Names; $h.Margin = [System.Windows.Thickness]::new(0, 0, 16, 0); [void]$pn.Children.Add($h) }
    }
}

# Liste links (je Tenant Ampel und Kurzfassung) und Tabelle rechts neu aufbauen
function Update-HUWuView {
    $c = $script:Controls
    if ($c['pnlWuLeft'].Visibility -ne 'Visible') { return }
    $names = Get-HUWuTenantNames
    $invs = @(Get-HUWuInventories)
    $c['lstWuTenants'].ItemsSource = @(foreach ($i in $invs) {
            $s = Get-HUWuSummary $i
            $col = switch ($s.Ampel) { 'rot' { '#EF5350' } 'gelb' { '#FFB74D' } 'gruen' { '#81C784' } default { '#AAAAAA' } }
            $warn = @(@($i.Policies) | Where-Object { $_.Hinweis } | ForEach-Object { "$($_.Name): $($_.Hinweis)" })
            $drv = @(@($i.PSObject.Properties['Drivers'] | ForEach-Object { $_.Value }) | Where-Object { $_ -and $_.Status -eq 'pruefen' -and [int]$_.Geraete -gt 0 -and "$($_.Datum)" -ge (Get-Date).AddMonths(-12).ToString('yyyy-MM-dd') }).Count
            [pscustomobject]@{ Tenant = $i.Tenant; Title = "$($names[$i.Tenant])"; Color = (ConvertTo-HUThemeColor $col 'Fg')
                Sub = "$($s.Text)$(if ($s.Haupt) { "; $($s.Haupt)" })$(if ($drv) { "; $drv Treiber (12 Monate) zu pruefen" })$(if ($i.PSObject.Properties['DevicesFailed'] -and $i.DevicesFailed) { ' | GERAETE NICHT LESBAR - Zahlen fehlen' } elseif (@($i.Errors).Count) { ' | nicht alles lesbar' })"
                Tip = (@("$($s.Text)") + @($i.Errors) + $warn) -join "`n" }
        })
    $loading = Test-HUJobRunning 'WuLoad'
    Set-HUWuRunDot ($loading -or (Test-HUJobRunning 'WuProgress'))
    $missing = @(Get-HUWuTenants | Where-Object { -not $script:WuRaw[$_] }).Count
    $c['lblWuState'].Text = $(if (-not @(Get-HUWuTenants).Count) { 'Oben Tenants anhaken.' } elseif ($loading -or $missing) { "Lese ... ($missing Tenant(s) offen)" } else {
            $t = @($script:WuRaw.Values | ForEach-Object { $_.Time } | Sort-Object)[0]; "Stand $(if ($t) { $t.ToString('HH:mm') }) - neu laden mit $([char]0x21BB)" })
    $f = "$($c['txtWuFilter'].Text)".Trim()
    $c['pnlWuChecks'].Visibility = $(if ($script:WuView -in 'matrix', 'devices') { 'Visible' } else { 'Collapsed' })
    $c['pnlWuDrvChecks'].Visibility = $(if ($script:WuView -eq 'drivers') { 'Visible' } else { 'Collapsed' })
    $c['pnlWuDrvActions'].Visibility = $c['pnlWuDrvChecks'].Visibility
    foreach ($b in 'btnWuNewRing', 'btnWuNewFeat', 'btnWuNewDrv', 'btnWuNewExp', 'btnWuImport') { $c[$b].Visibility = $(if ($script:WuView -in 'policies', 'matrix') { 'Visible' } else { 'Collapsed' }) }
    $c['btnWuBackup'].Visibility = $(if ($script:WuView -eq 'policies') { 'Visible' } else { 'Collapsed' })
    $c['btnWuProgress'].Visibility = $c['btnWuBackup'].Visibility
    $c['pnlWuNew'].Visibility = $(if ($script:WuView -in 'policies', 'matrix') { 'Visible' } else { 'Collapsed' })
    if (-not "$($c['txtDrvDate'].Text)") { $c['txtDrvDate'].Text = (Get-Date).ToString('dd.MM.yyyy') }
    $rows = @()
    # Frist je Tenant (Tage und woher), fuer die Hinweiszeilen
    $ft = (@($invs | Where-Object { $_.PSObject.Properties['Frist'] -and $_.Frist } | ForEach-Object { "$($names[$_.Tenant]) $($_.Frist.Days) T. ($($_.Frist.Source))" }) -join '; ')
    $fh = "Frist je Tenant (Aufschub + Frist + Nachfrist des laengsten zugewiesenen Update-Rings, ohne Ring 10 Tage)$(if ($ft) { ": $ft" })."
    $c['lblWuHint'].ToolTip = $fh
    switch ($script:WuView) {
        'matrix' {
            $c['lblWuTitle'].Text = "$([char]0xDC)bersicht: Windows-Versionen je Tenant"
            $c['lblWuHint'].Text = "Jedes Ger$([char]0xE4)t hat genau einen Zustand. Was ein Zustand bedeutet, zeigt der Hilfetext an den Kacheln. Die Haken gelten f$([char]0xFC)r Kacheln und Balken. Klick auf eine Version zeigt ihre Ger$([char]0xE4)te. Die Zahlen als Tabelle: Export."
            # Uebersicht mit denselben Vorfiltern wie die Geraeteliste
            $fi = @(foreach ($i in $invs) { [pscustomobject]@{ Tenant = $i.Tenant; Catalog = $i.Catalog; Devices = @(@($i.Devices) | Where-Object { Test-HUWuDeviceFilter $_ }); Policies = $i.Policies; Errors = $i.Errors; Frist = $(if ($i.PSObject.Properties['Frist']) { $i.Frist }) } })
            $rows = @(Get-HUWuMatrix $fi $names)
        }
        'policies' {
            $c['lblWuTitle'].Text = 'Update-Ringe und Profile'
            $c['lblWuHint'].Text = 'Gleiche Ringe/Profile aller angehakten Tenants in einer Zeile (wie Wartung > In Intune). Eintrag markieren: unten Zuweisungen und Einstellungen. Neu anlegen, Sichern und Importieren: Knoepfe oben.'
            $script:WuGroups = @{}
            # Fortschritt aus den Summenberichten (nur fuer Tenants, fuer die er geladen ist); die Spalte gibt es erst danach
            $prog = [bool]@($invs | Where-Object { $script:WuProgress.ContainsKey("$($_.Tenant)") }).Count
            foreach ($i in $invs) {
                $sm = $null; if ($script:WuProgress.ContainsKey("$($i.Tenant)")) { $sm = $script:WuProgress["$($i.Tenant)"].Sums }
                Set-HUWuProgress @($i.Policies) $sm @($i.Devices) $i.Catalog
            }
            if ($prog) {
                $pt = @($invs | ForEach-Object { if ($script:WuProgress.ContainsKey("$($_.Tenant)")) { $script:WuProgress["$($_.Tenant)"].Time } } | Sort-Object)[0]
                $c['lblWuHint'].Text += " Fortschritt: Stand $(if ($pt) { $pt.ToString('HH:mm') }) aus den Intune-Berichten (hinken nach). 'keine Daten' heisst nicht 0 - z. B. ohne Zuweisung oder ohne Windows-Diagnosedaten."
            }
            $rows = @(foreach ($g in @(Get-HUWuPolicyGroups $invs $names)) {
                    $script:WuGroups[$g.Key] = $g
                    $o = [ordered]@{ Art = $g.Art; Name = $g.Name; Tenants = $g.Tenants; Einstellung = $g.Einstellung; Pause = $g.Pause; Zuweisung = $g.Zuweisung }
                    if ($prog) { $o['Fortschritt'] = "$($g.Fortschritt)" }
                    $o['Hinweis'] = $g.Hinweis; $o['Key'] = $g.Key
                    [pscustomobject]$o
                })
        }
        'progress' {
            $c['lblWuTitle'].Text = "Offene Ger$([char]0xE4)te: $($script:WuProgTitle)"
            $c['lblWuHint'].Text = "Laut Intune-Bericht noch offene Geraete dieses Feature-Updates. Der Bericht hinkt nach: Geraete, die das Ziel schon haben, stehen teils noch als offen darin. 'Version jetzt' und 'Letzter Sync' kommen aus der Geraeteliste und zeigen den echten Stand, 'Stand vom' ist die letzte Meldung im Bericht. Links eine Ansicht waehlen fuehrt zurueck."
            $rows = @($script:WuProgRows)
        }
        'devices' {
            $ueb = Get-HUWuStateName 'ueberfaellig'   # Ueberfaellige zuerst
            $dt = $(if ($script:WuDevTenant -and $names.ContainsKey($script:WuDevTenant)) { "$($names[$script:WuDevTenant])" } else { "$($script:WuDevTenant)" })
            $c['lblWuTitle'].Text = "Ger$([char]0xE4)te$(if ($script:WuDevFilter) { ": $($script:WuDevFilter)$(if ($dt) { " ($dt)" })" })"
            $c['lblWuHint'].Text = "Patchstand = Zustand des Ger$([char]0xE4)ts, die Bedeutung zeigt der Hilfetext an der Zeile. Frist = bis wann das fehlende Update installiert sein muss bzw. seit wie vielen Tagen die Frist um ist. Fehlende Updates: -1 = unbekannt. $(if ($script:WuDevFilter) { "Nur die Ger$([char]0xE4)te der gew$([char]0xE4)hlten Zeile - links auf 'Ger$([char]0xE4)te' klicken zeigt wieder alle." })"
            $rows = @($invs | ForEach-Object { @($_.Devices) } | Where-Object { (-not $script:WuDevFilter -or $_.Version -eq $script:WuDevFilter) -and (-not $script:WuDevTenant -or "$($_.Tenant)" -eq $script:WuDevTenant) -and (Test-HUWuDeviceFilter $_) } |
                    ForEach-Object { [pscustomobject][ordered]@{ Tenant = $names[$_.Tenant]; Geraet = $_.Geraet; Benutzer = $_.Benutzer; Version = $_.Version; Build = $_.Build; Patchstand = (Get-HUWuStateName (Get-HUWuStateOf $_)); Frist = (Get-HUWuDueText $_); 'Fehlende Updates' = $(if ($null -ne $_.Fehlend) { [int]$_.Fehlend } else { -1 }); 'Letzter Sync' = $_.LetzterSync; Beitritt = $(if ($_.PSObject.Properties['Beitritt']) { $_.Beitritt } else { '' }); Besitz = $_.Besitz; Modell = $_.Modell } } |
                    Sort-Object @{ e = { if ($_.Patchstand -eq $ueb) { 0 } else { 1 } } }, @{ e = { $_.'Fehlende Updates' }; Descending = $true }, Tenant, Geraet)
        }
    }
    if ($script:WuView -eq 'drivers') {
        $c['lblWuTitle'].Text = 'Treiber-Updates'
        $c['lblWuHint'].Text = 'Anstehende Treiber aller Treiber-Richtlinien; gleicher Treiber in mehreren Tenants = eine Zeile, je Tenant betroffene Geraete (Status). Doppelklick zeigt die Einzelheiten je Richtlinie.'
        $rows = @(Get-HUWuDriverMatrix $invs $names { param($d) Test-HUWuDriverFilter $d })
        if (-not $rows.Count) {
            $np = @($invs | ForEach-Object { @($_.Policies) } | Where-Object { $_.Art -eq 'Treiber-Update' }).Count
            $c['lblWuHint'].Text = $(if (-not $np) { 'In den angehakten Tenants gibt es keine Treiber-Richtlinie (Intune: Geraete > Windows-Updates > Treiber-Updates).' } else { "Keine Treiber mit diesem Filter. $np Treiber-Richtlinie(n) vorhanden - Hinweise dazu unter 'Ringe und Profile'." })
        }
    }
    # 074 B27: Text suchen statt Platzhalter ([ wuerde sonst einen Fehler werfen), versteckte Spalten auslassen
    if ($f) { $rows = @($rows | Where-Object { $o = $_; @($o.PSObject.Properties | Where-Object { $_.Name -notin 'Key', 'TenantKey', 'Id', 'AsgList', 'Raw', 'Items', 'ProfilId' -and "$($_.Value)".IndexOf($f, [StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count }) }
    $script:WuRows = $rows
    # Kopf und Kacheln mit denselben Haken wie Balken und Geraeteliste, damit sich die Zahlen nicht widersprechen
    $hi = @(foreach ($i in $invs) { [pscustomobject]@{ Tenant = $i.Tenant; Catalog = $i.Catalog; Devices = @(@($i.Devices) | Where-Object { Test-HUWuDeviceFilter $_ }); Frist = $(if ($i.PSObject.Properties['Frist']) { $i.Frist }) } })
    Update-HUWuHead $hi $names $rows
    # DataTable statt PowerShell-Objekte: WPF kann dann per Klick auf den Spaltenkopf sortieren (Zahlen als Zahlen)
    $c['gridWu'].ItemsSource = (ConvertTo-HUWuDataTable $rows).DefaultView
    # Nach dem Umbenennen: der alte Name ist weg, der neue da -> Markierung zieht mit (scheitert es, bleibt sie beim alten)
    $sp = $script:WuSelPending
    if ($sp -and $script:WuView -eq 'policies' -and -not $f -and $script:WuGroups.ContainsKey("$($sp.New)") -and -not $script:WuGroups.ContainsKey("$($sp.Old)")) {
        if ($script:WuSelKey -eq "$($sp.Old)") { $script:WuSelKey = "$($sp.New)" }
        $script:WuSelPending = $null
    }
    # markierten Eintrag nach dem Neuaufbau wieder markieren (Ringe und Profile)
    if ($script:WuView -eq 'policies' -and $script:WuSelKey) {
        foreach ($rv in @($c['gridWu'].ItemsSource)) { if ("$($rv['Key'])" -eq $script:WuSelKey) { $c['gridWu'].SelectedItem = $rv; break } }
    }
    Show-HUWuDetail
}

# gruener pulsierender Punkt neben dem Titel, solange gelesen wird
function Set-HUWuRunDot([bool]$On) {
    $d = $script:Controls['dotWuRun']
    if (-not $d) { return }
    if ($On) {
        if ($d.Visibility -eq 'Visible') { return }
        $an = New-Object System.Windows.Media.Animation.DoubleAnimation
        $an.From = 1.0; $an.To = 0.2; $an.Duration = [System.Windows.Duration]::new([TimeSpan]::FromMilliseconds(700))
        $an.AutoReverse = $true; $an.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $d.Visibility = 'Visible'
        $d.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $an)
    } else {
        $d.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $d.Opacity = 1.0; $d.Visibility = 'Collapsed'
    }
}

# Einzelheiten eines Treibers: je Tenant und Richtlinie Status, Geraete, Freigabe ab
function Show-HUWuDriverDetail($Row) {
    $names = Get-HUWuTenantNames
    $list = @(Get-HUWuInventories | ForEach-Object { @($_.Drivers) } | Where-Object { $_.Treiber -eq $Row.Treiber -and $_.Version -eq $Row.Version })
    $txt = "$($Row.Treiber)`nVersion $($Row.Version) - $($Row.Hersteller), $($Row.Klasse), $($Row.Kategorie)$(if ($Row.Datum) { ", vom $($Row.Datum)" })`n`n" +
        (@($list | ForEach-Object { "  $($names[$_.Tenant]) / $($_.Profil): $($_.Status), $($_.Geraete) Geraet(e)$(if ($_.Ab) { ", ab $($_.Ab)" })" }) -join "`n")
    Show-HUMessage $txt -Title 'Treiber' -Icon Info
}

function Export-HUWuTable {
    $rows = @($script:WuRows)
    if (-not $rows.Count) { Show-HUMessage 'Keine Zeilen zum Speichern.' -Icon Info; return }
    $rows = @($rows | Select-Object -Property * -ExcludeProperty Key, TenantKey, AsgList, Raw, Items)   # interne Spalten nicht mitspeichern
    # 074 B33: Werte, die mit = + - @ beginnen, wuerde Excel als Formel ausfuehren - mit ' entschaerfen
    foreach ($r in $rows) { foreach ($pp in @($r.PSObject.Properties)) { if ($pp.Value -is [string] -and $pp.Value -match '^\s*[=+\-@]') { $pp.Value = "'" + $pp.Value } } }
    if (-not (Get-Command Export-Excel -ErrorAction SilentlyContinue) -and (Get-Module -ListAvailable -Name ImportExcel)) { Import-Module ImportExcel -DisableNameChecking }
    $xl = [bool](Get-Command Export-Excel -ErrorAction SilentlyContinue)
    $sheet = @{ matrix = 'Uebersicht'; policies = 'Ringe und Profile'; devices = 'Geraete'; drivers = 'Treiber'; progress = 'Offene Geraete' }[$script:WuView]
    if (-not $sheet) { $sheet = 'WIN-Updates' }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = $(if ($xl) { 'Excel-Tabelle (*.xlsx)|*.xlsx|CSV (Excel, Semikolon)|*.csv' } else { 'CSV (Excel, Semikolon)|*.csv' })
    $dlg.FileName = "WIN-Updates_$($sheet -replace ' ', '-')_$(Get-Date -Format 'yyyy-MM-dd_HHmm')"
    try { $rp = Get-HUReportsPath; if (Test-Path -LiteralPath $rp) { $dlg.InitialDirectory = $rp } } catch { }
    if (-not $dlg.ShowDialog($script:Window)) { return }
    try {
        if ($xl -and $dlg.FileName -like '*.xlsx') {
            if (Test-Path -LiteralPath $dlg.FileName) { Remove-Item -LiteralPath $dlg.FileName -Force }   # Excel-Datei wird sonst angehaengt statt ersetzt
            $rows | Export-Excel -Path $dlg.FileName -WorksheetName $sheet -TableName 'WinUpdates' -TableStyle Medium2 -AutoSize -FreezeTopRow -BoldTopRow
        } else {
            if (-not $xl) { Write-HULogWarn 'Excel-Tabelle braucht das Modul ImportExcel (Install-Module ImportExcel -Scope CurrentUser) - gespeichert als CSV' }
            $rows | Export-Csv -LiteralPath $dlg.FileName -NoTypeInformation -Delimiter ';' -Encoding UTF8
        }
        Write-HULogOK "Tabelle gespeichert: $($dlg.FileName)"
        if (Confirm-HU -Warning "Gespeichert:`n$($dlg.FileName)`n`nJetzt oeffnen?") { Open-HUUrl $dlg.FileName }
    } catch { Show-HUMessage "Speichern fehlgeschlagen: $($_.Exception.Message)" -Icon Error }
}

function Register-HUWinUpdateHandlers {
    $c = $script:Controls
    $c['btnRemModeWu'].Add_Click({ Save-HURemForm; Save-HURemLib; Set-HURemMode 'wu' })
    $c['btnWuLoad'].Add_Click({ Start-HUWuLoad -Force; Update-HUWuView })
    $c['btnWuExport'].Add_Click({ Export-HUWuTable })
    $c['lstWuView'].Add_SelectionChanged({
            $it = $script:Controls['lstWuView'].SelectedItem
            if ($it) { $script:WuView = "$($it.Tag)"; $script:WuDevFilter = ''; $script:WuDevTenant = ''; Update-HUWuView }
        })
    # Klick auf die schon markierte Ansicht loest kein SelectionChanged aus: dann die Einschraenkung auf eine Version aufheben
    $c['lstWuView'].Add_PreviewMouseLeftButtonUp({
            if (-not $script:WuDevFilter) { return }
            $it = $script:Controls['lstWuView'].SelectedItem
            if ($it -and "$($it.Tag)" -eq $script:WuView) { $script:WuDevFilter = ''; $script:WuDevTenant = ''; Update-HUWuView }
        })
    $c['txtWuFilter'].Add_TextChanged({
            $script:Controls['lblWuFilterHint'].Visibility = $(if ($script:Controls['txtWuFilter'].Text) { 'Collapsed' } else { 'Visible' })
            Update-HUWuView
        })
    foreach ($n in 'chkWuOld', 'chkWuGrace', 'chkWuCurrent', 'chkWuNoSync', 'chkWuUnknown', 'chkWuCompany', 'chkWuWin10', 'chkDrvReview', 'chkDrvApproved', 'chkDrvSuspended', 'chkDrvDeclined', 'chkDrvRecommended', 'chkDrvApplicable', 'chkDrvRecent') {
        $c[$n].Add_Click({ Update-HUWuView })
    }
    $c['gridWu'].Add_AutoGeneratingColumn({
            param($s, $e)
            if ("$($e.PropertyName)" -in 'Key', 'TenantKey') { $e.Cancel = $true; return }
            # Ueberschrift = Originalname (074 B8: interne Spaltennamen c0, c1 ... bei Sonderzeichen)
            try { $dv = $s.ItemsSource; if ($dv -is [System.Data.DataView] -and $dv.Table.Columns.Contains("$($e.PropertyName)")) { $e.Column.Header = $dv.Table.Columns["$($e.PropertyName)"].Caption } } catch { }
            # Uebersicht: Spaltenkopf eines Zustands bekommt dessen Bedeutung als Hilfetext (Stil des Themes bleibt die Grundlage)
            try {
                if ($script:WuView -eq 'matrix') {
                    foreach ($st in @(Get-HUWuStates)) {
                        if (-not [string]::Equals("$($st.Name)", "$($e.Column.Header)", [StringComparison]::Ordinal)) { continue }
                        $hs = $(if ($s.ColumnHeaderStyle) { New-Object System.Windows.Style ([System.Windows.Controls.Primitives.DataGridColumnHeader]), $s.ColumnHeaderStyle } else { New-Object System.Windows.Style ([System.Windows.Controls.Primitives.DataGridColumnHeader]) })
                        $hs.Setters.Add((New-Object System.Windows.Setter ([System.Windows.FrameworkElement]::ToolTipProperty), "$($st.Tip)"))
                        $e.Column.HeaderStyle = $hs
                        break
                    }
                }
            } catch { }
        })
    $c['gridWu'].Add_SelectionChanged({
            if ($script:WuView -ne 'policies') { return }
            $k = Get-HUWuCell $script:Controls['gridWu'].SelectedItem 'Key'
            if ($k -and $k -ne $script:WuSelKey) { $script:WuSelKey = $k; Show-HUWuDetail }
        })
    $c['btnWuGroupPick'].Add_Click({
            $n = Show-HUGroupPicker -TenantKeys @(Get-HUWuTenants) -Current $script:Controls['txtWuGroup'].Text.Trim() -Title 'Gruppe waehlen'
            if ($n) { $script:Controls['txtWuGroup'].Text = "$n" }
        })
    $c['btnWuAssignAdd'].Add_Click({ Start-HUWuAssign 'add' })
    $c['btnWuAssignRemove'].Add_Click({ Start-HUWuAssign 'remove' })
    $c['btnWuSave'].Add_Click({ Start-HUWuSave })
    $c['btnWuPauseQ'].Add_Click({ Start-HUWuPause 'quality' })
    $c['btnWuPauseF'].Add_Click({ Start-HUWuPause 'feature' })
    $c['btnWuResume'].Add_Click({ Start-HUWuPause 'resume' })
    $c['btnWuProgress'].Add_Click({ Start-HUWuProgress })
    $c['btnWuDevices'].Add_Click({ Start-HUWuProgressDevices })
    $c['btnWuRename'].Add_Click({ Start-HUWuRename })
    $c['btnWuRestore'].Add_Click({ Start-HUWuRestore })
    $c['btnWuDelete'].Add_Click({ Start-HUWuDelete })
    $c['btnWuNewFeat'].Add_Click({ Start-HUWuNew 'feature' })
    $c['btnWuNewExp'].Add_Click({ Start-HUWuNew 'expedite' })
    $c['btnWuNewRing'].Add_Click({ Start-HUWuNew 'ring' })
    $c['btnWuNewDrv'].Add_Click({ Start-HUWuNew 'driver' })
    $c['btnWuHelp'].Add_Click({ Show-HURecipeWindow 'winupdates' })
    # Aktionen fuer "So geht's" (Docs\SoGehts.json)
    Register-HURecipeAction 'wu.newRing' { Start-HUWuNew 'ring' }
    Register-HURecipeAction 'wu.newFeature' { Start-HUWuNew 'feature' }
    Register-HURecipeAction 'wu.newDriver' { Start-HUWuNew 'driver' }
    Register-HURecipeAction 'wu.newExpedite' { Start-HUWuNew 'expedite' }
    Register-HURecipeAction 'wu.backup' { Select-HUWuView 'policies'; Save-HUWuBackupFile }
    Register-HURecipeAction 'wu.import' { $script:Controls['btnWuImport'].RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
    Register-HURecipeAction 'wu.viewMatrix' { Select-HUWuView 'matrix' }
    Register-HURecipeAction 'wu.viewPolicies' { Select-HUWuView 'policies' }
    Register-HURecipeAction 'wu.viewDevices' { Select-HUWuView 'devices' }
    Register-HURecipeAction 'wu.viewDrivers' { Select-HUWuView 'drivers' }
    $c['btnWuBackup'].Add_Click({ try { Save-HUWuBackupFile } catch { Show-HUMessage "Sichern fehlgeschlagen: $($_.Exception.Message)" -Icon Error } })   # Fehler sonst unsichtbar
    $c['btnWuImport'].Add_Click({
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Filter = 'WIN-Updates-Sicherung (*.json)|*.json'
            try { $dlg.InitialDirectory = (Get-HUWuTemplateDir) } catch { }
            if ($dlg.ShowDialog($script:Window)) { try { Start-HUWuImport $dlg.FileName } catch { Show-HUMessage "Importieren fehlgeschlagen: $($_.Exception.Message)" -Icon Error } }
        })
    $c['gridWu'].Add_DragOver({ param($s, $e) $e.Effects = $(if ($e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) { 'Copy' } else { 'None' }); $e.Handled = $true })
    $c['gridWu'].Add_Drop({
            param($s, $e)
            $f = @(@($e.Data.GetData([System.Windows.DataFormats]::FileDrop)) | Where-Object { "$_" -like '*.json' })
            if ($f.Count) { try { Start-HUWuImport "$($f[0])" } catch { Show-HUMessage "Importieren fehlgeschlagen: $($_.Exception.Message)" -Icon Error } } else { Show-HUMessage 'Bitte eine WIN-Updates-Sicherung (.json) hineinziehen.' -Icon Info }
        })
    $c['btnDrvApprove'].Add_Click({ Start-HUWuDriverAct 'approve' })
    $c['btnDrvSuspend'].Add_Click({ Start-HUWuDriverAct 'suspend' })
    $c['btnDrvDecline'].Add_Click({ Start-HUWuDriverAct 'decline' })
    $c['gridWu'].Add_MouseDoubleClick({
            $it = $script:Controls['gridWu'].SelectedItem
            $ver = Get-HUWuCell $it 'Version'
            if ($script:WuView -eq 'matrix' -and $ver) {
                # links "Geraete" markieren (sonst bliebe "Uebersicht" markiert und ein Klick darauf taete nichts);
                # das Markieren leert die Einschraenkung, deshalb wird sie danach gesetzt
                $tk0 = "$(Get-HUWuCell $it 'TenantKey')"   # vor dem Wechsel lesen: danach ist die Zeile weg
                $script:WuView = 'devices'; Select-HUWuView 'devices'
                $script:WuDevFilter = $ver; $script:WuDevTenant = $tk0
                Update-HUWuView
            }
            elseif ($script:WuView -eq 'drivers' -and (Get-HUWuCell $it 'Treiber')) {
                Show-HUWuDriverDetail ([pscustomobject]@{ Treiber = (Get-HUWuCell $it 'Treiber'); Version = $ver; Hersteller = (Get-HUWuCell $it 'Hersteller'); Klasse = (Get-HUWuCell $it 'Klasse'); Kategorie = (Get-HUWuCell $it 'Kategorie'); Datum = (Get-HUWuCell $it 'Datum') })
            }
        })
    $c['gridWu'].Add_LoadingRow({
            param($s, $e)
            $o = $e.Row.Item
            $col = '#E0E0E0'
            $ps = Get-HUWuCell $o 'Patchstand'; $hi = Get-HUWuCell $o 'Hinweis'; $tr = Get-HUWuCell $o 'Treiber'
            $sup = Get-HUWuCell $o 'Support'
            $tip = $null   # Zeilen werden wiederverwendet: Hilfetext immer neu setzen
            if ($null -ne $sup) {
                # Uebersicht: Version ohne Support rot, Zeile mit ueberfaelligen Geraeten orange, sonst neutral
                $u = 0; [void][int]::TryParse("$(Get-HUWuCell $o (Get-HUWuStateName 'ueberfaellig'))", [ref]$u)
                $col = $(if ("$sup" -like 'abgelaufen*') { '#EF9A9A' } elseif ($u -gt 0) { '#FFCC80' } else { '#E0E0E0' })
            }
            elseif ($null -ne (Get-HUWuCell $o 'Zustand')) { $zs = "$(Get-HUWuCell $o 'Zustand')"; $col = $(if ($zs -eq 'Fehler') { '#EF9A9A' } elseif ($zs -eq 'abgebrochen' -or "$(Get-HUWuCell $o 'Alarm')") { '#FFCC80' } else { '#E0E0E0' }) }
            elseif ($null -ne $ps) {
                # Geraeteliste: Farbe und Hilfetext des Zustands kommen aus dem Kern (Get-HUWuStates)
                foreach ($st in @(Get-HUWuStates)) { if ([string]::Equals("$($st.Name)", "$ps", [StringComparison]::Ordinal)) { $col = "$($st.Color)"; $tip = "$($st.Name): $($st.Tip)"; break } }
            }
            elseif ($hi) { $col = '#FFCC80' }
            elseif ($tr -and "$(Get-HUWuCell $o 'Status')" -match 'pruefen') { $col = '#FFCC80' }
            $e.Row.Foreground = Get-HUBrush $col 'Fg'
            $e.Row.ToolTip = $tip
        })
    # Haken je Zustand: Beschriftung und Hilfetext aus dem Kern, damit sie ueberall gleich heissen
    foreach ($st in @(Get-HUWuStates)) {
        $n = $script:HUWuStateChecks["$($st.Key)"]
        if ($n -and $c[$n]) { $c[$n].Content = "$($st.Name)"; $c[$n].ToolTip = "$($st.Tip)" }
    }
}

# ============================================================================
# Schritt 2: Zuweisen und Einstellungen (Ablauf wie Wartung > In Intune), Neu, Treiber
# ============================================================================

# 2.6.38: Detailbereich mit Trenner zeigen oder ausblenden. Ausgeblendet reicht die Tabelle ueber alle drei Zeilen,
# die Zeilenhoehen (gemerkt vom Kern, Register-HUSplitterState) bleiben dabei unveraendert.
function Set-HUWuDetailShown([bool]$Shown) {
    $c = $script:Controls
    $span = $(if ($Shown) { 1 } else { 3 })
    foreach ($n in 'gridWu', 'svWuOver') { if ($c[$n]) { [System.Windows.Controls.Grid]::SetRowSpan($c[$n], $span) } }
    $vis = $(if ($Shown) { 'Visible' } else { 'Collapsed' })
    $c['pnlWuDetail'].Visibility = $vis
    if ($c['splWuDetail']) { $c['splWuDetail'].Visibility = $vis }
    if ($c['rowWuDetail']) { $c['rowWuDetail'].MinHeight = $(if ($Shown) { 90.0 } else { 0.0 }) }
}

# Bereich unten: Zuweisungen (ueber Tenants nach Ziel zusammengefasst) und Einstellungen je Art
function Show-HUWuDetail {
    $c = $script:Controls
    $g = $null
    if ($script:WuView -eq 'policies' -and $script:WuSelKey -and $script:WuGroups.ContainsKey($script:WuSelKey)) { $g = $script:WuGroups[$script:WuSelKey] }
    if (-not $g) { Set-HUWuDetailShown $false; return }
    Set-HUWuDetailShown $true
    $names = Get-HUWuTenantNames
    $c['txtWuDetTitle'].Text = "$($g.Art): $($g.Name)"
    $c['txtWuDetInfo'].Text = "in $(@($g.Items).Count) Tenant(s): $($g.Tenants). Aenderungen gelten fuer alle genannten Tenants."
    # 074 B6: verschiedene Werte je Tenant - angezeigt wird der erste; gesendet wird je Tenant nur, was sich dort aendert
    $c['txtWuDetInfo'].Foreground = Get-HUBrush '#AAAAAA' 'Fg'
    if ("$($g.Einstellung)" -like 'je Tenant verschieden*') {
        $c['txtWuDetInfo'].Text += " ACHTUNG: Die Tenants haben unterschiedliche Werte - angezeigt sind die von $((Get-HUWuTenantNames)[@($g.Items)[0].Tenant]). Geschrieben werden nur Felder, die du aenderst. Ein Tenant, der den Wert schon hat, bleibt unveraendert."
        $c['txtWuDetInfo'].Foreground = Get-HUBrush '#FFB74D' 'Fg'
    }
    # Zuweisungen nach Ziel-Text zusammenfassen; je Tenant der eigene Schluessel (Gruppen-IDs sind je Tenant verschieden)
    $m = [ordered]@{}
    foreach ($it in @($g.Items)) {
        foreach ($a in @($it.AsgList)) {
            $z = "$($a.Ziel)"
            if (-not $m.Contains($z)) { $m[$z] = @{ Ziel = $z; Keys = @{}; T = New-Object System.Collections.Generic.List[string] } }
            $m[$z].Keys[$it.Tenant] = $a.Key
            if (-not $m[$z].T.Contains($names[$it.Tenant])) { $m[$z].T.Add($names[$it.Tenant]) }
        }
    }
    $c['gridWuAssign'].ItemsSource = @(foreach ($v in $m.Values) { [pscustomobject]@{ Ziel = $v.Ziel; Tenants = ($v.T -join ', '); Keys = $v.Keys } })
    # Einstellungen
    $p = $c['pnlWuSet']; $p.Children.Clear(); $script:WuSetCtl = @{}
    $raw = @($g.Items)[0].Raw
    $rv = { param($n) if ($raw -and $raw.PSObject.Properties[$n] -and $null -ne $raw.$n) { "$($raw.$n)" } else { '' } }
    $ring = ($g.Art -eq 'Update-Ring')
    switch ($g.Art) {
        'Update-Ring' {
            Add-HUWuField 'qd' 'Aufschub Qualitaet (Tage)' (& $rv 'qualityUpdatesDeferralPeriodInDays') 40 '0-30: so viele Tage nach Erscheinen wird ein Qualitaetsupdate angeboten'
            Add-HUWuField 'fd' 'Aufschub Feature (Tage)' (& $rv 'featureUpdatesDeferralPeriodInDays') 40 '0-365. 0 lassen, wenn ein Feature-Update-Profil die Version vorgibt (Microsoft-Empfehlung)'
            Add-HUWuField 'dq' 'Frist Qualitaet (Tage)' (& $rv 'deadlineForQualityUpdatesInDays') 40 '0-30: spaetestens so viele Tage nach dem Angebot wird installiert (leer = keine Frist)'
            Add-HUWuField 'df' 'Frist Feature (Tage)' (& $rv 'deadlineForFeatureUpdatesInDays') 40 '0-30 (leer = keine Frist)'
            Add-HUWuField 'gp' 'Kulanz (Tage)' (& $rv 'deadlineGracePeriodInDays') 40 '0-7: so lange nach der Frist darf der Nutzer den Neustart noch verschieben'
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Content = 'Neustart-Pruefung ueberspringen (nur fuer Ladewagen)'; $cb.Style = $script:Window.FindResource('DarkCheckBox')
            $cb.IsChecked = ((& $rv 'skipChecksBeforeRestart') -eq 'True'); $cb.Margin = [System.Windows.Thickness]::new(0, 6, 12, 4)
            $cb.ToolTip = 'An = Neustart auch bei Akku unter 40 %, Praesentation usw. Fuer 1:1-Notebooks aus lassen.'
            $script:WuSetCtl['skip'] = $cb; [void]$p.Children.Add($cb)
            # Aktive Zeit nur, wenn der Ring "aktive Stunden" nutzt (ein Ring mit festem Installationstermin hat keine)
            $is = $null; if ($raw -and $raw.PSObject.Properties['installationSchedule']) { $is = $raw.installationSchedule }
            if ($is -and $is.PSObject.Properties['activeHoursStart']) {
                Add-HUWuField 'ahs' 'Aktive Zeit von' (ConvertTo-HUWuTimeText "$($is.activeHoursStart)") 50 'HH:mm - in dieser Zeit kein automatischer Neustart. Windows rechnet in vollen Stunden, hoechstens 18 Stunden.'
                Add-HUWuField 'ahe' 'bis' (ConvertTo-HUWuTimeText "$($is.activeHoursEnd)") 50 'HH:mm'
            }
            foreach ($x in @(
                    @{ Key = 'up'; Text = 'Benutzer duerfen Updates pausieren'; On = ((& $rv 'userPauseAccess') -eq 'enabled'); Tip = 'An = der Nutzer kann Updates in den Einstellungen selbst pausieren (bis 35 Tage)' }
                    @{ Key = 'w11'; Text = 'Windows 10 auf Windows 11 heben (wenn geeignet)'; On = ((& $rv 'allowWindows11Upgrade') -eq 'True'); Tip = 'Aus = Windows 10 bleibt Windows 10, bis ein Feature-Update-Profil etwas anderes vorgibt' })) {
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.Content = $x.Text; $cb.Style = $script:Window.FindResource('DarkCheckBox'); $cb.IsChecked = [bool]$x.On
                $cb.Margin = [System.Windows.Thickness]::new(0, 6, 12, 4); $cb.ToolTip = $x.Tip
                $script:WuSetCtl[$x.Key] = $cb; [void]$p.Children.Add($cb)
            }
        }
        'Feature-Update' {
            $vers = @(@($script:WuChoices.Features | ForEach-Object { $_.Version }) + @(& $rv 'featureUpdateVersion') | Where-Object { $_ } | Select-Object -Unique)
            Add-HUWuCombo 'ver' 'Zielversion' $vers (& $rv 'featureUpdateVersion') 230
            $ro = $null; if ($raw -and $raw.PSObject.Properties['rolloutSettings']) { $ro = $raw.rolloutSettings }
            $s1 = $null; $s2 = $null; $iv = ''
            if ($ro) { $s1 = Get-HUWuDateLocal $ro.offerStartDateTimeInUTC; $s2 = Get-HUWuDateLocal $ro.offerEndDateTimeInUTC; $iv = "$($ro.offerIntervalInDays)" }
            Add-HUWuCombo 'mode' 'Verfuegbar' @('sofort', 'ab Datum', 'gestaffelt') $(if ($s1 -and $s2) { 'gestaffelt' } elseif ($s1) { 'ab Datum' } else { 'sofort' }) 110
            Add-HUWuField 'start' 'ab' $(if ($s1) { $s1.ToString('dd.MM.yyyy') } else { '' }) 80 'TT.MM.JJJJ (gestaffelt: mindestens 2 Tage in der Zukunft)'
            Add-HUWuField 'end' 'bis' $(if ($s2) { $s2.ToString('dd.MM.yyyy') } else { '' }) 80 'TT.MM.JJJJ - letzte Gruppe'
            Add-HUWuField 'int' 'Abstand (Tage)' $iv 40 'Tage zwischen den Gruppen. Jede Gruppe hat mindestens 100 Geraete - bei weniger Geraeten gibt es nur eine Gruppe (Microsoft)'
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Content = 'Nicht geeignete Windows-10-Geraete auf das neueste Windows 10 bringen'; $cb.Style = $script:Window.FindResource('DarkCheckBox')
            $cb.IsChecked = ((& $rv 'installLatestWindows10OnWindows11IneligibleDevice') -eq 'True'); $cb.Margin = [System.Windows.Thickness]::new(0, 6, 12, 4)
            $cb.ToolTip = 'Gilt nur bei einer Windows-11-Zielversion: Geraete, die Windows 11 nicht koennen, bekommen dann das neueste Windows 10 statt nichts'
            $script:WuSetCtl['w10'] = $cb; [void]$p.Children.Add($cb)
        }
        'Treiber-Update' {
            Add-HUWuCombo 'appr' 'Freigabe' @('manuell', 'automatisch') $(if ((& $rv 'approvalType') -eq 'automatic') { 'automatisch' } else { 'manuell' }) 120
            # 074 B11: Freigabeart ist nach dem Anlegen fest (Microsoft) - nur anzeigen
            $script:WuSetCtl['appr'].IsEnabled = $false; $script:WuSetCtl['appr'].ToolTip = 'Laesst sich nach dem Anlegen nicht aendern - dafuer eine neue Treiber-Richtlinie anlegen'
            Add-HUWuField 'defer' 'Aufschub (Tage, nur automatisch)' (& $rv 'deploymentDeferralInDays') 40 '0-30'
        }
        default {
            $t = New-Object System.Windows.Controls.TextBlock
            $t.Text = $(if ($g.Art -eq 'Expedite') { 'Expedite hat nur das Update und den Neustart - nach dem Ausrollen wieder entfernen (Microsoft-Empfehlung).' } else { 'Diese Art wird hier nur angezeigt.' })
            $t.Foreground = Get-HUBrush '#AAAAAA' 'Fg'; $t.TextWrapping = 'Wrap'
            [void]$p.Children.Add($t)
        }
    }
    $c['btnWuSave'].Visibility = $(if ($g.Art -in 'Update-Ring', 'Feature-Update', 'Treiber-Update') { 'Visible' } else { 'Collapsed' })
    foreach ($b in 'btnWuPauseQ', 'btnWuPauseF', 'btnWuResume') { $c[$b].Visibility = $(if ($ring) { 'Visible' } else { 'Collapsed' }) }
    $c['btnWuDevices'].Visibility = $(if ($g.Art -eq 'Feature-Update') { 'Visible' } else { 'Collapsed' })
    $c['btnWuRename'].Visibility = $(if (@(Get-HUWuRenameArts) -contains $g.Art) { 'Visible' } else { 'Collapsed' })
    # Zurueckspielen nur zeigen, wenn es fuer diesen Eintrag eine Sicherung gibt
    $hasBak = $false
    if (@(Get-HUWuRestoreFields $g.Art).Count) { foreach ($it0 in @($g.Items)) { if (@(Get-HUWuBeforeFiles $it0.Tenant $it0.Art $it0.Id -Max 1).Count) { $hasBak = $true; break } } }
    $c['btnWuRestore'].Visibility = $(if ($hasBak) { 'Visible' } else { 'Collapsed' })
    $c['btnWuDelete'].Visibility = $(if ($g.Art -in 'Feature-Update', 'Expedite', 'Treiber-Update', 'Update-Ring') { 'Visible' } else { 'Collapsed' })
    $c['btnWuDelete'].ToolTip = $(if ($g.Art -eq 'Update-Ring') { 'Update-Ring in allen genannten Tenants loeschen (mit Rueckfrage) - nur wenn er nicht zugewiesen ist' } else { 'Profil in allen genannten Tenants loeschen (mit Rueckfrage, Stand wird vorher gesichert)' })
    # Alle Geraete / Alle Benutzer nur bei Ringen (Profile: nur Geraetegruppen)
    foreach ($ci in $c['cmbWuTarget'].Items) { if ("$($ci.Tag)" -in 'allDevices', 'allUsers') { $ci.IsEnabled = $ring } }
    if (-not $ring -and "$($c['cmbWuTarget'].SelectedItem.Tag)" -in 'allDevices', 'allUsers') { $c['cmbWuTarget'].SelectedIndex = 0 }
}

function Get-HUWuDateLocal($v) { if (-not "$v") { return $null }; try { $d = [datetime]::Parse("$v", [Globalization.CultureInfo]::InvariantCulture); if ($d.Year -lt 2000) { return $null }; return $d.ToLocalTime() } catch { return $null } }

function Add-HUWuField([string]$Key, [string]$Label, [string]$Value, [int]$Width = 60, [string]$Tip = '') {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'; $sp.Margin = [System.Windows.Thickness]::new(0, 2, 14, 4)
    $l = New-Object System.Windows.Controls.TextBlock
    $l.Text = $Label; $l.Foreground = Get-HUBrush '#BBBBBB' 'Fg'; $l.FontSize = 11; $l.VerticalAlignment = 'Center'; $l.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $t = New-Object System.Windows.Controls.TextBox
    $t.Style = $script:Window.FindResource('DarkTextBox'); $t.Width = $Width; $t.Text = $Value
    [System.Windows.Automation.AutomationProperties]::SetName($t, $Label)   # 074 B19: Screenreader
    if ($Tip) { $t.ToolTip = $Tip; $l.ToolTip = $Tip }
    [void]$sp.Children.Add($l); [void]$sp.Children.Add($t)
    [void]$script:Controls['pnlWuSet'].Children.Add($sp)
    $script:WuSetCtl[$Key] = $t
}

function Add-HUWuCombo([string]$Key, [string]$Label, [string[]]$Items, [string]$Value, [int]$Width = 160) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'; $sp.Margin = [System.Windows.Thickness]::new(0, 2, 14, 4)
    $l = New-Object System.Windows.Controls.TextBlock
    $l.Text = $Label; $l.Foreground = Get-HUBrush '#BBBBBB' 'Fg'; $l.FontSize = 11; $l.VerticalAlignment = 'Center'; $l.Margin = [System.Windows.Thickness]::new(0, 0, 6, 0)
    $cb = New-Object System.Windows.Controls.ComboBox
    $cb.Style = $script:Window.FindResource('DarkComboBox'); $cb.Width = $Width
    [System.Windows.Automation.AutomationProperties]::SetName($cb, $Label)   # 074 B19: Screenreader
    foreach ($i in @($Items)) { [void]$cb.Items.Add("$i") }
    if ($Value) { $cb.SelectedItem = $Value }
    [void]$sp.Children.Add($l); [void]$sp.Children.Add($cb)
    [void]$script:Controls['pnlWuSet'].Children.Add($sp)
    $script:WuSetCtl[$Key] = $cb
}

function Get-HUWuSelGroup {
    if ($script:WuSelKey -and $script:WuGroups.ContainsKey($script:WuSelKey)) { return $script:WuGroups[$script:WuSelKey] }
    Show-HUMessage 'Bitte oben einen Ring bzw. ein Profil markieren.' -Icon Info
    return $null
}

# 'TT.MM.JJJJ' -> datetime (oder $null)
function ConvertFrom-HUWuDateText([string]$T) {
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact("$T".Trim(), 'dd.MM.yyyy', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { return $d }
    return $null
}

# Auftrag im Hintergrund: Work = @(@{ Tenant; Art; Id; ... }), Op + P = was zu tun ist
function Start-HUWuJob([string]$Op, [object[]]$Work, [hashtable]$P, [string]$What) {
    if (Test-HUJobRunning 'WuAct') { Show-HUMessage 'Es laeuft noch eine Aenderung - bitte warten.' -Icon Info; return }
    Add-HURtbLine $script:Controls['rtbRem'] "=== WIN-Updates: $What ===" '#4FC3F7'
    [void](Start-HUJob -Name 'WuAct' -Output $script:Controls['rtbRem'] -Vars @{ Op = $Op; Work = @($Work); P = $P } -Code {
            $seen = @{}   # Import: schon gelesene Namen je Tenant und Art
            foreach ($x in $Work) {
                $tk = "$($x.Tenant)"
                try {
                    $msg = ''; $lvl = 'OK'
                    switch ($Op) {
                        'assignAdd' {
                            $gid = ''
                            if ("$($P.Kind)" -in 'group', 'exclude') {
                                $grp = Find-HUGroup -TenantKey $tk -Settings $Settings -Name "$($P.Group)"
                                if (-not $grp) { throw "Gruppe '$($P.Group)' gibt es in diesem Tenant nicht" }
                                $gid = "$($grp.id)"
                            }
                            $inf = @{}
                            $n = Set-HUWuAssignment -TenantKey $tk -Settings $Settings -Art $x.Art -Id $x.Id -Add @([pscustomobject]@{ Kind = "$($P.Kind)"; GroupId = $gid }) -Info $inf
                            $tgt = $(switch ("$($P.Kind)") { 'group' { "Gruppe '$($P.Group)'" } 'exclude' { "Ausschluss '$($P.Group)'" } 'allDevices' { 'Alle Geraete' } default { 'Alle Benutzer' } })
                            $msg = $(if (@($inf.Skipped).Count) { "$($x.Name): $tgt ist schon zugewiesen - unveraendert gelassen (ein Filter bleibt erhalten)" } else { "$($x.Name) [$($x.Art), $($x.Id)]: zugewiesen an $tgt ($n Zuweisung(en), vorher: $($inf.Backup))" })
                            if ($inf.Mismatch) { $msg += " - $($inf.Mismatch)"; $lvl = 'WARN' }
                        }
                        'assignRemove' {
                            $inf = @{}
                            $n = Set-HUWuAssignment -TenantKey $tk -Settings $Settings -Art $x.Art -Id $x.Id -RemoveKeys @($x.Keys) -Info $inf
                            $msg = "$($x.Name) [$($x.Art), $($x.Id)]: Zuweisung entfernt ($n bleiben, vorher: $($inf.Backup))"
                            if ($inf.Mismatch) { $msg += " - $($inf.Mismatch)"; $lvl = 'WARN' }
                        }
                        'settings' {
                            $f = Set-HUWuSettings -TenantKey $tk -Settings $Settings -Art $x.Art -Id $x.Id -Changes $P.Changes
                            # 074 B17: was gesetzt werden sollte, steht im Protokoll (gesendet wird je Tenant nur, was dort anders war)
                            $soll = (@($P.Changes.Keys | Sort-Object | ForEach-Object { "$_=$(ConvertTo-Json -InputObject $P.Changes[$_] -Compress -Depth 5)" }) -join ', ')
                            $msg = $(if ($f) { "$($x.Name) [$($x.Art), $($x.Id)]: gespeichert - $soll (vorher: $f)" } else { "$($x.Name) [$($x.Art), $($x.Id)]: schon so eingestellt - unveraendert ($soll)" })
                        }
                        'rename' {
                            $inf = @{}
                            $ra = @{ TenantKey = $tk; Settings = $Settings; Art = $x.Art; Id = $x.Id; NewName = "$($P.NewName)"; Info = $inf }
                            if ($P.ContainsKey('Desc')) { $ra['Description'] = "$($P.Desc)" }
                            $f = Rename-HUWuProfile @ra
                            $was = @($(if ("$($inf.Alt)" -cne "$($inf.Neu)") { "umbenannt in '$($inf.Neu)'" }), $(if ($inf.Beschreibung) { 'Beschreibung geaendert' })) | Where-Object { $_ }
                            $msg = $(if ($f) { "'$($inf.Alt)' [$($x.Art), $($x.Id)]: $($was -join ', ') (vorher: $f)" } else { "'$($inf.Neu)' [$($x.Art), $($x.Id)]: schon so - unveraendert" })
                        }
                        'restore' {
                            $inf = @{}
                            $f = Restore-HUWuProfile -TenantKey $tk -Settings $Settings -Art $x.Art -Id $x.Id -File "$($P.File)" -Fields @($P.Fields) -Expect $P.Expect -Info $inf
                            $msg = $(if ($f) { "$($x.Name) [$($x.Art), $($x.Id)]: zurueckgespielt aus $($P.File) - $(@($inf.Applied) -join '; ') (vorher: $f)" } else { "$($x.Name) [$($x.Art), $($x.Id)]: steht schon so wie in der Sicherung - unveraendert" })
                            if (@($inf.Notes).Count) { $msg += " | ausgelassen: $(@($inf.Notes) -join '; ')" }
                            if ($inf.Mismatch) { $msg += " - $($inf.Mismatch)"; $lvl = 'WARN' }
                        }
                        'pause' { [void](Set-HUWuRingPause -TenantKey $tk -Settings $Settings -Id $x.Id -What $x.What -Action $x.Action); $msg = "$($x.Name) [Update-Ring, $($x.Id)]: $($x.What) $($x.Action)" }
                        'delete' {
                            $inf = @{}
                            $f = Remove-HUWuProfile -TenantKey $tk -Settings $Settings -Art $x.Art -Id $x.Id -Force:([bool]$x.Force) -Info $inf
                            $za = @($inf.Assignments)
                            $msg = "$($x.Name) [$($x.Art), $($x.Id)]: geloescht$(if ($za.Count) { ", hatte $($za.Count) Zuweisung(en): $($za -join ', ')" } else { ', ohne Zuweisung' }) (vorher: $f)"
                        }
                        'newFeature' { $id = New-HUWuFeatureProfile -TenantKey $tk -Settings $Settings -Name $P.Name -Version $P.Version -Rollout $P.Rollout -Win10Fallback ([bool]$P.Win10); $msg = "'$($P.Name)' [Feature-Update, $id] angelegt (ohne Zuweisung): Zielversion $($P.Version)" }
                        'newExpedite' { $id = New-HUWuExpedite -TenantKey $tk -Settings $Settings -Name $P.Name -Release $P.Release -RebootDays $P.Reboot; $msg = "'$($P.Name)' [Expedite, $id] angelegt (ohne Zuweisung): Update $($P.Release), Neustart nach $($P.Reboot) T." }
                        'import' {
                            # 074 B40: kurz vor dem Anlegen frisch nachsehen - die Anzeige kann veraltet oder noch nicht gelesen sein
                            $ck = "$tk|$($x.Art)"
                            if (-not $seen.ContainsKey($ck)) { $seen[$ck] = @(Get-HUWuExistingNames -TenantKey $tk -Settings $Settings -Art $x.Art) }
                            if (@($seen[$ck] | Where-Object { $_ -ieq "$($x.Name)" }).Count) { $msg = "'$($x.Name)' [$($x.Art)] gibt es in diesem Tenant schon - ausgelassen"; $lvl = 'WARN' }
                            else { $id = New-HUWuFromBody -TenantKey $tk -Settings $Settings -Art $x.Art -Body $x.Body; $seen[$ck] = @($seen[$ck]) + @("$($x.Name)"); $msg = "'$($x.Name)' [$($x.Art), $id] angelegt aus Sicherung (ohne Zuweisung)" }
                        }
                        'newRing' { $id = New-HUWuRing -TenantKey $tk -Settings $Settings -Name $P.Name -QualityDeferral $P.qd -QualityDeadline $P.dq -FeatureDeadline $P.df -Grace $P.gp -ActiveStart $P.ahs -ActiveEnd $P.ahe -UserPause ([bool]$P.up) -AllowWin11 ([bool]$P.w11); $msg = "'$($P.Name)' [Update-Ring, $id] angelegt (ohne Zuweisung): Aufschub $($P.qd) T., Fristen $($P.dq)/$($P.df) T., Nachfrist $($P.gp) T., aktive Zeit $($P.ahs)-$($P.ahe)" }
                        'newDriver' { $id = New-HUWuDriverProfile -TenantKey $tk -Settings $Settings -Name $P.Name -Approval $P.appr -DeferDays $P.defer; $msg = "'$($P.Name)' [Treiber-Update, $id] angelegt (ohne Zuweisung): Freigabe $($P.appr)$(if ($P.appr -eq 'automatic') { ", Aufschub $($P.defer) T." })" }
                        'driver' {
                            $r = Invoke-HUWuDriverAction -TenantKey $tk -Settings $Settings -ProfileId $x.Id -Action $P.Action -DriverIds @($x.DriverIds) -Date $P.Date
                            # 074 B12: Teilfehler als WARN, Totalfehler als ERROR, mit den betroffenen Ids
                            $ok = @($r.successfulDriverIds).Count; $fail = @($r.failedDriverIds); $nf = @($r.notFoundDriverIds); $bad = $fail.Count + $nf.Count
                            $msg = "$($x.Name): $ok von $(@($x.DriverIds).Count) Treiber $($P.Action)$(if ($fail.Count) { "; fehlgeschlagen: $($fail -join ', ')" })$(if ($nf.Count) { "; nicht gefunden: $($nf -join ', ')" })"
                            if ($bad) { $lvl = $(if ($ok) { 'WARN' } else { 'ERROR' }) }
                        }
                    }
                    Write-HULog -Message $msg -Level $lvl -Tenant $tk
                    [pscustomobject]@{ Tenant = $tk; Ok = ($lvl -ne 'ERROR'); Warn = ($lvl -eq 'WARN'); Missing = '' }
                } catch {
                    $m = "$($_.Exception.Message)"
                    $miss = ''
                    # 074 B13: Lizenz zuerst - eine Lizenz-Ablehnung kann auch als 403 kommen, dann hilft kein Recht
                    if ($m -match '(?i)licen|lizenz|autopatch') { $m += ' -> Windows-Lizenz mit Autopatch-Berechtigung noetig (z. B. A3/A5); ein fehlendes Recht ist das nicht' }
                    elseif ($m -match '403|Forbidden|Authorization') { $miss = 'DeviceManagementConfiguration.ReadWrite.All'; $m += ' -> Berechtigung DeviceManagementConfiguration.ReadWrite.All erteilen, danach die Aktion erneut ausfuehren' }
                    Write-HULog -Message "$($x.Name)$(if ($x.Art) { " [$($x.Art)$(if ($x.Id) { ", $($x.Id)" })]" }): $m" -Level 'ERROR' -Tenant $tk
                    [pscustomobject]@{ Tenant = $tk; Ok = $false; Warn = $false; Missing = $miss }
                }
            }
        } -OnDone {
            param($Result, $Errors)
            # 074 B16: Schlusszeile - Teilerfolge ueber mehrere Tenants sind sonst leicht zu uebersehen
            $rr = @($Result | Where-Object { $_ -and $_.PSObject.Properties['Ok'] })
            if ($rr.Count) {
                $nm = Get-HUWuTenantNames
                $bad = @($rr | Where-Object { -not $_.Ok } | ForEach-Object { $nm["$($_.Tenant)"] } | Select-Object -Unique)
                $wn = @($rr | Where-Object { $_.Ok -and $_.PSObject.Properties['Warn'] -and $_.Warn } | ForEach-Object { $nm["$($_.Tenant)"] } | Select-Object -Unique)
                $ok = @($rr | Where-Object { $_.Ok }).Count
                $line = "--- Ergebnis: $ok von $($rr.Count) ok$(if ($bad.Count) { "; Fehler in: $($bad -join ', ')" })$(if ($wn.Count) { "; Hinweis in: $($wn -join ', ')" }) ---"
                Add-HURtbLine $script:Controls['rtbRem'] $line $(if ($bad.Count) { '#EF5350' } elseif ($wn.Count) { '#FFB74D' } else { '#81C784' })
            }
            Request-HUMissingRight $Result 'Windows-Updates aendern'
            # Intune braucht einen Moment, bis Aenderungen gelesen werden koennen
            Invoke-HUDelayed 4 { Start-HUWuLoad -Force; Update-HUWuView }
        })
}

function Start-HUWuAssign([string]$Mode) {
    $g = Get-HUWuSelGroup; if (-not $g) { return }
    $c = $script:Controls
    $names = Get-HUWuTenantNames
    if ($Mode -eq 'add') {
        $kind = "$($c['cmbWuTarget'].SelectedItem.Tag)"
        $grp = $c['txtWuGroup'].Text.Trim()
        if ($kind -in 'group', 'exclude' -and -not $grp) { Show-HUMessage 'Bitte einen Gruppennamen eingeben oder mit der Lupe waehlen.' -Icon Info; return }
        if ($g.Art -ne 'Update-Ring' -and $kind -in 'allDevices', 'allUsers') { Show-HUMessage "$($g.Art) laesst sich laut Microsoft nur Geraetegruppen zuweisen." -Icon Info; return }
        $ziel = switch ($kind) { 'group' { "Gruppe '$grp'" } 'exclude' { "Ausschluss '$grp'" } 'allDevices' { 'Alle Geraete' } default { 'Alle Benutzer' } }
        $work = @(foreach ($it in @($g.Items)) { @{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name } })
        if (-not (Confirm-HU -Warning "$($g.Art) '$($g.Name)' zuweisen: $ziel`n`nTenants: $($g.Tenants)`n`nDie Gruppe wird je Tenant ueber den Namen gesucht. Ab dann gilt das Profil fuer deren Geraete.")) { return }
        Start-HUWuJob 'assignAdd' $work @{ Kind = $kind; Group = $grp } "Zuweisen $ziel"
        return
    }
    $sel = @($c['gridWuAssign'].SelectedItems | Where-Object { $_ })
    if (-not $sel.Count) { Show-HUMessage 'Bitte die Zuweisungen markieren, die entfernt werden sollen.' -Icon Info; return }
    $work = @(foreach ($it in @($g.Items)) {
            $keys = @($sel | ForEach-Object { $_.Keys[$it.Tenant] } | Where-Object { $_ })
            if ($keys.Count) { @{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name; Keys = $keys } }
        })
    if (-not $work.Count) { return }
    if (-not (Confirm-HU -Warning "Zuweisungen entfernen von $($g.Art) '$($g.Name)':`n`n$(@($sel | ForEach-Object { "  $($_.Ziel) ($($_.Tenants))" }) -join "`n")`n`nDie Geraete dieser Ziele bekommen das Profil dann nicht mehr.")) { return }
    Start-HUWuJob 'assignRemove' $work @{} 'Zuweisungen entfernen'
}

# Eingaben pruefen: ganze Zahl im Bereich oder leer (= $null)
function Get-HUWuIntField([string]$Key, [int]$Min, [int]$Max, [string]$Label) {
    $t = "$($script:WuSetCtl[$Key].Text)".Trim()
    if (-not $t) { return @{ Ok = $true; Value = $null } }
    $n = 0
    if (-not [int]::TryParse($t, [ref]$n) -or $n -lt $Min -or $n -gt $Max) { Show-HUMessage "$Label`: bitte eine Zahl von $Min bis $Max (oder leer)." -Icon Warning; return @{ Ok = $false } }
    return @{ Ok = $true; Value = $n }
}

function Start-HUWuSave {
    $g = Get-HUWuSelGroup; if (-not $g) { return }
    $ch = @{}; $txt = @()
    switch ($g.Art) {
        'Update-Ring' {
            # 074 B28: Bereiche aus dem Core (Get-HUWuRange), gleich wie im Zusatzmodul
            foreach ($f in @(@('qd', 'qualityUpdatesDeferralPeriodInDays', 'Aufschub Qualitaet'), @('fd', 'featureUpdatesDeferralPeriodInDays', 'Aufschub Feature'),
                    @('dq', 'deadlineForQualityUpdatesInDays', 'Frist Qualitaet'), @('df', 'deadlineForFeatureUpdatesInDays', 'Frist Feature'), @('gp', 'deadlineGracePeriodInDays', 'Kulanz'))) {
                $rg = Get-HUWuRange $f[1]
                $r = Get-HUWuIntField $f[0] $rg[0] $rg[1] $f[2]
                if (-not $r.Ok) { return }
                $ch[$f[1]] = $r.Value; $txt += "  $($f[2]): $(if ($null -eq $r.Value) { 'leer' } else { "$($r.Value) Tage" })"
            }
            # Aufschub darf nicht leer sein (Pflichtfeld im Ring)
            foreach ($k in 'qualityUpdatesDeferralPeriodInDays', 'featureUpdatesDeferralPeriodInDays') { if ($null -eq $ch[$k]) { $ch.Remove($k) } }
            $ch['skipChecksBeforeRestart'] = [bool]$script:WuSetCtl['skip'].IsChecked
            $txt += "  Neustart-Pruefung ueberspringen: $(if ($ch['skipChecksBeforeRestart']) { 'ja' } else { 'nein' })"
            # Die folgenden Felder kommen nur in die Aenderung, wenn sie gegenueber der Anzeige anders sind
            # (ein nicht angefasstes "nicht konfiguriert" bleibt so; die aktive Zeit wird als Text verglichen).
            $shownRing = @($g.Items)[0].Raw
            $sv = { param($n) if ($shownRing -and $shownRing.PSObject.Properties[$n]) { $shownRing.$n } else { $null } }
            if ($script:WuSetCtl.ContainsKey('ahs') -and $script:WuSetCtl.ContainsKey('ahe')) {
                $as = ConvertTo-HUWuTimeText "$($script:WuSetCtl['ahs'].Text)"; $ae = ConvertTo-HUWuTimeText "$($script:WuSetCtl['ahe'].Text)"
                if (-not $as -or -not $ae) { Show-HUMessage 'Aktive Zeit: bitte von und bis als HH:mm eingeben, z. B. 07:00.' -Icon Warning; return }
                if ($as -eq $ae) { Show-HUMessage 'Aktive Zeit: von und bis duerfen nicht gleich sein.' -Icon Warning; return }
                $is0 = & $sv 'installationSchedule'
                if ($as -ne (ConvertTo-HUWuTimeText "$($is0.activeHoursStart)") -or $ae -ne (ConvertTo-HUWuTimeText "$($is0.activeHoursEnd)")) {
                    $ch['installationSchedule'] = (New-HUWuActiveHours $as $ae); $txt += "  Aktive Zeit: $as-$ae"
                    $ah = Get-HUWuActiveHoursHint $as $ae; if ($ah) { $txt += "  ACHTUNG aktive Zeit: $ah" }
                }
            }
            if ($script:WuSetCtl.ContainsKey('up')) {
                $on = [bool]$script:WuSetCtl['up'].IsChecked
                if ($on -ne ("$(& $sv 'userPauseAccess')" -eq 'enabled')) { $ch['userPauseAccess'] = $(if ($on) { 'enabled' } else { 'disabled' }); $txt += "  Benutzer duerfen pausieren: $(if ($on) { 'ja' } else { 'nein' })" }
            }
            if ($script:WuSetCtl.ContainsKey('w11')) {
                $on = [bool]$script:WuSetCtl['w11'].IsChecked
                if ($on -ne ((& $sv 'allowWindows11Upgrade') -eq $true)) { $ch['allowWindows11Upgrade'] = $on; $txt += "  Windows 10 auf Windows 11 heben: $(if ($on) { 'JA' } else { 'nein' })" }
            }
        }
        'Feature-Update' {
            $ver = "$($script:WuSetCtl['ver'].SelectedItem)"
            if (-not $ver) { Show-HUMessage 'Bitte eine Zielversion waehlen.' -Icon Info; return }
            $ch['featureUpdateVersion'] = $ver; $txt += "  Zielversion: $ver"
            $ro = Get-HUWuRolloutInput; if ($ro -eq $false) { return }
            if ($ro) { $ch['rolloutSettings'] = ConvertTo-HUWuRollout $ro; $txt += "  Verfuegbar: $($ro.Mode) ab $($ro.Start.ToString('dd.MM.yyyy'))$(if ($ro.End) { " bis $($ro.End.ToString('dd.MM.yyyy')), alle $($ro.Interval) Tage" })" }
            else { $ch['rolloutSettings'] = @{ '@odata.type' = '#microsoft.graph.windowsUpdateRolloutSettings'; offerStartDateTimeInUTC = $null; offerEndDateTimeInUTC = $null; offerIntervalInDays = $null }; $txt += '  Verfuegbar: sofort' }
            if ($script:WuSetCtl.ContainsKey('w10')) {
                # nur wenn gegenueber der Anzeige geaendert (fehlt der Wert im Tenant, gilt er als aus)
                $shownFeat = @($g.Items)[0].Raw
                $was = [bool]($shownFeat -and $shownFeat.PSObject.Properties['installLatestWindows10OnWindows11IneligibleDevice'] -and $shownFeat.installLatestWindows10OnWindows11IneligibleDevice -eq $true)
                $on = [bool]$script:WuSetCtl['w10'].IsChecked
                if ($on -ne $was) { $ch['installLatestWindows10OnWindows11IneligibleDevice'] = $on; $txt += "  Nicht geeignete Windows-10-Geraete auf das neueste Windows 10: $(if ($on) { 'ja' } else { 'nein' })" }
            }
        }
        'Treiber-Update' {
            # Freigabeart nicht senden (074 B11) - nur der Aufschub ist aenderbar, und der nur bei automatischer Freigabe
            $auto = ("$($script:WuSetCtl['appr'].SelectedItem)" -eq 'automatisch')
            if (-not $auto) { Show-HUMessage 'Bei manueller Freigabe gibt es hier nichts zu speichern - Treiber unter "Treiber" einzeln freigeben.' -Icon Info; return }
            $rg = Get-HUWuRange 'deploymentDeferralInDays'
            if ($auto) { $r = Get-HUWuIntField 'defer' $rg[0] $rg[1] 'Aufschub'; if (-not $r.Ok) { return }; if ($null -ne $r.Value) { $ch['deploymentDeferralInDays'] = $r.Value; $txt += "  Aufschub: $($r.Value) Tage" } }
        }
        default { return }
    }
    # 075: nur Felder senden, die gegenueber der Anzeige (Werte des ersten Tenants) geaendert wurden -
    # sonst wuerden nicht angefasste Felder in den anderen Tenants auf die Werte des ersten gezogen
    $shown = @($g.Items)[0].Raw
    if ($shown) {
        foreach ($k in @($ch.Keys)) {
            if (-not $shown.PSObject.Properties[$k]) { if ($null -eq $ch[$k]) { $ch.Remove($k) }; continue }   # leer gelassen und im ersten Tenant nicht gesetzt = nicht angefasst
            $o = ConvertTo-Json -InputObject $shown.$k -Depth 10 -Compress; $n = ConvertTo-Json -InputObject $ch[$k] -Depth 10 -Compress
            if ($o -eq $n -or ($null -eq $shown.$k -and $null -eq $ch[$k])) { $ch.Remove($k) }
        }
        if (-not $ch.Count) { Show-HUMessage 'Nichts geaendert - es gibt nichts zu speichern.' -Icon Info; return }
        $txt = @($txt) + @('', "  Gesendet werden nur die geaenderten Felder: $(@($ch.Keys) -join ', ')")
    }
    $work = @(foreach ($it in @($g.Items)) { @{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name } })
    if (-not (Confirm-HU -Warning "$($g.Art) '$($g.Name)' aendern in: $($g.Tenants)`n`n$($txt -join "`n")`n`nJe Tenant wird nur geaendert, was dort anders ist. Der bisherige Stand wird vorher gesichert (%APPDATA%\HU-MultiTenant\WinUpdates-vorher).")) { return }
    Start-HUWuJob 'settings' $work @{ Changes = $ch } "Speichern $($g.Name)"
}

# Verfuegbarkeit aus den Feldern: $null = sofort, $false = Eingabefehler, sonst @{ Mode; Start; End; Interval }
function Get-HUWuRolloutInput {
    $mode = "$($script:WuSetCtl['mode'].SelectedItem)"
    if ($mode -eq 'sofort' -or -not $mode) { return $null }
    $s = ConvertFrom-HUWuDateText $script:WuSetCtl['start'].Text
    if (-not $s) { Show-HUMessage 'Bitte das Datum "ab" als TT.MM.JJJJ eingeben.' -Icon Warning; return $false }
    if ($mode -eq 'ab Datum') { return @{ Mode = 'date'; Start = $s } }
    $e = ConvertFrom-HUWuDateText $script:WuSetCtl['end'].Text
    $iv = 0; [void][int]::TryParse("$($script:WuSetCtl['int'].Text)".Trim(), [ref]$iv)
    if (-not $e -or $e -le $s -or $iv -lt 1) { Show-HUMessage 'Gestaffelt: "bis" muss nach "ab" liegen, Abstand mindestens 1 Tag.' -Icon Warning; return $false }
    if ($s -lt (Get-Date).Date.AddDays(2)) { Show-HUMessage 'Gestaffelt: Microsoft verlangt als Beginn mindestens 2 Tage in der Zukunft.' -Icon Warning; return $false }
    return @{ Mode = 'gradual'; Start = $s; End = $e; Interval = $iv }
}

function Start-HUWuPause([string]$What) {
    $g = Get-HUWuSelGroup; if (-not $g -or $g.Art -ne 'Update-Ring') { return }
    $work = New-Object System.Collections.Generic.List[object]
    foreach ($it in @($g.Items)) {
        $raw = $it.Raw
        if ($What -eq 'resume') {
            foreach ($w in 'quality', 'feature') { if ($raw.PSObject.Properties["$($w)UpdatesPaused"] -and $raw."$($w)UpdatesPaused") { $work.Add(@{ Tenant = $it.Tenant; Id = $it.Id; Name = $it.Name; What = $w; Action = 'resume' }) } }
        } else {
            $on = ($raw.PSObject.Properties["$($What)UpdatesPaused"] -and $raw."$($What)UpdatesPaused")
            $work.Add(@{ Tenant = $it.Tenant; Id = $it.Id; Name = $it.Name; What = $What; Action = $(if ($on) { 'extend' } else { 'pause' }) })
        }
    }
    if (-not $work.Count) { Show-HUMessage 'Dieser Ring ist in keinem Tenant pausiert.' -Icon Info; return }
    $wt = $(if ($What -eq 'quality') { 'Qualitaetsupdates' } elseif ($What -eq 'feature') { 'Feature-Updates' } else { 'alle Pausen' })
    $txt = $(if ($What -eq 'resume') { "Pausen aufheben ($wt) fuer '$($g.Name)' in: $($g.Tenants)?`n`nDie Geraete holen danach die ausstehenden Updates." }
        else { "$wt fuer '$($g.Name)' pausieren in: $($g.Tenants)?`n`nDie Pause gilt 35 Tage ab jetzt (laeuft schon eine, wird sie auf 35 Tage ab jetzt verlaengert). Danach holen die Geraete die Updates automatisch." })
    if (-not (Confirm-HU -Warning $txt)) { return }
    Start-HUWuJob 'pause' $work.ToArray() @{} "Pause: $wt"
}

# Fortschritt laden: Summenberichte der angehakten, schon gelesenen Tenants (Feature-Update, Treiber-Richtlinie, Expedite).
# Eigener Knopf statt Teil von "Neu laden": je Bericht dauert Intune 6 bis 11 Sekunden.
function Start-HUWuProgress {
    $keys = @(Get-HUWuTenants | Where-Object { $script:WuRaw[$_] })
    if (-not $keys.Count) { Show-HUMessage 'Bitte links Tenants anhaken und warten, bis die Ringe und Profile gelesen sind.' -Icon Info; return }
    if (Test-HUJobRunning 'WuProgress') { Show-HUMessage 'Der Fortschritt wird gerade gelesen - bitte warten.' -Icon Info; return }
    $work = @(foreach ($k in $keys) {
            $arts = @(@($script:WuRaw[$k].Inv.Policies) | ForEach-Object { "$($_.Art)" } | Where-Object { Get-HUWuSummaryReportName $_ } | Select-Object -Unique)
            @{ Tenant = $k; Arts = $arts }
        })
    Set-HUWuRunDot $true
    $script:Controls['lblWuState'].Text = "Lese Fortschritt aus $($work.Count) Tenant(s) ..."
    [void](Start-HUJob -Name 'WuProgress' -Quiet -Output $script:Controls['rtbRem'] -Vars @{ Work = $work } -Code {
            foreach ($x in $Work) {
                $tk = "$($x.Tenant)"; $sums = @{}; $bad = 0
                foreach ($a in @($x.Arts)) {
                    try { $sums["$a"] = @(Get-HUWuReport -TenantKey $tk -Settings $Settings -ReportName (Get-HUWuSummaryReportName "$a")) }
                    catch { $bad++; $sums["$a"] = (Get-HUWuReportErrorText "$($_.Exception.Message)"); Write-HULog -Message "Fortschritt $a`: $($sums["$a"])" -Level 'WARN' -Tenant $tk }
                }
                Write-HULog -Message "Fortschritt gelesen: $(@($x.Arts).Count) Bericht(e)$(if ($bad) { ", $bad nicht lesbar" })" -Level $(if ($bad) { 'WARN' } else { 'INFO' }) -Tenant $tk
                [pscustomobject]@{ ProgTenant = $tk; Sums = $sums }
            }
        } -OnDone {
            param($Result, $Errors)
            foreach ($r in @($Result | Where-Object { $_ -and $_.PSObject.Properties['ProgTenant'] })) { $script:WuProgress["$($r.ProgTenant)"] = @{ Time = Get-Date; Sums = $r.Sums } }
            Update-HUWuView
        })
}

# Offene Geraete des markierten Feature-Updates (Geraetebericht je Tenant) -> eigene Ansicht in der Tabelle
function Start-HUWuProgressDevices {
    $g = Get-HUWuSelGroup; if (-not $g -or $g.Art -ne 'Feature-Update') { return }
    if (Test-HUJobRunning 'WuProgress') { Show-HUMessage 'Der Fortschritt wird gerade gelesen - bitte warten.' -Icon Info; return }
    # die Id kommt in den Filter des Berichts: nur eine GUID wird angenommen
    $work = @(foreach ($it in @($g.Items)) { if ("$($it.Id)" -match '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') { @{ Tenant = $it.Tenant; Id = "$($it.Id)"; Name = "$($it.Name)" } } })
    if (-not $work.Count) { Show-HUMessage 'Dieses Profil hat keine verwendbare Kennung - bitte neu laden.' -Icon Warning; return }
    $script:WuProgPending = @{ Title = "$($g.Name) ($($g.Tenants))" }
    Set-HUWuRunDot $true
    $script:Controls['lblWuState'].Text = "Lese offene Geraete aus $($work.Count) Tenant(s) ..."
    [void](Start-HUJob -Name 'WuProgress' -Quiet -Output $script:Controls['rtbRem'] -Vars @{ Work = $work; Sel = @(Get-HUWuDeviceStateSelect) } -Code {
            foreach ($x in $Work) {
                $tk = "$($x.Tenant)"
                try {
                    $rows = @(Get-HUWuReport -TenantKey $tk -Settings $Settings -ReportName 'FeatureUpdateDeviceState' -Filter "(PolicyId eq '$($x.Id)')" -Select @($Sel))
                    Write-HULog -Message "Offene Geraete von '$($x.Name)': $($rows.Count)" -Level 'INFO' -Tenant $tk
                    [pscustomobject]@{ DevTenant = $tk; Name = "$($x.Name)"; Rows = $rows; Error = '' }
                } catch {
                    $m = Get-HUWuReportErrorText "$($_.Exception.Message)"
                    Write-HULog -Message "Offene Geraete von '$($x.Name)': $m" -Level 'WARN' -Tenant $tk
                    [pscustomobject]@{ DevTenant = $tk; Name = "$($x.Name)"; Rows = @(); Error = $m }
                }
            }
        } -OnDone {
            param($Result, $Errors)
            $names = Get-HUWuTenantNames
            $res = @($Result | Where-Object { $_ -and $_.PSObject.Properties['DevTenant'] })
            $all = New-Object System.Collections.Generic.List[object]
            foreach ($r in $res) {
                $tk = "$($r.DevTenant)"; $byId = @{}
                if ($script:WuRaw[$tk]) { foreach ($d in @($script:WuRaw[$tk].Inv.Devices)) { if ("$($d.Id)") { $byId["$($d.Id)".ToLower()] = $d } } }
                $tn = $(if ($names.ContainsKey($tk)) { "$($names[$tk])" } else { $tk })
                foreach ($x in @($r.Rows)) { $all.Add((ConvertTo-HUWuProgressRow $tn "$($r.Name)" $x $byId)) }
            }
            $title = $(if ($script:WuProgPending) { "$($script:WuProgPending.Title)" } else { '' }); $script:WuProgPending = $null
            $bad = @($res | Where-Object { "$($_.Error)" } | ForEach-Object { "  $(if ($names.ContainsKey("$($_.DevTenant)")) { $names["$($_.DevTenant)"] } else { "$($_.DevTenant)" }): $($_.Error)" })
            if (-not $all.Count) {
                Update-HUWuView
                Show-HUMessage $(if ($bad.Count) { "Der Bericht liess sich nicht lesen:`n`n$($bad -join "`n")" } else { "Der Intune-Bericht nennt fuer '$title' kein offenes Geraet.`n`nEntweder sind alle fertig, das Profil ist nicht zugewiesen, oder es liegen noch keine Daten vor (neues Profil, Windows-Diagnosedaten aus)." }) -Icon $(if ($bad.Count) { 'Warning' } else { 'Info' })
                return
            }
            $script:WuProgRows = @(Get-HUWuProgressSorted $all.ToArray()); $script:WuProgTitle = $title
            $script:WuView = 'progress'
            $script:Controls['lstWuView'].SelectedItem = $null   # keine Ansicht markiert: jeder Klick links fuehrt zurueck
            Update-HUWuView
            if ($bad.Count) { Show-HUMessage "Nicht aus allen Tenants lesbar:`n`n$($bad -join "`n")" -Icon Warning }
        })
}

# Umbenennen: ein Name fuer den markierten Eintrag in allen genannten Tenants. Zuweisungen und Einstellungen bleiben.
function Start-HUWuRename {
    $g = Get-HUWuSelGroup; if (-not $g) { return }
    if (@(Get-HUWuRenameArts) -notcontains $g.Art) { return }
    $names = Get-HUWuTenantNames
    $raw0 = @($g.Items)[0].Raw
    $descAlt = ConvertTo-HUWuDescription "$(if ($raw0 -and $raw0.PSObject.Properties['description']) { $raw0.description })"
    $r = Show-HUWuFormDialog 'Umbenennen' "$($g.Art) umbenennen" "Gilt fuer: $($g.Tenants). Es aendert sich nur der Name - Zuweisungen und Einstellungen bleiben. Tipp: keine Windows-Version in den Namen schreiben, dann stimmt er auch nach der naechsten Zielversion." @(
        @{ Key = 'Name'; Label = 'Neuer Name'; Value = "$($g.Name)"; Width = 320; Tip = 'Hoechstens 120 Zeichen' }
        @{ Key = 'Desc'; Label = 'Beschreibung'; Value = $descAlt; Width = 320; Optional = $true; Tip = 'Freier Text, darf leer bleiben. Angezeigt ist die Beschreibung des ersten Tenants - geaendert wird sie nur, wenn du sie hier aenderst.' })
    if (-not $r) { return }
    $neu = ConvertTo-HUWuName "$($r.Name)"
    if (-not $neu) { Show-HUMessage 'Bitte einen Namen eingeben.' -Icon Info; return }
    $descNeu = ConvertTo-HUWuDescription "$($r.Desc)"
    $descChanged = -not [string]::Equals($descAlt, $descNeu, [StringComparison]::Ordinal)
    # heisst in allen Tenants schon genau so (auch Gross/Klein) und die Beschreibung ist nicht angefasst = nichts zu tun
    $nameChanged = [bool]@(@($g.Items) | Where-Object { -not [string]::Equals("$($_.Name)", $neu, [StringComparison]::Ordinal) }).Count
    if (-not $nameChanged -and -not $descChanged) { Show-HUMessage 'Name und Beschreibung sind unveraendert - es gibt nichts zu tun.' -Icon Info; return }
    # Gibt es den Namen (gleiche Art) schon? Im selben Tenant waeren es zwei gleichnamige Eintraege in einer Zeile - gesperrt.
    $key = "$($g.Art)|$($neu.ToLower())"
    $merge = @()
    if ($key -ne "$($g.Key)" -and $script:WuGroups.ContainsKey($key)) {
        $mine = @(@($g.Items) | ForEach-Object { $_.Tenant })
        $other = @(@($script:WuGroups[$key].Items) | ForEach-Object { $_.Tenant })
        $hit = @($other | Where-Object { $mine -contains $_ } | ForEach-Object { $names[$_] } | Select-Object -Unique)
        if ($hit.Count) { Show-HUMessage "$($g.Art) '$neu' gibt es schon in: $($hit -join ', ').`n`nZwei gleichnamige Eintraege stehen in einer Zeile und lassen sich nicht getrennt bearbeiten. Bitte einen anderen Namen waehlen." -Icon Warning; return }
        $merge = @($other | ForEach-Object { $names[$_] } | Select-Object -Unique)
    }
    $work = @(foreach ($it in @($g.Items)) { @{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name } })
    $txt = "$($g.Art) $(if ($nameChanged) { 'umbenennen' } else { 'aendern' }) in: $($g.Tenants)`n`n$(if ($nameChanged) { "  Bisher: $($g.Name)`n  Neu: $neu`n" })$(if ($descChanged) { "  Beschreibung: $(if ($descNeu) { $descNeu } else { '(leer)' })`n" })`nZuweisungen und Einstellungen bleiben unveraendert. Der bisherige Stand wird vorher gesichert (%APPDATA%\HU-MultiTenant\WinUpdates-vorher)."
    if ($merge.Count) { $txt += "`n`nDiesen Namen gibt es schon in: $($merge -join ', '). Danach stehen die Eintraege in einer gemeinsamen Zeile." }
    if (-not (Confirm-HU -Warning $txt)) { return }
    if (Test-HUJobRunning 'WuAct') { Show-HUMessage 'Es laeuft noch eine Aenderung - bitte warten.' -Icon Info; return }
    if ($key -ne "$($g.Key)") { $script:WuSelPending = @{ Old = "$($g.Key)"; New = $key } }   # nach dem Neuladen bleibt der Eintrag markiert
    $pp = @{ NewName = $neu }; if ($descChanged) { $pp['Desc'] = $descNeu }
    Start-HUWuJob 'rename' $work $pp $(if ($nameChanged) { "Umbenennen in '$neu'" } else { "Beschreibung von '$neu'" })
}

# Zurueckspielen aus dem Stand vorher: Sicherung waehlen, Vorschau je Feld mit Haken, Rueckfrage, Auftrag.
# Immer genau ein Tenant je Lauf - eine Sicherung gehoert zu einem Eintrag in einem Tenant.
function Start-HUWuRestore {
    $g = Get-HUWuSelGroup; if (-not $g) { return }
    if (-not @(Get-HUWuRestoreFields $g.Art).Count) { return }
    $names = Get-HUWuTenantNames
    $list = @(@(foreach ($it in @($g.Items)) { foreach ($b in @(Get-HUWuBeforeFiles $it.Tenant $it.Art $it.Id)) { [pscustomobject]@{ Item = $it; B = $b; Text = "$($b.Time.ToString('dd.MM.yyyy HH:mm:ss'))  $($names[$it.Tenant])  '$($b.Name)'" } } }) |
            Sort-Object @{ e = { $_.B.Time }; Descending = $true } | Select-Object -First 40)
    if (-not $list.Count) { Show-HUMessage "Fuer $($g.Art) '$($g.Name)' gibt es keinen Stand vorher." -Icon Info; return }
    # gleiche Zeilen (selbe Sekunde) unterscheidbar machen - die Auswahl kommt als Text zurueck
    $seenT = @{}
    foreach ($l in $list) { if ($seenT.ContainsKey($l.Text)) { $seenT[$l.Text]++; $l.Text = "$($l.Text) ($($seenT[$l.Text]))" } else { $seenT[$l.Text] = 1 } }
    $r = Show-HUWuFormDialog 'Zurueckspielen' "$($g.Art) '$($g.Name)': Stand vorher waehlen" "Jede Zeile ist der Stand unmittelbar vor einer Aenderung: Zeitpunkt, Tenant und der Name damals. Zurueckgespielt werden nur Name, Beschreibung und Einstellungen - Zuweisungen, Staffelung und Pausen bleiben, wie sie jetzt sind. Je Lauf ein Tenant. Im naechsten Schritt siehst du je Feld, was sich aendern wuerde." @(
        @{ Key = 'Pick'; Label = 'Stand vorher'; Items = @($list | ForEach-Object { $_.Text }); Value = $list[0].Text; Wide = $true; Tip = 'Neueste zuerst, hoechstens 40' })
    if (-not $r) { return }
    $sel = @($list | Where-Object { $_.Text -eq "$($r.Pick)" })[0]
    if (-not $sel) { return }
    $it = $sel.Item; $tn = "$($names[$it.Tenant])"
    $bak = $null
    try { $bak = Read-HUWuBeforeFile -TenantKey $it.Tenant -Art $it.Art -Id $it.Id -File $sel.B.File } catch { Show-HUMessage "Sicherung nicht verwendbar: $($_.Exception.Message)" -Icon Warning; return }
    $plan = Get-HUWuRestorePlan $it.Art $bak $it.Raw
    # lange Texte (Beschreibung) fuer die Anzeige kuerzen, einzeilig
    $kurz = { param($t) $s = ("$t" -replace '\s+', ' '); if ($s.Length -gt 70) { $s.Substring(0, 67) + '...' } else { $s } }
    $noteTxt = $(if (@($plan.Notes).Count) { "`n`nAusgelassen:`n  " + (@($plan.Notes) -join "`n  ") } else { '' })
    if (-not @($plan.Rows).Count) { Show-HUMessage "Der Stand vom $($sel.B.Time.ToString('dd.MM.yyyy HH:mm')) unterscheidet sich in Name, Beschreibung und Einstellungen nicht vom Stand jetzt in $tn - es gibt nichts zurueckzuspielen.$noteTxt" -Icon Info; return }
    $r2 = Show-HUWuFormDialog 'Zurueckspielen' "$tn - Stand vom $($sel.B.Time.ToString('dd.MM.yyyy HH:mm'))" "Angehakte Felder werden auf den Wert der Sicherung gesetzt. Haken entfernen, wenn ein Feld bleiben soll, wie es jetzt ist.$(if (@($plan.Notes).Count) { " Ausgelassen: $(@($plan.Notes) -join '; ')." })" @(
        foreach ($row in @($plan.Rows)) { @{ Key = "$($row.Field)"; Label = ("$($row.Label): jetzt $(& $kurz $row.OldText), Sicherung $(& $kurz $row.NewText)" -replace '_', '__'); Check = $true; Value = $true } })
    if (-not $r2) { return }
    $rows = @($plan.Rows | Where-Object { $r2[$_.Field] })
    if (-not $rows.Count) { Show-HUMessage 'Kein Feld angehakt - es gibt nichts zu tun.' -Icon Info; return }
    $expect = @{}; foreach ($row in $rows) { $expect["$($row.Field)"] = @{ Old = "$($row.OldText)"; New = "$($row.NewText)" } }
    $nameRow = @($rows | Where-Object { $_.Field -eq 'displayName' })[0]
    if ($nameRow) {
        # Name der Sicherung schon vergeben? Im selben Tenant waeren es zwei gleichnamige Eintraege in einer Zeile - gesperrt (der Kern prueft es frisch noch einmal).
        $key = "$($it.Art)|$("$($nameRow.Value)".ToLower())"
        if ($key -ne "$($g.Key)" -and $script:WuGroups.ContainsKey($key) -and @(@($script:WuGroups[$key].Items) | Where-Object { $_.Tenant -eq $it.Tenant }).Count) {
            Show-HUMessage "$($it.Art) '$($nameRow.Value)' gibt es in $tn schon. Bitte den Haken bei Name entfernen oder den anderen Eintrag vorher umbenennen." -Icon Warning; return
        }
    }
    $txt = "$($it.Art) '$($it.Name)' in $tn zurueckspielen auf den Stand vom $($sel.B.Time.ToString('dd.MM.yyyy HH:mm:ss')):`n`n" + (@($rows | ForEach-Object { "  $($_.Label): $(& $kurz $_.OldText) -> $(& $kurz $_.NewText)" }) -join "`n") + "`n`nZuweisungen, Staffelung und Pausen bleiben unveraendert. Der Stand jetzt wird vorher gesichert (%APPDATA%\HU-MultiTenant\WinUpdates-vorher). Hat sich der Eintrag in Intune inzwischen geaendert, wird nichts geschrieben."
    if (-not (Confirm-HU -Warning $txt)) { return }
    if (Test-HUJobRunning 'WuAct') { Show-HUMessage 'Es laeuft noch eine Aenderung - bitte warten.' -Icon Info; return }
    if ($nameRow -and @($g.Items).Count -eq 1) { $script:WuSelPending = @{ Old = "$($g.Key)"; New = "$($it.Art)|$("$($nameRow.Value)".ToLower())" } }
    Start-HUWuJob 'restore' @(@{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name }) @{ File = "$($sel.B.File)"; Fields = @($rows | ForEach-Object { "$($_.Field)" }); Expect = $expect } "Zurueckspielen von '$($it.Name)' in $tn"
}

function Start-HUWuDelete {
    $g = Get-HUWuSelGroup; if (-not $g) { return }
    # Mehrere Zeilen markiert (Strg/Umschalt): alle markierten entfernen - z. B. alte Expedites mehrerer Tenants
    $groups = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($script:Controls['gridWu'].SelectedItems)) {
        $k = "$(Get-HUWuCell $r 'Key')"
        if ($k -and $script:WuGroups.ContainsKey($k) -and -not @($groups | Where-Object { $_.Key -eq $k }).Count) { $groups.Add($script:WuGroups[$k]) }
    }
    if (-not $groups.Count) { $groups.Add($g) }
    # Update-Ringe nur ohne Zuweisung (die App prueft das beim Loeschen noch einmal frisch in Intune)
    $tnm = Get-HUWuTenantNames
    $busy = @(foreach ($x in $groups) { if ($x.Art -eq 'Update-Ring') { foreach ($it in @($x.Items)) { if (@($it.AsgList).Count) { "  $($x.Name) ($($tnm[$it.Tenant]))" } } } })
    if ($busy.Count) { Show-HUMessage "Diese Update-Ringe sind zugewiesen und werden nicht geloescht:`n`n$($busy -join "`n")`n`nErst unten die Zuweisungen entfernen." -Icon Info; return }
    $work = @(foreach ($x in $groups) { foreach ($it in @($x.Items)) { @{ Tenant = $it.Tenant; Art = $it.Art; Id = $it.Id; Name = $it.Name; Force = $false } } })
    $list = (@($groups | ForEach-Object { "  $($_.Art) '$($_.Name)' in: $($_.Tenants)" }) -join "`n")
    if (-not (Confirm-HU -Warning "Loeschen ($($work.Count)):`n`n$list`n`nDer Stand wird vorher gesichert (mit Zuweisungen). Geraete behalten die bereits installierte Version.")) { return }
    # 074 B1: zugewiesene Profile - zweite Rueckfrage (Standard Nein). Feature/Treiber sonst gesperrt.
    $asgd = @(foreach ($x in $groups) { if ($x.Art -ne 'Update-Ring') { foreach ($it in @($x.Items)) { if (@($it.AsgList).Count) { [pscustomobject]@{ G = $x; It = $it } } } } })
    if ($asgd.Count) {
        $lines = @($asgd | ForEach-Object { "  $($_.G.Art) '$($_.G.Name)' ($($tnm[$_.It.Tenant])): $(@($_.It.AsgList).Count) Zuweisung(en)" })
        $arts = @($asgd | ForEach-Object { $_.G.Art } | Select-Object -Unique)
        $why = (@(
                if ($arts -contains 'Feature-Update') { 'Feature-Update weg: Die Geraete folgen nur noch dem Update-Ring (bei Feature-Aufschub 0 sofort auf die neueste Version).' }
                if ($arts -contains 'Treiber-Update') { 'Treiber-Richtlinie weg: keine Treiber-Freigaben mehr.' }
                if ($arts -contains 'Expedite') { 'Expedite weg: das Update wird nicht mehr beschleunigt (bereits Installiertes bleibt).' }
                if ($arts -contains 'Qualitaets-Update') { 'Qualitaets-Richtlinie weg: ihre Einstellungen gelten nicht mehr.' }
            ) -join "`n")
        if (-not (Confirm-HU -Warning "ACHTUNG - diese Profile sind zugewiesen:`n`n$($lines -join "`n")`n`n$why`n`nTrotzdem loeschen? Empfohlen: Nein und erst unten die Zuweisungen entfernen.")) { return }
        foreach ($w in $work) { if (@($asgd | Where-Object { $_.It.Tenant -eq $w.Tenant -and $_.It.Id -eq $w.Id }).Count) { $w.Force = $true } }
    }
    Start-HUWuJob 'delete' $work @{} "Loeschen ($($work.Count))"
}

# + Feature-Update / + Expedite: kleines Fenster, angelegt in den angehakten Tenants ohne Zuweisung (wie Wartung)
# 074 B9: gibt es den Namen (gleiche Art) in diesen Tenants schon? Rueckgabe: $true = weiter
function Confirm-HUWuNameFree([string]$Art, [string]$Name, [string[]]$Keys) {
    $k = "$Art|$("$Name".ToLower())"
    if (-not $script:WuGroups.ContainsKey($k)) { return $true }
    $names = Get-HUWuTenantNames
    $hit = @(@($script:WuGroups[$k].Items) | Where-Object { $Keys -contains $_.Tenant } | ForEach-Object { $names[$_.Tenant] } | Select-Object -Unique)
    if (-not $hit.Count) { return $true }
    return (Confirm-HU -Warning "$Art '$Name' gibt es schon in: $($hit -join ', ').`n`nTrotzdem noch einmal anlegen? Dann gibt es zwei gleichnamige Eintraege - Zuweisen und Aendern wirken danach auf beide. Empfohlen: Nein und einen anderen Namen waehlen.")
}

function Start-HUWuNew([string]$Kind) {
    $keys = @(Get-HUWuTenants)
    if (-not $keys.Count) { Show-HUMessage 'Bitte links Tenants anhaken.' -Icon Info; return }
    if ($Kind -in 'ring', 'driver') { Start-HUWuNewSimple $Kind $keys; return }
    if (-not $script:WuChoices) {
        # 074 B18: nennen, warum - und nur neu lesen, wenn nicht schon gelesen wird
        if ($script:WuChoicesError -and -not (Test-HUJobRunning 'WuLoad')) {
            Show-HUMessage "Die Auswahl (Versionen/Updates) liess sich in keinem angehakten Tenant lesen:`n`n$($script:WuChoicesError)`n`nRechte pruefen (z. B. DeviceManagementConfiguration.Read.All), dann 'Neu laden'." -Icon Warning
            $script:WuChoicesError = ''; return
        }
        Show-HUMessage 'Die Auswahl (Versionen/Updates) wird noch gelesen - gleich noch einmal versuchen.' -Icon Info
        if (-not (Test-HUJobRunning 'WuLoad')) { Start-HUWuLoad -Force }
        return
    }
    $names = Get-HUWuTenantNames
    $r = Show-HUWuNewDialog $Kind
    if (-not $r) { return }
    $tn = (@($keys | ForEach-Object { $names[$_] }) -join ', ')
    if (-not (Confirm-HUWuNameFree $(if ($Kind -eq 'feature') { 'Feature-Update' } else { 'Expedite' }) $r.Name $keys)) { return }
    $work = @(foreach ($k in $keys) { @{ Tenant = $k; Name = $r.Name } })
    if ($Kind -eq 'feature') {
        if (-not (Confirm-HU -Warning "Feature-Update-Profil anlegen in: $tn`n`n  Name: $($r.Name)`n  Zielversion: $($r.Version)`n  Verfuegbar: $($r.Text)`n`nAngelegt OHNE Zuweisung - danach markieren und unten zuweisen. Wirkt nur auf Entra- bzw. Hybrid-beigetretene Geraete.")) { return }
        Start-HUWuJob 'newFeature' $work @{ Name = $r.Name; Version = $r.Version; Rollout = $r.Rollout; Win10 = $r.Win10 } "Neu: $($r.Name)"
    } else {
        if (-not (Confirm-HU -Warning "Expedite anlegen in: $tn`n`n  Name: $($r.Name)`n  Update: $($r.Text)`n  Neustart spaetestens nach $($r.Reboot) Tag(en)`n`nAngelegt OHNE Zuweisung - danach markieren und unten zuweisen. Nach dem Ausrollen wieder entfernen.")) { return }
        Start-HUWuJob 'newExpedite' $work @{ Name = $r.Name; Release = $r.Release; Reboot = $r.Reboot } "Neu: $($r.Name)"
    }
    $script:WuView = 'policies'
    foreach ($li in $script:Controls['lstWuView'].Items) { if ("$($li.Tag)" -eq 'policies') { $script:Controls['lstWuView'].SelectedItem = $li } }
}

# Ansicht links waehlen (wie ein Klick in der Liste)
function Select-HUWuView([string]$Tag) {
    foreach ($li in $script:Controls['lstWuView'].Items) { if ("$($li.Tag)" -eq $Tag) { $script:Controls['lstWuView'].SelectedItem = $li } }
}

# Fester Ordner fuer Vorlagen - die App-Sicherung nimmt ihn mit
function Get-HUWuTemplateDir {
    $d = Join-Path (Get-HUAbDataRoot) 'WinUpdates-Vorlagen'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    return $d
}

# Sichern: markierte Ringe/Profile -> JSON (ohne Zuweisungen; gleicher Name in mehreren Tenants = einmal, aus dem ersten)
function Save-HUWuBackupFile {
    if ($script:WuView -ne 'policies') { Show-HUMessage 'Sichern geht unter "Ringe und Profile": Eintraege markieren (Strg/Umschalt fuer mehrere).' -Icon Info; return }
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($script:Controls['gridWu'].SelectedItems)) {
        $k = "$(Get-HUWuCell $r 'Key')"
        if ($k -and $script:WuGroups.ContainsKey($k)) { foreach ($it in @($script:WuGroups[$k].Items)) { $rows.Add($it) } }
    }
    if (-not $rows.Count) { Show-HUMessage 'Bitte oben die Ringe/Profile markieren, die gesichert werden sollen.' -Icon Info; return }
    $doc = New-HUWuExportDoc $rows.ToArray() (Get-HUWuTenantNames)
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Filter = 'WIN-Updates-Sicherung (*.json)|*.json'
    $dlg.FileName = "WIN-Updates-Sicherung_$(Get-Date -Format 'yyyy-MM-dd_HHmm').json"
    try { $dlg.InitialDirectory = (Get-HUWuTemplateDir) } catch { }
    if (-not $dlg.ShowDialog($script:Window)) { return }
    try {
        [System.IO.File]::WriteAllText($dlg.FileName, ($doc | ConvertTo-Json -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
        Write-HULogOK "WIN-Updates gesichert ($(@($doc.Items).Count) Eintrag/Eintraege): $($dlg.FileName)"
        Show-HUMessage "Gesichert: $(@($doc.Items).Count) Ring(e)/Profil(e), ohne Zuweisungen.`n`n$(@($doc.Items | ForEach-Object { "  $($_.Art): $($_.Name)  (aus $($_.Quelle))" }) -join "`n")`n`n$($dlg.FileName)" -Icon Info
    } catch { Show-HUMessage "Speichern fehlgeschlagen: $($_.Exception.Message)" -Icon Error }
}

# Importieren: Sicherung in den angehakten Tenants anlegen (ohne Zuweisung). Gleicher Name schon da -> wird ausgelassen.
function Start-HUWuImport([string]$Path) {
    $keys = @(Get-HUWuTenants)
    if (-not $keys.Count) { Show-HUMessage 'Bitte links die Ziel-Tenants anhaken.' -Icon Info; return }
    try { $items = @(Read-HUWuExportFile $Path) } catch { Show-HUMessage "Datei nicht lesbar: $($_.Exception.Message)" -Icon Warning; return }
    if (-not $items.Count) { Show-HUMessage 'In der Datei sind keine Ringe/Profile.' -Icon Info; return }
    $names = Get-HUWuTenantNames
    $have = @{}
    foreach ($i in @(Get-HUWuInventories)) { foreach ($p in @($i.Policies)) { $have["$($i.Tenant)|$($p.Art)|$($p.Name)"] = 1 } }
    $work = New-Object System.Collections.Generic.List[object]; $skip = New-Object System.Collections.Generic.List[string]
    foreach ($k in $keys) {
        foreach ($it in $items) {
            if ($have.ContainsKey("$k|$($it.Art)|$($it.Name)")) { $skip.Add("  $($names[$k]): $($it.Art) '$($it.Name)'"); continue }
            $work.Add(@{ Tenant = $k; Art = $it.Art; Name = $it.Name; Body = $it.Body })
        }
    }
    if (-not $work.Count) { Show-HUMessage "Alles schon vorhanden (gleicher Name) - nichts anzulegen.`n`n$($skip -join "`n")" -Icon Info; return }
    $list = (@($items | ForEach-Object { "  $($_.Art): $($_.Name)" }) -join "`n")
    $tn = (@($keys | ForEach-Object { $names[$_] }) -join ', ')
    $msg = "Aus Sicherung anlegen in: $tn ($($work.Count) neu)`n`n$list"
    if ($skip.Count) { $msg += "`n`nSchon vorhanden, wird ausgelassen:`n$($skip -join "`n")" }
    # 074 B40: noch nicht gelesene Tenants nennen - dort prueft der Lauf kurz vor dem Anlegen
    $unread = @($keys | Where-Object { -not $script:WuRaw[$_] } | ForEach-Object { $names[$_] })
    if ($unread.Count) { $msg += "`n`nNoch nicht gelesen: $($unread -join ', ') - dort wird kurz vor dem Anlegen geprueft, ob es den Namen schon gibt." }
    $msg += "`n`nAngelegt OHNE Zuweisung - danach markieren und unten zuweisen. Gibt es den Namen beim Anlegen schon, wird er ausgelassen."
    if (-not (Confirm-HU -Warning $msg)) { return }
    Start-HUWuJob 'import' $work.ToArray() @{} "Importieren ($($work.Count))"
    $script:WuView = 'policies'
    foreach ($li in $script:Controls['lstWuView'].Items) { if ("$($li.Tag)" -eq 'policies') { $script:Controls['lstWuView'].SelectedItem = $li } }
}

# + Ring / + Treiber: Felder mit den empfohlenen Werten vorbelegt, alles aenderbar
function Start-HUWuNewSimple([string]$Kind, [string[]]$Keys) {
    $names = Get-HUWuTenantNames
    $tn = (@($Keys | ForEach-Object { $names[$_] }) -join ', ')
    if ($Kind -eq 'ring') {
        $qd = Get-HUWuRange 'qualityUpdatesDeferralPeriodInDays'; $dq = Get-HUWuRange 'deadlineForQualityUpdatesInDays'; $df = Get-HUWuRange 'deadlineForFeatureUpdatesInDays'; $gp = Get-HUWuRange 'deadlineGracePeriodInDays'
        $f = @(
            @{ Key = 'Name'; Label = 'Name'; Value = 'WU-Ring Standard'; Width = 320 }
            @{ Key = 'qd'; Label = "Aufschub Qualitaet (Tage, $($qd[0])-$($qd[1]))"; Value = '3'; Int = $qd }
            @{ Key = 'dq'; Label = "Frist Qualitaet (Tage, $($dq[0])-$($dq[1]))"; Value = '3'; Int = $dq; Tip = 'Danach wird das Update erzwungen' }
            @{ Key = 'df'; Label = "Frist Feature (Tage, $($df[0])-$($df[1]))"; Value = '7'; Int = $df }
            @{ Key = 'gp'; Label = "Nachfrist Neustart (Tage, $($gp[0])-$($gp[1]))"; Value = '2'; Int = $gp; Tip = 'Nach der Frist so viele Tage bis zum erzwungenen Neustart' }
            @{ Key = 'ahs'; Label = 'Aktive Zeit von (HH:mm)'; Value = '07:00'; Time = $true; Tip = 'In dieser Zeit kein automatischer Neustart. Windows rechnet in vollen Stunden, hoechstens 18 Stunden.' }
            @{ Key = 'ahe'; Label = 'Aktive Zeit bis (HH:mm)'; Value = '15:00'; Time = $true; Tip = 'Windows rechnet in vollen Stunden, hoechstens 18 Stunden ab dem Beginn' }
            @{ Key = 'up'; Label = 'Benutzer duerfen Updates pausieren'; Check = $true; Value = $false }
            @{ Key = 'w11'; Label = 'Windows-10-Geraete auf Windows 11 heben (wenn geeignet)'; Check = $true; Value = $false; Tip = 'Aus = Windows 10 bleibt Windows 10, bis ein Feature-Update-Profil etwas anderes vorgibt' }
        )
        $r = Show-HUWuFormDialog 'Neuer Update-Ring' 'Update-Ring (Aufschub, Fristen, aktive Zeit)' 'Feature-Aufschub ist fest 0 - die Windows-Version steuert das Feature-Update-Profil. Neustart-Pruefung wird nicht uebersprungen. Angelegt ohne Zuweisung.' $f
        if (-not $r) { return }
        $txt = "  Name: $($r.Name)`n  Aufschub Qualitaet $($r.qd) T., Feature 0 T.`n  Frist Qualitaet $($r.dq) T., Feature $($r.df) T., Nachfrist $($r.gp) T.`n  Aktive Zeit $($r.ahs)-$($r.ahe)`n  Benutzer duerfen pausieren: $(if ($r.up) { 'ja' } else { 'nein' })`n  Windows 10 auf Windows 11 heben: $(if ($r.w11) { 'JA' } else { 'nein' })"
        # 074 B36: ungewoehnliche aktive Zeit nur melden, nicht sperren
        $ah = Get-HUWuActiveHoursHint $r.ahs $r.ahe
        if ($ah) { $txt += "`n`n  ACHTUNG aktive Zeit: $ah" }
        if (-not (Confirm-HUWuNameFree 'Update-Ring' $r.Name $Keys)) { return }
        if (-not (Confirm-HU -Warning "Update-Ring anlegen in: $tn`n`n$txt`n`nAngelegt OHNE Zuweisung - danach markieren und unten zuweisen.")) { return }
        $op = 'newRing'
    } else {
        $dd = Get-HUWuRange 'deploymentDeferralInDays'
        $f = @(
            @{ Key = 'Name'; Label = 'Name'; Value = 'Treiber automatisch'; Width = 320 }
            @{ Key = 'appr'; Label = 'Freigabe'; Items = @('automatisch', 'manuell'); Value = 'automatisch' }
            @{ Key = 'defer'; Label = "Aufschub (Tage, $($dd[0])-$($dd[1]), nur automatisch)"; Value = '7'; Int = $dd; Tip = 'Empfohlene Treiber erst nach so vielen Tagen - fehlerhafte fallen vorher auf' }
        )
        $r = Show-HUWuFormDialog 'Neue Treiber-Richtlinie' 'Treiber-Updates' 'Automatisch: empfohlene Treiber werden nach dem Aufschub freigegeben. Manuell: jeder Treiber muss unter Treiber freigegeben werden. Wirkt nur auf Entra- bzw. Hybrid-beigetretene Geraete. Angelegt ohne Zuweisung.' $f
        if (-not $r) { return }
        $r.appr = $(if ($r.appr -eq 'manuell') { 'manual' } else { 'automatic' })
        $txt = "  Name: $($r.Name)`n  Freigabe: $(if ($r.appr -eq 'manual') { 'manuell' } else { "automatisch, Aufschub $($r.defer) T." })`n`n  Die Freigabeart laesst sich spaeter nicht mehr aendern."
        if (-not (Confirm-HUWuNameFree 'Treiber-Update' $r.Name $Keys)) { return }
        if (-not (Confirm-HU -Warning "Treiber-Richtlinie anlegen in: $tn`n`n$txt`n`nAngelegt OHNE Zuweisung - danach markieren und unten zuweisen.")) { return }
        $op = 'newDriver'
    }
    $work = @(foreach ($k in $Keys) { @{ Tenant = $k; Name = $r.Name } })
    Start-HUWuJob $op $work $r "Neu: $($r.Name)"
    $script:WuView = 'policies'
    foreach ($li in $script:Controls['lstWuView'].Items) { if ("$($li.Tag)" -eq 'policies') { $script:Controls['lstWuView'].SelectedItem = $li } }
}

# Einfaches Formular: Fields = @{ Key; Label; Value; Width; Tip; Int=@(min,max) | Time | Check | Items }. Rueckgabe: Hashtable oder $null
function Show-HUWuFormDialog([string]$Title, [string]$Head, [string]$Info, [object[]]$Fields) {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="600" MinWidth="520" SizeToContent="Height" WindowStartupLocation="CenterOwner" Background="#1E1E1E" ShowInTaskbar="False" ResizeMode="CanResizeWithGrip">
    <Window.Resources>
        <!--HU:THEME-->
    </Window.Resources>
    <StackPanel Margin="16">
        <TextBlock TextWrapping="Wrap" x:Name="txtHead" Style="{StaticResource SectionTitle}"/>
        <TextBlock x:Name="txtInfo" Style="{StaticResource HintText}" TextWrapping="Wrap" Margin="0,0,0,10"/>
        <Grid x:Name="grdF">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto" MinWidth="200"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        </Grid>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
            <Button x:Name="btnOk" Content="Weiter" Width="110" Background="#1976D2" Style="{StaticResource DarkButton}" IsDefault="True" Margin="0,0,8,0"/>
            <Button x:Name="btnCancel" Content="Abbrechen" Width="100" Background="#555555" Style="{StaticResource DarkButton}" IsCancel="True"/>
        </StackPanel>
    </StackPanel>
</Window>
'@
    $theme = Get-HUXaml 'Theme'
    $m = [regex]::Match($theme, '(?s)<ResourceDictionary[^>]*>(.*)</ResourceDictionary>')
    $d = New-HUWindow -XamlText ($x.Replace('<!--HU:THEME-->', $m.Groups[1].Value))
    $w = $d.Window; $c = $d.C
    try { $w.Owner = $script:Window } catch { }
    $w.Title = $Title; $c.txtHead.Text = $Head; $c.txtInfo.Text = $Info
    $ctl = @{}; $row = 0
    foreach ($f in $Fields) {
        [void]$c.grdF.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = [System.Windows.GridLength]::Auto }))
        if ($f.Check) {
            $e = New-Object System.Windows.Controls.CheckBox
            $e.Style = $w.FindResource('DarkCheckBox'); $e.Content = $f.Label; $e.IsChecked = [bool]$f.Value; $e.Margin = [System.Windows.Thickness]::new(0, 8, 0, 0)
            [System.Windows.Controls.Grid]::SetColumnSpan($e, 2)   # ganze Breite - Text sonst abgeschnitten
        } else {
            $l = New-Object System.Windows.Controls.TextBlock
            $l.Text = $f.Label; $l.Style = $w.FindResource('FieldLabel'); $l.VerticalAlignment = 'Center'; $l.Margin = [System.Windows.Thickness]::new(0, 0, 12, 0)
            if ($f.Tip) { $l.ToolTip = $f.Tip }
            [System.Windows.Controls.Grid]::SetRow($l, $row); [void]$c.grdF.Children.Add($l)
            if ($f.Items) {
                $e = New-Object System.Windows.Controls.ComboBox
                $e.Style = $w.FindResource('DarkComboBox'); if ($f.Wide) { $e.HorizontalAlignment = 'Stretch' } else { $e.Width = 160; $e.HorizontalAlignment = 'Left' }
                if ($f.Tip) { $e.ToolTip = $f.Tip }
                foreach ($i in @($f.Items)) { [void]$e.Items.Add("$i") }
                $e.SelectedItem = "$($f.Value)"
            } else {
                $e = New-Object System.Windows.Controls.TextBox
                $e.Style = $w.FindResource('DarkTextBox'); $e.Text = "$($f.Value)"; $e.HorizontalAlignment = 'Left'
                # Breite Felder (Name) fuellen die Spalte statt fester Breite - nie ueber den Rand hinaus
                if ($f.Width) { $e.HorizontalAlignment = 'Stretch' } else { $e.Width = 70 }
                if ($f.Tip) { $e.ToolTip = $f.Tip }
            }
            $e.Margin = [System.Windows.Thickness]::new(0, 3, 0, 3)
            [System.Windows.Automation.AutomationProperties]::SetName($e, "$($f.Label)")   # 074 B19: Screenreader
            [System.Windows.Controls.Grid]::SetColumn($e, 1)
        }
        [System.Windows.Controls.Grid]::SetRow($e, $row); [void]$c.grdF.Children.Add($e)
        $ctl[$f.Key] = $e; $row++
    }
    $st = @{ R = $null }
    $c.btnOk.Add_Click({
            $res = @{}
            foreach ($f in $Fields) {
                $e = $ctl[$f.Key]
                if ($f.Check) { $res[$f.Key] = [bool]$e.IsChecked; continue }
                if ($f.Items) { $res[$f.Key] = "$($e.SelectedItem)"; continue }
                $v = "$($e.Text)".Trim()
                if (-not $v -and $f.Optional) { $res[$f.Key] = ''; continue }
                if (-not $v) { Show-HUMessage "Bitte '$($f.Label)' ausfuellen." -Icon Info -Owner $w; return }
                if ($f.Int) {
                    $n = 0
                    if (-not [int]::TryParse($v, [ref]$n) -or $n -lt $f.Int[0] -or $n -gt $f.Int[1]) { Show-HUMessage "'$($f.Label)': Zahl von $($f.Int[0]) bis $($f.Int[1])." -Icon Warning -Owner $w; return }
                    $res[$f.Key] = $n; continue
                }
                if ($f.Time) {
                    $t = [datetime]::MinValue
                    if (-not [datetime]::TryParseExact($v, [string[]]@('HH:mm', 'H:mm'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$t)) { Show-HUMessage "'$($f.Label)': Uhrzeit als HH:mm, z. B. 07:00." -Icon Warning -Owner $w; return }
                    $res[$f.Key] = $t.ToString('HH:mm'); continue
                }
                $res[$f.Key] = $v
            }
            if ($res.ContainsKey('ahs') -and $res.ContainsKey('ahe') -and $res.ahs -eq $res.ahe) { Show-HUMessage 'Aktive Zeit: von und bis duerfen nicht gleich sein.' -Icon Warning -Owner $w; return }
            $st.R = $res
            $w.Close()
        })
    [void]$w.ShowDialog()
    return $st.R
}

function Show-HUWuNewDialog([string]$Kind) {
    $feat = ($Kind -eq 'feature')
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="620" MinWidth="560" SizeToContent="Height" WindowStartupLocation="CenterOwner" Background="#1E1E1E" ShowInTaskbar="False" ResizeMode="CanResizeWithGrip">
    <Window.Resources>
        <!--HU:THEME-->
    </Window.Resources>
    <StackPanel Margin="16">
        <TextBlock TextWrapping="Wrap" x:Name="txtHead" Style="{StaticResource SectionTitle}"/>
        <TextBlock x:Name="txtInfo" Style="{StaticResource HintText}" TextWrapping="Wrap" Margin="0,0,0,10"/>
        <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Text="Name" Style="{StaticResource FieldLabel}" VerticalAlignment="Center"/>
            <TextBox Grid.Column="1" x:Name="txtName" Style="{StaticResource DarkTextBox}" Margin="0,3"/>
            <TextBlock TextWrapping="Wrap" Grid.Row="1" x:Name="lblPick" Style="{StaticResource FieldLabel}" VerticalAlignment="Center"/>
            <ComboBox Grid.Row="1" Grid.Column="1" x:Name="cmbPick" Style="{StaticResource DarkComboBox}" Margin="0,3"/>
            <TextBlock TextWrapping="Wrap" Grid.Row="2" x:Name="lblMode" Style="{StaticResource FieldLabel}" VerticalAlignment="Center"/>
            <ComboBox Grid.Row="2" Grid.Column="1" x:Name="cmbMode" Style="{StaticResource DarkComboBox}" Margin="0,3"/>
            <StackPanel Grid.Row="3" Grid.Column="1" x:Name="pnlDates" Orientation="Horizontal" Margin="0,3">
                <TextBlock Text="ab" Style="{StaticResource FieldLabel}" VerticalAlignment="Center" Margin="0,0,6,0"/>
                <TextBox x:Name="txtStart" Style="{StaticResource DarkTextBox}" Width="90" ToolTip="TT.MM.JJJJ"/>
                <TextBlock Text="bis" Style="{StaticResource FieldLabel}" VerticalAlignment="Center" Margin="12,0,6,0"/>
                <TextBox x:Name="txtEnd" Style="{StaticResource DarkTextBox}" Width="90" ToolTip="TT.MM.JJJJ - letzte Gruppe"/>
                <TextBlock Text="alle" Style="{StaticResource FieldLabel}" VerticalAlignment="Center" Margin="12,0,6,0"/>
                <TextBox x:Name="txtInt" Style="{StaticResource DarkTextBox}" Width="40" Text="7" ToolTip="Tage zwischen den Gruppen. Jede Gruppe hat mindestens 100 Geraete - bei weniger Geraeten gibt es nur eine Gruppe (Microsoft)"/>
                <TextBlock Text="Tage" Style="{StaticResource FieldLabel}" VerticalAlignment="Center" Margin="6,0,0,0"/>
            </StackPanel>
            <CheckBox Grid.Row="4" Grid.Column="1" x:Name="chkWin10" Style="{StaticResource DarkCheckBox}" Margin="0,6,0,0"><TextBlock Text="Geraete, die kein Windows 11 koennen: neuestes Windows 10" TextWrapping="Wrap"/><CheckBox.ToolTip>Windows 10 bekommt seit 14.10.2025 keine Sicherheitsupdates mehr (ausser mit ESU). Der Haken haelt solche Geraete nur auf dem letzten Stand von Windows 10.</CheckBox.ToolTip></CheckBox>
        </Grid>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
            <Button x:Name="btnOk" Content="Weiter" Width="110" Background="#1976D2" Style="{StaticResource DarkButton}" IsDefault="True" Margin="0,0,8,0"/>
            <Button x:Name="btnCancel" Content="Abbrechen" Width="100" Background="#555555" Style="{StaticResource DarkButton}" IsCancel="True"/>
        </StackPanel>
    </StackPanel>
</Window>
'@
    $theme = Get-HUXaml 'Theme'
    $m = [regex]::Match($theme, '(?s)<ResourceDictionary[^>]*>(.*)</ResourceDictionary>')
    $d = New-HUWindow -XamlText ($x.Replace('<!--HU:THEME-->', $m.Groups[1].Value))
    $w = $d.Window; $c = $d.C
    try { $w.Owner = $script:Window } catch { }
    $st = @{ R = $null }
    if ($feat) {
        $w.Title = 'Neues Feature-Update-Profil'
        $c.txtHead.Text = 'Feature-Update-Profil (Zielversion)'
        $c.txtInfo.Text = 'Bringt die Geraete auf diese Windows-Version und haelt sie dort (kein Downgrade). Angelegt ohne Zuweisung. Wirkt nur auf Entra- bzw. Hybrid-beigetretene Geraete; im Update-Ring sollte der Feature-Aufschub 0 sein.'
        $c.lblPick.Text = 'Zielversion'; $c.lblMode.Text = 'Verfuegbar'
        foreach ($f in @($script:WuChoices.Features)) { [void]$c.cmbPick.Items.Add($f.Text) }
        if ($c.cmbPick.Items.Count) { $c.cmbPick.SelectedIndex = 0 }
        foreach ($o in 'sofort', 'ab Datum', 'gestaffelt') { [void]$c.cmbMode.Items.Add($o) }
        $c.cmbMode.SelectedIndex = 0
        $c.txtStart.Text = (Get-Date).AddDays(2).ToString('dd.MM.yyyy'); $c.txtEnd.Text = (Get-Date).AddDays(16).ToString('dd.MM.yyyy')
        $upd = { $mo = "$($c.cmbMode.SelectedItem)"; $c.pnlDates.Visibility = $(if ($mo -eq 'sofort') { 'Collapsed' } else { 'Visible' }); $c.txtEnd.IsEnabled = ($mo -eq 'gestaffelt'); $c.txtInt.IsEnabled = ($mo -eq 'gestaffelt') }
        $c.cmbMode.Add_SelectionChanged({ & $upd })
        & $upd
        $setName = { $i = $c.cmbPick.SelectedIndex; if ($i -ge 0) { $c.txtName.Text = "Feature-Update $(@($script:WuChoices.Features)[$i].Version)" } }
        $c.cmbPick.Add_SelectionChanged({ & $setName }); & $setName
    } else {
        $w.Title = 'Neues Expedite'
        $c.txtHead.Text = 'Sicherheitsupdate beschleunigen (Expedite)'
        $c.txtInfo.Text = 'Installiert das gewaehlte Update sofort, ohne Aufschub, und startet spaetestens nach der Frist neu. Angelegt ohne Zuweisung. Nach dem Ausrollen wieder entfernen.'
        $c.lblPick.Text = 'Update'; $c.lblMode.Text = 'Neustart nach'
        foreach ($e in @($script:WuChoices.Expeditable)) { [void]$c.cmbPick.Items.Add($e.Text) }
        if ($c.cmbPick.Items.Count) { $c.cmbPick.SelectedIndex = 0 }
        foreach ($o in '0 Tagen (sofort)', '1 Tag', '2 Tagen') { [void]$c.cmbMode.Items.Add($o) }
        $c.cmbMode.SelectedIndex = 1
        $c.pnlDates.Visibility = 'Collapsed'; $c.chkWin10.Visibility = 'Collapsed'
        $setName = { $i = $c.cmbPick.SelectedIndex; if ($i -ge 0) { $c.txtName.Text = "Expedite $(@($script:WuChoices.Expeditable)[$i].Name)" } }
        $c.cmbPick.Add_SelectionChanged({ & $setName }); & $setName
    }
    $c.btnOk.Add_Click({
            $i = $c.cmbPick.SelectedIndex
            $nm = $c.txtName.Text.Trim()
            if ($i -lt 0 -or -not $nm) { Show-HUMessage 'Bitte Name und Auswahl angeben.' -Icon Info -Owner $w; return }
            if ($feat) {
                $f = @($script:WuChoices.Features)[$i]
                $mo = "$($c.cmbMode.SelectedItem)"; $ro = @{ Mode = 'now' }; $tx = 'sofort'
                if ($mo -ne 'sofort') {
                    $s = ConvertFrom-HUWuDateText $c.txtStart.Text
                    if (-not $s) { Show-HUMessage 'Bitte "ab" als TT.MM.JJJJ eingeben.' -Icon Warning -Owner $w; return }
                    if ($mo -eq 'ab Datum') { $ro = @{ Mode = 'date'; Start = $s }; $tx = "ab $($s.ToString('dd.MM.yyyy'))" }
                    else {
                        $e = ConvertFrom-HUWuDateText $c.txtEnd.Text; $iv = 0; [void][int]::TryParse("$($c.txtInt.Text)", [ref]$iv)
                        if (-not $e -or $e -le $s -or $iv -lt 1) { Show-HUMessage '"bis" muss nach "ab" liegen, Abstand mindestens 1 Tag.' -Icon Warning -Owner $w; return }
                        if ($s -lt (Get-Date).Date.AddDays(2)) { Show-HUMessage 'Gestaffelt: Beginn mindestens 2 Tage in der Zukunft (Microsoft).' -Icon Warning -Owner $w; return }
                        $ro = @{ Mode = 'gradual'; Start = $s; End = $e; Interval = $iv }; $tx = "gestaffelt $($s.ToString('dd.MM.')) bis $($e.ToString('dd.MM.yyyy')), alle $iv Tage"
                    }
                }
                $st.R = [pscustomobject]@{ Name = $nm; Version = $f.Version; Rollout = $ro; Text = $tx; Win10 = [bool]$c.chkWin10.IsChecked }
            } else {
                $e = @($script:WuChoices.Expeditable)[$i]
                $st.R = [pscustomobject]@{ Name = $nm; Release = $e.Release; Text = $e.Text; Reboot = $c.cmbMode.SelectedIndex }
            }
            $w.Close()
        })
    [void]$w.ShowDialog()
    return $st.R
}

# Treiber: markierte Zeilen -> je Tenant und Richtlinie die Treiber-IDs
function Start-HUWuDriverAct([string]$Action) {
    $c = $script:Controls
    $keys = @(@($c['gridWu'].SelectedItems) | ForEach-Object { Get-HUWuCell $_ 'Key' } | Where-Object { $_ })
    if (-not $keys.Count) { Show-HUMessage 'Bitte oben die Treiber markieren (Strg/Umschalt fuer mehrere).' -Icon Info; return }
    $want = switch ($Action) { 'approve' { @('pruefen', 'ausgesetzt', 'abgelehnt') } 'suspend' { @('freigegeben') } default { @('pruefen') } }
    $drv = @(Get-HUWuInventories | ForEach-Object { @($_.Drivers) } | Where-Object { $_ -and $keys -contains "$($_.Treiber)|$($_.Version)" -and $want -contains $_.Status })
    if (-not $drv.Count) {
        Show-HUMessage $(switch ($Action) { 'approve' { 'Die markierten Treiber sind schon freigegeben.' } 'suspend' { 'Aussetzen geht nur bei freigegebenen Treibern.' } default { 'Ablehnen geht nur bei Treibern im Status pruefen (freigegebene lassen sich nur aussetzen).' } }) -Icon Info
        return
    }
    $date = Get-Date
    if ($Action -eq 'approve') {
        $d = ConvertFrom-HUWuDateText $c['txtDrvDate'].Text
        if (-not $d) { Show-HUMessage 'Bitte das Datum neben "Freigeben ab" als TT.MM.JJJJ eingeben.' -Icon Warning; return }
        $date = $(if ($d.Date -le (Get-Date).Date) { Get-Date } else { $d })
    }
    $names = Get-HUWuTenantNames
    $work = @(foreach ($gr in @($drv | Group-Object { "$($_.Tenant)|$($_.ProfilId)" })) {
            $f = @($gr.Group)[0]
            @{ Tenant = $f.Tenant; Id = $f.ProfilId; Name = "$($names[$f.Tenant]) / $($f.Profil)"; DriverIds = @($gr.Group | ForEach-Object { $_.Id }) }
        })
    $verb = switch ($Action) { 'approve' { "freigeben ab $($date.ToString('dd.MM.yyyy'))" } 'suspend' { 'aussetzen' } default { 'ablehnen' } }
    $list = (@($work | ForEach-Object { "  $($_.Name): $(@($_.DriverIds).Count) Treiber" }) -join "`n")
    if (-not (Confirm-HU -Warning "$($drv.Count) Treiber $verb`n`n$list`n`n$(if ($Action -eq 'decline') { 'Abgelehnte Treiber werden nicht installiert (spaeter freigeben moeglich).' } elseif ($Action -eq 'approve') { 'Die betroffenen Geraete installieren sie ab diesem Datum ueber Windows Update.' } else { 'Ausgesetzte Treiber werden nicht weiter verteilt.' })")) { return }
    Start-HUWuJob 'driver' $work @{ Action = $Action; Date = $date } "Treiber $verb"
}
