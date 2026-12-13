#Requires -Version 5.1
<#
.SYNOPSIS
    Einstellungen: Allgemein (Verknuepfungen, Start-Reiter, Darstellung, Secrets), Tenants (anlegen, bearbeiten,
    Secret eingeben/pruefen), Update (Kanal, Signatur).
.DESCRIPTION
    Config\settings.json  - Tenants, ui.*, logging.logLevel, reporting.outputPath (Sicherung settings.json.bak)
    Config\update.json    - Channel, AllowUnsigned (weitere Schluessel bleiben erhalten)
    %APPDATA%\HU-MultiTenant\ui-state.json - Oberflaechengroesse
.NOTES
    Dot-Source aus Main.ps1. Zielmaschine: der PC, auf dem HU-MultiTenant laeuft.
#>

function Set-HUProp($Object, [string]$Name, $Value) {
    if ($Object.PSObject.Properties[$Name]) { $Object.$Name = $Value } else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}
function Get-HUProp($Object, [string]$Name, $Default = $null) {
    if ($Object -and $Object.PSObject.Properties[$Name] -and $null -ne $Object.$Name) { return $Object.$Name }
    return $Default
}

# Fehlende Abschnitte in settings.json ergaenzen (aeltere Dateien, Erststart)
function Initialize-HUSettingsDefaults($S) {
    foreach ($sec in @('app', 'credentials', 'extensions', 'logging', 'reporting', 'ui')) {
        if (-not $S.PSObject.Properties[$sec] -or $null -eq $S.$sec) { Set-HUProp $S $sec ([pscustomobject]@{}) }
    }
    if (-not $S.PSObject.Properties['tenants'] -or $null -eq $S.tenants) { Set-HUProp $S 'tenants' @() }
    $d = @{
        credentials = @{ tokenCacheTTL = 3000; credentialNamePrefix = 'HU-' }
        logging     = @{ file = './Logs/HU-MultiTenant_{date}.log'; logLevel = 'Info'; retentionDays = 30 }
        reporting   = @{ outputPath = './Reports'; autoVersioning = $true; defaultFormat = 'xlsx' }
        ui          = @{ maxLogLines = 500; startTab = 'QuickScript'; secretWarnDays = 30; checkSecretsOnStart = $true; checkUpdatesOnStart = $true; theme = 'dark' }
        extensions  = @{ allowAutoLoad = $true; searchPaths = @('./Extensions'); disabled = @() }
    }
    foreach ($sec in $d.Keys) { foreach ($k in $d[$sec].Keys) { if (-not $S.$sec.PSObject.Properties[$k]) { Set-HUProp $S.$sec $k $d[$sec][$k] } } }
    return $S
}

# Erststart: settings.json ohne Tenants anlegen
function New-HUSettingsFile([string]$Path) {
    $s = [pscustomobject]@{ tenants = @() }
    $s = Initialize-HUSettingsDefaults $s
    Write-HUJsonFile -Path $Path -Object $s -Depth 10
}

# Namen aller noch laufenden Hintergrundauftraege der Auftragsverwaltung (UI-Jobs.ps1, $script:HUJobs). Generisch ueber alle Eintraege,
# damit neue Auftraege ohne Anpassung hier erfasst sind. Fehlt die Auftragsverwaltung (Variable nicht da, StrictMode), ist die Liste leer.
function Get-HURunningJobNames {
    $jobs = Get-Variable -Name HUJobs -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    $names = New-Object System.Collections.Generic.List[string]
    if ($jobs -is [System.Collections.IDictionary]) {
        foreach ($k in @($jobs.Keys)) { if (Test-HUJobRunning "$k") { $names.Add("$k") } }
    }
    return @($names.ToArray() | Sort-Object)
}

# Anwendertexte der Hintergrundauftraege fuer die Rueckfrage beim Beenden und Neustart (Start-HUJob -Name ...).
# EINE Stelle: ein neuer Auftrag braucht hier nur eine Zeile. Ein Schluessel mit '*' am Ende gilt fuer alle Namen mit diesem Anfang
# (Namen mit Laufnummer und Tenant, z. B. Sec-3-key). Namen, die hier fehlen (auch die von Zusatzmodulen), erscheinen unveraendert.
# Mit -Quiet gestartete Auftraege werden NICHT ausgenommen: Quiet sagt nur, dass kein "fertig"-Strich ins Protokoll kommt, nicht dass
# der Auftrag nur liest (AppBackup schreibt und startet mit -Quiet).
$script:HUJobLabels = @{
    'Apps'              = 'Apps (Verteilung oder Status)'
    'Rem'               = 'Wartung'
    'MaRun'             = 'Muster anwenden'
    'MaUndo'            = 'Muster rückgängig machen'
    'EntraRestoreWrite' = 'Zurückschreiben'
    'BakRestore'        = 'Wiederherstellen'
    'Backup'            = 'Tenant-Backup'
    'AppBackup'         = 'App-Sicherung'
    'TransferWrite'     = 'Übertragen'
    'TransferUndo'      = 'Übertragung rückgängig machen'
    'TransferPlan'      = 'Übertragen (Vorschau)'
    'EntraRestorePlan'  = 'Zurückschreiben (Vorschau)'
    'MaPlan'            = 'Muster anwenden (Vorschau)'
    'MaRights'          = 'Muster anwenden (Rechte)'
    'MaWaitRights'      = 'Muster anwenden (Rechte)'
    'MuSave'            = 'Muster speichern'
    'MuDetail'          = 'Muster (Details)'
    'MuTemplates'       = 'Muster (Vorlagen laden)'
    'UndoCheck'         = 'Rückgängig prüfen'
    'BakAudit'          = 'Backup und Verlauf'
    'BakMuster'         = 'Backup und Verlauf'
    'AppBackupOpen'     = 'App-Sicherung öffnen'
    'AppUpd'            = 'App-Updates'
    'AppUpdGet'         = 'App-Update laden'
    'AppCats'           = 'App-Kategorien laden'
    'AppCatNew'         = 'App-Kategorie anlegen'
    'AppCatDel'         = 'App-Kategorie löschen'
    'AppSandbox'        = 'Apps (Testinstallation)'
    'IntAct'            = 'Apps in Intune (Aktion)'
    'IntLoad'           = 'Apps in Intune laden'
    'IntDetail-*'       = 'Apps in Intune (Details)'
    'RemTest'           = 'Wartung (Test)'
    'RintAct'           = 'Wartung in Intune (Aktion)'
    'RintLoad'          = 'Wartung in Intune laden'
    'RintDetail-*'      = 'Wartung in Intune (Details)'
    'WuAct'             = 'WIN-Updates (Aktion)'
    'WuLoad'            = 'WIN-Updates laden'
    'WuProgress'        = 'WIN-Updates (Fortschritt)'
    'TeamsJob'          = 'Teams-Meldung'
    'Ana-*'             = 'Analyse'
    'Cmp-*'             = 'Tenant-Vergleich'
    'CmpDetail'         = 'Tenant-Vergleich (Details)'
    'CmpMap'            = 'Tenant-Vergleich'
    'Sec-*'             = 'Sicherheitskatalog'
    'SecChg-*'          = 'Sicherheitskatalog'
    'SecItems-*'        = 'Sicherheitskatalog'
    'AP-*'              = 'Autopilot'
}

# Lesbarer Text zu einem internen Auftragsnamen (genauer Name vor Anfang, sonst der Name selbst)
function Get-HUJobLabel([string]$Name) {
    $map = Get-Variable -Name HUJobLabels -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($map -is [System.Collections.IDictionary]) {
        if ($map.Contains($Name)) { return "$($map[$Name])" }
        foreach ($k in @($map.Keys | Where-Object { "$_".EndsWith('*') } | Sort-Object { "$_".Length } -Descending)) {
            if ($Name.StartsWith("$k".TrimEnd('*'), [StringComparison]::OrdinalIgnoreCase)) { return "$($map[$k])" }
        }
    }
    return $Name
}

# Gemeinsame Pruefung vor dem Beenden und vor einem Neustart, damit beide dasselbe fragen. $Action: 'beenden' oder 'neu starten'.
# $true = weitermachen. Beim Neustart (Restart-HUApp ueberspringt die Pruefungen des normalen Schliessens selbst, SkipCloseChecks):
# Muster anwenden und Tenant-Einrichtung verhindern ihn mit einer Meldung, danach Rueckfragen zu Extension, ungespeichertem Snippet
# und laufenden Hintergrundauftraegen; scheitert die Pruefung selbst, gibt es im Zweifel keinen Neustart ($false). Beim Beenden verbietet
# nichts hart (die App muss sich immer beenden lassen): Muster anwenden und Tenant-Einrichtung bekommen eine Warn-Rueckfrage, und
# scheitert die Pruefung selbst, wird nur eine Protokollzeile geschrieben und das Beenden erlaubt. Der Closing-Handler in Main.ps1 ruft sie
# auf, solange SkipCloseChecks nicht gesetzt ist.
function Test-HUCloseAllowed {
    param([ValidateSet('beenden', 'neu starten')][string]$Action = 'beenden')
    $restart = ($Action -eq 'neu starten')
    try {
        $maRunning = $false
        $ma = Get-Variable -Name MA -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($ma -is [System.Collections.IDictionary] -and $ma.Contains('Running') -and [bool]$ma['Running']) { $maRunning = $true }
        $tsuWork = $false
        $tsu = Get-Variable -Name TSU -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($tsu -is [System.Collections.IDictionary] -and $tsu.Contains('Phase') -and "$($tsu['Phase'])" -eq 'Work') { $tsuWork = $true }
        if ($restart) {
            if ($maRunning) {
                [void](Show-HUMessage "Es wird gerade ein Muster angewendet.`n`nBitte zuerst abwarten, bis es fertig ist (oder abbrechen und das Ende abwarten). Danach kannst du neu starten." -Icon Warning)
                return $false
            }
            if ($tsuWork) {
                [void](Show-HUMessage "Die Tenant-Einrichtung läuft gerade.`n`nBitte zuerst abwarten, bis sie fertig ist (bei einem Fehler wird Angelegtes wieder entfernt). Danach kannst du neu starten." -Icon Warning)
                return $false
            }
        }
        $run = $false
        try { $run = [bool](Get-Variable -Name IsRunning -Scope Script -ValueOnly -ErrorAction SilentlyContinue) } catch { }
        if ($run -and -not (Confirm-HU "Eine Extension laeuft noch. Trotzdem ${Action}?" -Warning)) { return $false }
        if (-not (Confirm-HUQSDiscard $Action)) { return $false }
        if (-not $restart) {
            if ($maRunning -and -not (Confirm-HU "Es wird gerade ein Muster angewendet.`n`nBeim Beenden bleibt der Tenant in einem Zwischenstand: ein Teil der Änderungen ist schon angewendet, der Rest fehlt. Trotzdem beenden?" -Warning)) { return $false }
            if ($tsuWork -and -not (Confirm-HU "Die Tenant-Einrichtung läuft gerade.`n`nBeim Beenden kann sie unvollständig bleiben und das bis dahin Angelegte wird nicht mehr aufgeräumt. Trotzdem beenden?" -Warning)) { return $false }
        }
        $jobs = @(Get-HURunningJobNames)
        # das laufende Muster-Anwenden ist oben schon ausdruecklich gewarnt worden: nicht zweimal fragen
        if ($maRunning) { $jobs = @($jobs | Where-Object { $_ -ne 'MaRun' }) }
        if ($jobs.Count) {
            $labels = @($jobs | ForEach-Object { Get-HUJobLabel $_ } | Select-Object -Unique)
            $list = (@($labels | Select-Object -First 5)) -join ', '
            if ($labels.Count -gt 5) { $list += " und $($labels.Count - 5) weitere" }
            $when = $(if ($restart) { 'Neustart' } else { 'Beenden' })
            if (-not (Confirm-HU "Es laufen noch Hintergrundaufträge ($list). Sie werden beim $when abgebrochen. Trotzdem ${Action}?" -Warning)) { return $false }
        }
    } catch {
        $msg = "$($_.Exception.Message)"
        if ($restart) {
            try { if (Get-Command Write-HULog -ErrorAction SilentlyContinue) { Write-HULog -Message "Neustart nicht freigegeben, Pruefung fehlgeschlagen: $msg" -Level 'WARN' } } catch { }
            # nicht still ablehnen: der Benutzer hat gerade Ja gesagt und saehe sonst nichts
            try { [void](Show-HUMessage "Der Neustart ist gerade nicht möglich (Einzelheiten im Protokoll)." -Icon Warning) } catch { }
            return $false
        }
        # Beenden: die App muss sich immer schliessen lassen, nur protokollieren
        try { if (Get-Command Write-HULog -ErrorAction SilentlyContinue) { Write-HULog -Message "Beenden: Pruefung der laufenden Auftraege fehlgeschlagen, es wird trotzdem beendet: $msg" -Level 'WARN' } } catch { }
        return $true
    }
    return $true
}

# Neustart nur, wenn nichts Laufendes verloren geht: dieselbe Pruefung wie beim Beenden (Test-HUCloseAllowed), aber Muster anwenden und
# Tenant-Einrichtung verhindern ihn hart, und bei einem Fehler in der Pruefung gibt es im Zweifel keinen Neustart.
function Test-HURestartAllowed {
    return [bool](Test-HUCloseAllowed -Action 'neu starten')
}

# Knopf im Kopf: Farbschema zwischen Hell und Dunkel umschalten (aus "Wie Windows" heraus auf das Gegenteil des gerade wirksamen),
# in settings.json speichern und neu starten.
function Switch-HUThemeQuick {
    $new = $(if (Test-HULightTheme) { 'dark' } else { 'light' })
    $txt = $(if ($new -eq 'light') { 'Hell' } else { 'Dunkel' })
    # Ist "Wie Windows" eingestellt, wird es durch den Knopf fest auf Hell bzw. Dunkel gestellt: das vorher sagen
    $sys = $false
    try { $sys = ("$($script:Settings.ui.theme)" -eq 'system') } catch { }
    $note = $(if ($sys) { "`n`n""Wie Windows"" wird dabei ausgeschaltet. Wieder einschalten unter Einstellungen > Allgemein." } else { '' })
    if (-not (Confirm-HU "Farbschema auf $txt umstellen?`n`nHU-MultiTenant startet dafür neu.$note" 'Farbschema' -Owner $script:Window)) { return }
    if (-not (Test-HURestartAllowed)) { return }
    # Scheitert das Speichern, bleibt der neue Wert nicht im Speicher stehen: alten Wert merken und im Fehlerfall zuruecksetzen
    $had = $false; $old = $null
    $restore = { try { if ($had) { Set-HUProp $script:Settings.ui 'theme' $old } else { [void]$script:Settings.ui.PSObject.Properties.Remove('theme') } } catch { } }
    try {
        $had = [bool]$script:Settings.ui.PSObject.Properties['theme']
        if ($had) { $old = $script:Settings.ui.theme }
        Set-HUProp $script:Settings.ui 'theme' $new
        if (-not (Save-HUSettings)) { & $restore; Show-HUMessage 'settings.json konnte nicht gespeichert werden (Protokoll).' -Icon Error -Owner $script:Window; return }
    } catch { & $restore; Show-HUMessage "Farbschema nicht gespeichert:`n$($_.Exception.Message)" -Icon Error -Owner $script:Window; return }
    Write-HULogOK "Farbschema: $new"
    Restart-HUApp
}

function Test-HUGuid([string]$Value) { return ($Value -match '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') }

function Open-HUSettings([string]$Tab = '', [string]$TenantKey = '') {
    if (Show-HUSettingsDialog -Tab $Tab -TenantKey $TenantKey) {
        Update-TenantDropdown
        Update-HUSecretDisplay
        # Tenant-Haken in Apps/Wartung neu aufbauen (Auswahl der offenen Eintraege bleibt)
        Save-HUAppForm; Update-HUAppTenantChecks; Show-HUAppForm $script:AppCurrent; Update-HUIntTenantChecks
        Save-HURemForm; Update-HURemTenantChecks; Show-HURemForm $script:RemCurrent
        Update-HUAnaTenantChecks
        Update-HUTeamsJobTenantChecks
    }
}

function Show-HUSettingsDialog {
    param([string]$Tab = '', [string]$TenantKey = '')
    $d = New-HUWindow 'SettingsWindow'
    $w = $d.Window; $c = $d.C
    Restore-HUDialogState $w 'SettingsWindow'
    $S = $script:Settings
    $st = @{ Saved = $false; SetupDone = $false; Tenants = [System.Collections.Generic.List[object]]::new(); Cur = -1; Busy = $false; ThemeChanged = $false; ThemeText = '' }
    foreach ($t in @($S.tenants)) { $st.Tenants.Add(($t | ConvertTo-Json -Depth 6 | ConvertFrom-Json)) }

    # ---------------- Allgemein ----------------
    $selTag = {
        param($cmb, [string]$tag)
        foreach ($i in $cmb.Items) { if ("$($i.Tag)" -eq $tag) { $cmb.SelectedItem = $i; return } }
        if ($cmb.Items.Count) { $cmb.SelectedIndex = 0 }
    }
    & $selTag $c.cmbStartTab (Get-HUProp $S.ui 'startTab' 'QuickScript')
    # Farbschema: Dateien aus Themes\ plus "Wie Windows"; wirkt nach dem Neustart
    $themeOld = 'dark'
    try {
        foreach ($th in @(Get-HUThemeList)) {
            $it = New-Object System.Windows.Controls.ComboBoxItem; $it.Content = "$($th.Name)"; $it.Tag = "$($th.Id)"; [void]$c.cmbTheme.Items.Add($it)
        }
    } catch { }
    $it = New-Object System.Windows.Controls.ComboBoxItem; $it.Content = 'Wie Windows'; $it.Tag = 'system'; [void]$c.cmbTheme.Items.Add($it)
    $themeRaw = Get-HUProp $S.ui 'theme' 'dark'
    $themeCur = "$themeRaw".Trim().ToLowerInvariant()
    & $selTag $c.cmbTheme $themeCur
    if ($c.cmbTheme.SelectedItem) { $themeOld = "$($c.cmbTheme.SelectedItem.Tag)" }
    $c.chkSplashAnim.IsChecked = [bool](Get-HUProp $S.ui 'splashAnimation' $true)
    foreach ($p in @(80, 90, 100, 110, 120, 130, 140, 150)) {
        $it = New-Object System.Windows.Controls.ComboBoxItem; $it.Content = "$p %"; $it.Tag = "$($p / 100)"; [void]$c.cmbScale.Items.Add($it)
    }
    $curScale = [Math]::Round([double]$(if ($script:UiScale) { $script:UiScale } else { 1.0 }), 1)
    foreach ($i in $c.cmbScale.Items) { if ([Math]::Abs([double]$i.Tag - $curScale) -lt 0.01) { $c.cmbScale.SelectedItem = $i } }
    if (-not $c.cmbScale.SelectedItem) { $c.cmbScale.SelectedIndex = 2 }
    $ll = "$(Get-HUProp $S.logging 'logLevel' 'Info')"
    & $selTag $c.cmbLogLevel $(if ($ll -match '^debug') { 'Debug' } elseif ($ll -match '^warn') { 'Warn' } else { 'Info' })
    $c.txtReports.Text = "$(Get-HUProp $S.reporting 'outputPath' './Reports')"
    $c.chkSecretCheckStart.IsChecked = [bool](Get-HUProp $S.ui 'checkSecretsOnStart' $true)
    $c.txtWarnDays.Text = "$(Get-HUSecretWarnDays)"
    $c.txtAuthor.Text = "$(Get-HUProp $S.ui 'author' '')"
    $c.txtBackupPath.Text = "$(Get-HUProp $S.ui 'backupPath' '')"
    $c.txtSetupPath.Text = "$(Get-HUSetupRoot $S -NoCreate)"
    $c.txtBackupKeep.Text = "$(Get-HUProp $S.ui 'backupKeep' 30)"
    $c.txtBackupDays.Text = "$(Get-HUProp $S.ui 'backupMaxDays' 365)"
    $c.chkBackupDaily.IsChecked = [bool](Get-HUProp $S.ui 'backupDaily' $true)
    # Quelle fuer App-Updates: Liste erst beim Aufklappen holen (winget braucht etwas)
    $ws = "$(Get-HUProp $S.ui 'wingetSource' 'winget')"; if (-not $ws) { $ws = 'winget' }
    foreach ($n in @('winget', $ws) | Select-Object -Unique) { [void]$c.cmbWingetSource.Items.Add($n) }
    $c.cmbWingetSource.SelectedItem = $ws
    $script:WsDlg = $c; $script:WsLoaded = $false
    $c.cmbWingetSource.Add_DropDownOpened({
            if ($script:WsLoaded) { return }
            $script:WsLoaded = $true
            [System.Windows.Input.Mouse]::OverrideCursor = [System.Windows.Input.Cursors]::Wait
            try {
                $cb = $script:WsDlg.cmbWingetSource
                foreach ($n in @(Get-HUWingetSources)) { if (@($cb.Items) -notcontains $n) { [void]$cb.Items.Add($n) } }
            } catch { } finally { [System.Windows.Input.Mouse]::OverrideCursor = $null }
        })
    # Sperre
    $lc = Get-HULockConfig
    $c.chkLockEnabled.IsChecked = $lc.Enabled
    $c.txtLockMinutes.Text = "$($lc.Minutes)"
    $c.chkLockOnStart.IsChecked = $lc.OnStart
    $updLockInfo = { $c.txtLockInfo.Text = $(if (Test-HULockPinSet) { 'PIN ist festgelegt' } else { 'noch keine PIN' }) }
    & $updLockInfo
    $c.btnLockPin.Add_Click({ if (Show-HULockPinDialog $w) { & $updLockInfo } })
    $updShortcutInfo = {
        $exe = Join-Path $script:AppRoot $script:LauncherName
        $c.txtShortcutInfo.Text = "Starter: $(if (Test-Path -LiteralPath $exe) { $exe } else { 'noch nicht erstellt' })  |  Verknuepfung vorhanden: $(if (Test-HUShortcut) { 'ja' } else { 'nein' })"
    }
    & $updShortcutInfo
    # PowerShell beim Start (Config\powershell-host.txt)
    & $selTag $c.cmbPsHost (Get-HUPsHostSetting)
    $c.txtPsHostInfo.Text = "$(Get-HUPsHostInfoText) Aenderung wirkt beim naechsten Start."
    $mkLink = {
        param([string]$Loc, [bool]$All)
        try {
            $l = New-HUShortcut -Location $Loc -AllUsers:$All
            Write-HULogOK "Verknuepfung erstellt: $l"
            Show-HUMessage "Verknuepfung erstellt:`n$l" -Owner $w
        } catch { Show-HUMessage "Verknuepfung fehlgeschlagen:`n$($_.Exception.Message)$(if ($All) { "`n`nFuer alle Benutzer sind Administratorrechte noetig." })" -Icon Error -Owner $w }
        & $updShortcutInfo
    }
    $c.btnShortcutDesktop.Add_Click({ & $mkLink 'Desktop' $false })
    $c.btnShortcutStart.Add_Click({ & $mkLink 'StartMenu' $false })
    $c.btnShortcutAll.Add_Click({ & $mkLink 'Desktop' $true })
    $c.btnLauncher.Add_Click({
        if (New-HULauncher -Force) { Show-HUMessage "Starter bereit:`n$(Join-Path $script:AppRoot $script:LauncherName)" -Owner $w } else { Show-HUMessage 'Starter konnte nicht erstellt werden (Protokoll).' -Icon Error -Owner $w }
        & $updShortcutInfo
    })
    $c.btnSetupBrowse.Add_Click({
        $f = New-Object System.Windows.Forms.FolderBrowserDialog
        $f.Description = 'Ordner fuer die Setup-Dateien der App-Bibliothek'
        if ($c.txtSetupPath.Text -and (Test-Path -LiteralPath $c.txtSetupPath.Text)) { $f.SelectedPath = $c.txtSetupPath.Text }
        if ($f.ShowDialog() -eq 'OK') { $c.txtSetupPath.Text = $f.SelectedPath }
    })
    $c.btnSetupMove.Add_Click({
        $root = $c.txtSetupPath.Text.Trim()
        if (-not $root) { Show-HUMessage 'Bitte zuerst einen Setup-Ordner angeben.' -Icon Warning -Owner $w; return }
        $root = [Environment]::ExpandEnvironmentVariables($root)
        $rootFull = try { [IO.Path]::GetFullPath($root).TrimEnd('\') + '\' } catch { $root }
        $todo = @($script:AppLib | Where-Object { $_.Type -eq 'win32' -and $_.SetupPath -and (Test-Path -LiteralPath $_.SetupPath) -and -not "$($_.SetupPath)".StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase) })
        $missing = @($script:AppLib | Where-Object { $_.Type -eq 'win32' -and $_.SetupPath -and -not (Test-Path -LiteralPath $_.SetupPath) })
        if (-not $todo.Count) { Show-HUMessage "Alle vorhandenen Setups liegen schon im Setup-Ordner.$(if ($missing.Count) { "`n`nNicht gefunden (dort 'Andere Datei ...' waehlen): $(@($missing | ForEach-Object Name) -join ', ')" })" -Owner $w; return }
        if (-not (Confirm-HU "$($todo.Count) Setup(s) nach`n$root`nkopieren?`n`n$(@($todo | ForEach-Object { "  $($_.Name) $($_.Version)" }) -join "`n")`n`nDie Originale bleiben liegen und koennen danach geloescht werden." 'Setup-Ordner' -Owner $w)) { return }
        if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
        $ok = 0; $err = @()
        foreach ($a in $todo) {
            try { $a.SetupPath = Copy-HUSetupToStore -Root $root -AppName $a.Name -Version $a.Version -SetupPath $a.SetupPath -WholeFolder ([bool]$a.WholeFolder); $ok++ }
            catch { $err += "$($a.Name): $($_.Exception.Message)" }
        }
        Save-HUAppLib
        if ($script:AppCurrent) { Show-HUAppForm $script:AppCurrent }
        Show-HUMessage "$ok Setup(s) uebernommen.$(if ($err.Count) { "`n`nFehler:`n$($err -join "`n")" })$(if ($missing.Count) { "`n`nNicht gefunden: $(@($missing | ForEach-Object Name) -join ', ')" })" -Owner $w -Icon $(if ($err.Count) { 'Warning' } else { 'Info' })
    })
    $c.btnBackupBrowse.Add_Click({
        $f = New-Object System.Windows.Forms.FolderBrowserDialog
        $f.Description = 'Ordner fuer Backups (nicht in einen geteilten Ordner - enthaelt Skripte im Klartext)'
        if ($c.txtBackupPath.Text) { $f.SelectedPath = $c.txtBackupPath.Text }
        if ($f.ShowDialog() -eq 'OK') { $c.txtBackupPath.Text = $f.SelectedPath }
    })
    $c.btnReportsBrowse.Add_Click({
        $f = New-Object System.Windows.Forms.FolderBrowserDialog
        $f.Description = 'Ordner fuer Reports'
        try { $f.SelectedPath = Get-HUReportsPath } catch { }
        if ($f.ShowDialog() -eq 'OK') { $c.txtReports.Text = $f.SelectedPath }
    })

    # ---------------- Sicherung (2.5.9) ----------------
    Initialize-HUAbSettingsTab $c $w

    # ---------------- Tenants ----------------
    $secretLine = {
        param($t)
        $i = Get-HUSecretInfo "$($t.key)"
        $has = $false
        $cert = Test-HUTenantCertAuth $t
        try { $has = [bool](Test-HUTenantCredential -TenantKey "$($t.key)" -Settings ([pscustomobject]@{ tenants = @($t); credentials = $S.credentials })) } catch { }
        if (-not $has) { return @($(if ($cert) { 'Zertifikat fehlt auf diesem PC - Tenant neu einrichten' } else { 'Kein Secret auf diesem PC gespeichert' }), '#FF9800') }
        if ($cert -and $i.EndDate) { return @("Zertifikat gueltig bis $($i.EndDate.ToString('dd.MM.yyyy'))", $i.Color) }
        if ($i.EndDate) { return @(($i.Text -replace '^\S+\s', ''), $i.Color) }
        return @('Secret gespeichert, Ablauf unbekannt', '#858585')
    }
    $refreshList = {
        param([int]$Select = -1)
        $st.Busy = $true
        try {
            $items = for ($i = 0; $i -lt $st.Tenants.Count; $i++) {
                $t = $st.Tenants[$i]
                $sl = & $secretLine $t
                [pscustomobject]@{
                    Title = "$(if ((Get-HUProp $t 'isPrimary' $false) -eq $true) { [char]0x2605 + ' ' })$(Get-HUProp $t 'displayName' '(ohne Namen)')"
                    Sub = "$(Get-HUProp $t 'key' '')  $(Get-HUProp $t 'domain' '')"
                    Secret = $sl[0]; SecretColor = (ConvertTo-HUThemeColor $sl[1] 'Fg'); Index = $i
                }
            }
            $c.lstTenants.ItemsSource = @($items)
            if ($Select -ge 0 -and $Select -lt $st.Tenants.Count) { $c.lstTenants.SelectedIndex = $Select }
        } finally { $st.Busy = $false }
    }
    $formToTenant = {
        if ($st.Cur -lt 0 -or $st.Cur -ge $st.Tenants.Count) { return }
        $t = $st.Tenants[$st.Cur]
        Set-HUProp $t 'displayName' $c.tDisplay.Text.Trim()
        Set-HUProp $t 'key' ($c.tKey.Text.Trim() -replace '\s+', '-')
        Set-HUProp $t 'tenantId' $c.tTenantId.Text.Trim()
        Set-HUProp $t 'appId' $c.tAppId.Text.Trim()
        Set-HUProp $t 'domain' $c.tDomain.Text.Trim()
        Set-HUProp $t 'credentialName' $c.tCredName.Text.Trim()
        Set-HUProp $t 'adSchema' $(if ($c.tSchema.SelectedItem) { "$($c.tSchema.SelectedItem.Content)" } else { 'VirtualSchool' })
        Set-HUProp $t 'adRoleAttr' $c.tRoleAttr.Text.Trim()
        Set-HUProp $t 'adClassAttr' $c.tClassAttr.Text.Trim()
        Set-HUProp $t 'notes' $c.tNotes.Text
        Set-HUProp $t 'persistCredential' ([bool]$c.tPersist.IsChecked)
        $exp = $c.tExpires.Text.Trim()
        $dt = [datetime]::MinValue
        if ($exp -and [datetime]::TryParseExact($exp, @('dd.MM.yyyy', 'd.M.yyyy', 'yyyy-MM-dd'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$dt)) { Set-HUProp $t 'secretExpires' $dt.ToString('yyyy-MM-dd') }
        elseif (-not $exp -and $t.PSObject.Properties['secretExpires']) { $t.PSObject.Properties.Remove('secretExpires') }
        $prot = @($c.tProtected.Text -split '[,;\s]+' | Where-Object { $_ })
        if ($prot.Count) { Set-HUProp $t 'protectedAppIds' $prot } elseif ($t.PSObject.Properties['protectedAppIds']) { $t.PSObject.Properties.Remove('protectedAppIds') }
        if ($c.tPrimary.IsChecked) { foreach ($o in $st.Tenants) { Set-HUProp $o 'isPrimary' ($o -eq $t) } } else { Set-HUProp $t 'isPrimary' $false }
    }
    $tenantToForm = {
        $st.Busy = $true
        try {
            $on = ($st.Cur -ge 0 -and $st.Cur -lt $st.Tenants.Count)
            $c.pnlTenant.IsEnabled = $on
            $t = if ($on) { $st.Tenants[$st.Cur] } else { [pscustomobject]@{} }
            $c.tDisplay.Text = "$(Get-HUProp $t 'displayName' '')"
            $c.tKey.Text = "$(Get-HUProp $t 'key' '')"
            $c.tTenantId.Text = "$(Get-HUProp $t 'tenantId' '')"
            $c.tAppId.Text = "$(Get-HUProp $t 'appId' '')"
            $c.tDomain.Text = "$(Get-HUProp $t 'domain' '')"
            $c.tCredName.Text = "$(Get-HUProp $t 'credentialName' '')"
            $sch = "$(Get-HUProp $t 'adSchema' 'VirtualSchool')"
            $c.tSchema.SelectedIndex = $(if ($sch -eq 'iPack') { 1 } elseif ($sch -eq 'Eigene') { 2 } else { 0 })
            $c.tRoleAttr.Text = "$(Get-HUProp $t 'adRoleAttr' '')"
            $c.tClassAttr.Text = "$(Get-HUProp $t 'adClassAttr' '')"
            $c.tRoleAttr.IsEnabled = ($on -and $sch -eq 'Eigene')
            $c.tClassAttr.IsEnabled = ($on -and $sch -eq 'Eigene')
            $c.tNotes.Text = "$(Get-HUProp $t 'notes' '')"
            $c.tPersist.IsChecked = [bool](Get-HUProp $t 'persistCredential' $true)
            $c.tPrimary.IsChecked = ((Get-HUProp $t 'isPrimary' $false) -eq $true)
            $e = "$(Get-HUProp $t 'secretExpires' '')"
            $c.tExpires.Text = $(if ($e) { try { ([datetime]::Parse($e, [Globalization.CultureInfo]::InvariantCulture)).ToString('dd.MM.yyyy') } catch { $e } } else { '' })
            $c.tProtected.Text = (@(Get-HUProp $t 'protectedAppIds' @()) -join ', ')
            $c.tTestResult.Text = ''
            if ($on) { $sl = & $secretLine $t; $c.tSecretState.Text = $sl[0]; $c.tSecretState.Foreground = Get-HUBrush $sl[1] 'Fg' } else { $c.tSecretState.Text = '' }
            # Zertifikat statt Secret: passende Knoepfe zeigen
            $isCert = ($on -and (Test-HUTenantCertAuth $t))
            foreach ($b in @($c.btnSecretSet, $c.btnSecretDelete)) { $b.Visibility = $(if ($isCert) { 'Collapsed' } else { 'Visible' }) }
            foreach ($b in @($c.btnCertRenew, $c.btnCertDelete)) { $b.Visibility = $(if ($isCert) { 'Visible' } else { 'Collapsed' }) }
            $c.btnTenantTest.Content = $(if ($isCert) { 'Verbindung pruefen' } else { 'Verbindung + Secret pruefen' })
            # nur fuer Secrets: Credential-Name, manuelles Ablaufdatum, dauerhaft speichern
            foreach ($x in @($c.lblCredName, $c.tCredName, $c.tExpires, $c.tPersist)) { $x.Visibility = $(if ($isCert) { 'Collapsed' } else { 'Visible' }) }
            $c.lblExpires.Text = $(if ($isCert) { 'Anmeldung' } else { "Secret g$([char]0xFC)ltig bis (manuell)" })
        } finally { $st.Busy = $false }
    }
    $c.tSchema.Add_SelectionChanged({
        $eig = ($c.tSchema.SelectedItem -and "$($c.tSchema.SelectedItem.Content)" -eq 'Eigene')
        $c.tRoleAttr.IsEnabled = $eig
        $c.tClassAttr.IsEnabled = $eig
    })
    $c.lstTenants.Add_SelectionChanged({
        if ($st.Busy) { return }
        & $formToTenant
        $it = $c.lstTenants.SelectedItem
        $st.Cur = if ($it) { [int]$it.Index } else { -1 }
        & $tenantToForm
    })
    # Namen in der Liste sofort aktualisieren (beim Verlassen eines Feldes)
    # verzoegert, damit ein Klick auf einen anderen Eintrag nicht verloren geht
    foreach ($tb in @($c.tDisplay, $c.tKey, $c.tDomain)) {
        $tb.Add_LostFocus({
            if ($st.Busy -or $st.Cur -lt 0) { return }
            & $formToTenant
            [void]$w.Dispatcher.BeginInvoke([Action]{ try { if (-not $st.Busy) { & $refreshList $st.Cur } } catch { } }, [System.Windows.Threading.DispatcherPriority]::Background)
        })
    }

    $c.btnTenantSetup.Add_Click({
        & $formToTenant
        $done = @(Show-HUTenantSetupDialog -Owner $w)
        if (-not $done.Count) { return }
        # gespeicherte Eintraege in die Liste dieses Fensters uebernehmen (gleiche tenantId ersetzen)
        foreach ($k in $done) {
            $src = @($script:Settings.tenants | Where-Object { "$($_.key)" -eq $k })[0]
            if (-not $src) { continue }
            $copy = $src | ConvertTo-Json -Depth 6 | ConvertFrom-Json
            $j = -1
            for ($i = 0; $i -lt $st.Tenants.Count; $i++) { if ("$($st.Tenants[$i].tenantId)" -eq "$($copy.tenantId)") { $j = $i } }
            if ($j -ge 0) { $st.Tenants[$j] = $copy } else { $st.Tenants.Add($copy); $j = $st.Tenants.Count - 1 }
            $st.Cur = $j
        }
        $st.SetupDone = $true
        & $refreshList $st.Cur
        & $tenantToForm
    })
    $c.btnTenantAdd.Add_Click({
        & $formToTenant
        $n = $st.Tenants.Count + 1
        $key = "Tenant-$n"; while (@($st.Tenants | Where-Object { $_.key -eq $key }).Count) { $n++; $key = "Tenant-$n" }
        $st.Tenants.Add([pscustomobject][ordered]@{
            key = $key; displayName = "Neuer Tenant $n"; tenantId = ''; appId = ''; domain = ''; credentialName = "HU-$($key.ToUpper())"
            isPrimary = ($st.Tenants.Count -eq 0); adSchema = 'VirtualSchool'; tags = @(); notes = ''; persistCredential = $true
        })
        $st.Cur = $st.Tenants.Count - 1
        & $refreshList $st.Cur
        & $tenantToForm
        $c.tDisplay.Focus(); $c.tDisplay.SelectAll()
    })
    $c.btnTenantRemove.Add_Click({
        if ($st.Cur -lt 0) { return }
        $t = $st.Tenants[$st.Cur]
        if (-not (Confirm-HU "Tenant '$($t.displayName)' aus der Liste entfernen?`n`nDas gespeicherte Secret auf diesem PC bleibt erhalten (Knopf 'Gespeichertes Secret loeschen')." -Warning -Owner $w)) { return }
        $st.Tenants.RemoveAt($st.Cur)
        $st.Cur = [Math]::Min($st.Cur, $st.Tenants.Count - 1)
        & $refreshList $st.Cur
        & $tenantToForm
    })
    $moveT = {
        param([int]$Dir)
        if ($st.Cur -lt 0) { return }
        & $formToTenant
        $j = $st.Cur + $Dir
        if ($j -lt 0 -or $j -ge $st.Tenants.Count) { return }
        $t = $st.Tenants[$st.Cur]; $st.Tenants.RemoveAt($st.Cur); $st.Tenants.Insert($j, $t)
        $st.Cur = $j
        & $refreshList $j
    }
    $c.btnTenantUp.Add_Click({ & $moveT -1 })
    $c.btnTenantDown.Add_Click({ & $moveT 1 })

    $c.btnSecretSet.Add_Click({
        if ($st.Cur -lt 0) { return }
        & $formToTenant
        $t = $st.Tenants[$st.Cur]
        if (-not "$($t.key)") { Show-HUMessage 'Zuerst einen Schluessel eingeben.' -Icon Warning -Owner $w; return }
        $r = Show-HUSecretInput -TenantKey "$($t.key)" -Tenant $t -Owner $w
        if ($r) {
            if ($r.Expires) { $c.tExpires.Text = ([datetime]$r.Expires).ToString('dd.MM.yyyy') }
            elseif ($r.Saved) { $c.tExpires.Text = '' }
            & $formToTenant
            & $refreshList $st.Cur
            & $tenantToForm
            if ($r.Saved) { $c.tTestResult.Text = "Secret gespeichert. 'Verbindung + Secret pruefen' liest das neue Ablaufdatum." }
        }
    })
    $c.btnSecretDelete.Add_Click({
        if ($st.Cur -lt 0) { return }
        $t = $st.Tenants[$st.Cur]
        if (-not (Confirm-HU "Gespeichertes Secret fuer '$($t.displayName)' auf diesem PC loeschen?" -Warning -Owner $w)) { return }
        try { Remove-StoredCredential -TenantKey "$($t.key)" -Settings ([pscustomobject]@{ tenants = @($t); credentials = $S.credentials }) -Confirm:$false } catch { }
        Clear-HUSecretState "$($t.key)"
        & $refreshList $st.Cur; & $tenantToForm
    })
    $c.btnCertRenew.Add_Click({
        if ($st.Cur -lt 0) { return }
        & $formToTenant
        $t = $st.Tenants[$st.Cur]
        $saved = @($script:Settings.tenants | Where-Object { "$($_.key)" -eq "$($t.key)" -and "$($_.tenantId)" -eq "$($t.tenantId)" })[0]
        if (-not $saved -or -not (Test-HUTenantCertAuth $saved)) { Show-HUMessage 'Zuerst speichern (der Tenant ist noch nicht in settings.json).' -Icon Warning -Owner $w; return }
        if (-not (Confirm-HU -Warning "Zertifikat fuer '$($t.displayName)' jetzt erneuern?`n`nNeues Zertifikat (12 Monate) an der App eintragen, testen, altes entfernen. Dauert bis zu 2 Minuten." -Owner $w)) { return }
        $c.btnCertRenew.IsEnabled = $false
        $c.tTestResult.Text = 'Erneuere Zertifikat ... (Ergebnis auch im Protokoll)'; $c.tTestResult.Foreground = Get-HUBrush '#90CAF9' 'Fg'
        $started = Start-HUCertRenew "$($t.key)" -Done {
            param($k, $ok, $txt)
            try {
                $c.btnCertRenew.IsEnabled = $true
                $src = @($script:Settings.tenants | Where-Object { "$($_.key)" -eq $k })[0]
                foreach ($x in $st.Tenants) { if ("$($x.key)" -eq $k -and $src) { Set-HUProp $x 'certThumbprint' "$($src.certThumbprint)" } }
                $c.tTestResult.Text = $txt; $c.tTestResult.Foreground = Get-HUBrush $(if ($ok) { '#8BC34A' } else { '#F44336' }) 'Fg'
                & $refreshList $st.Cur
            } catch { }
        }
        if (-not $started) { $c.btnCertRenew.IsEnabled = $true; $c.tTestResult.Text = 'Erneuerung laeuft bereits oder Zertifikat fehlt.' }
    })
    $c.btnCertDelete.Add_Click({
        if ($st.Cur -lt 0) { return }
        $t = $st.Tenants[$st.Cur]
        if (-not (Confirm-HU "Zertifikat fuer '$($t.displayName)' auf diesem PC loeschen?`n`nDieser PC hat danach KEINEN Zugang mehr zum Tenant (Not-Aus, z. B. bei Verlust oder Weitergabe des PCs). Wieder herstellen: Tenant neu einrichten.`n`nDie App-Registrierung im Tenant bleibt - bei Bedarf im Entra Admin Center loeschen." -Warning -Owner $w)) { return }
        try {
            if (Remove-HUTenantCertLocal $t) { $c.tTestResult.Text = 'Zertifikat geloescht.'; Write-HULogWarn 'Zertifikat auf diesem PC geloescht (Not-Aus).' -Tenant "$($t.key)" }
            else { $c.tTestResult.Text = 'Kein Zertifikat auf diesem PC gefunden.' }
        } catch { $c.tTestResult.Text = "Nicht geloescht: $($_.Exception.Message)" }
        & $refreshList $st.Cur; & $tenantToForm
    })
    $c.btnOpenApp.Add_Click({
        & $formToTenant
        $t = if ($st.Cur -ge 0) { $st.Tenants[$st.Cur] } else { $null }
        $appId = if ($t) { "$($t.appId)" } else { '' }
        Open-HUUrl $(if (Test-HUGuid $appId) { "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationMenuBlade/~/Overview/appId/$appId" } else { 'https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade' })
    })
    $c.btnTenantTest.Add_Click({
        if ($st.Cur -lt 0) { return }
        & $formToTenant
        $t = $st.Tenants[$st.Cur]
        if (-not (Test-HUGuid "$($t.tenantId)") -or -not (Test-HUGuid "$($t.appId)")) { $c.tTestResult.Text = 'Tenant-ID und Anwendungs-ID muessen GUIDs sein.'; $c.tTestResult.Foreground = Get-HUBrush '#FF9800' 'Fg'; return }
        $tmp = [pscustomobject]@{ tenants = @($t); credentials = $S.credentials }
        $w.Cursor = [System.Windows.Input.Cursors]::Wait
        try {
            $tok = $null
            try { $tok = Get-GraphToken -TenantKey "$($t.key)" -Settings $tmp -ForceRefresh -ErrorAction Stop } catch { $c.tTestResult.Text = "Anmeldung fehlgeschlagen: $($_.Exception.Message)" }
            if (-not $tok) { if (-not $c.tTestResult.Text) { $c.tTestResult.Text = 'Anmeldung fehlgeschlagen - Secret fehlt oder ist falsch/abgelaufen.' }; $c.tTestResult.Foreground = Get-HUBrush '#F44336' 'Fg'; return }
            $perms = @(Get-TokenPermissions -Token $tok)
            $x = Get-AppSecretExpiry -TenantKey "$($t.key)" -Settings $tmp -Token $tok
            Set-HUSecretCacheEntry "$($t.key)" $x
            $txt = "Anmeldung OK - $($perms.Count) Anwendungsberechtigungen."
            if ($x.Status -eq 'OK' -and $x.EndDate) { $txt += " $(if (Test-HUTenantCertAuth $t) { 'Zertifikat' } else { 'Secret' }) gueltig bis $(([datetime]$x.EndDate).ToString('dd.MM.yyyy'))$(if (-not $x.Matched) { ' (naechstes ablaufendes Secret der App)' })." }
            elseif ($x.Status -eq 'NoPermission') { $txt += " Ablaufdatum nicht lesbar: Application.Read.All fehlt - Datum manuell eintragen oder Berechtigung erteilen." }
            else { $txt += " Ablaufdatum: $($x.Error)" }
            $c.tTestResult.Text = $txt
            $c.tTestResult.Foreground = Get-HUBrush '#8BC34A' 'Fg'
            & $refreshList $st.Cur
            $sl = & $secretLine $t; $c.tSecretState.Text = $sl[0]; $c.tSecretState.Foreground = Get-HUBrush $sl[1] 'Fg'
        } finally { $w.Cursor = $null; try { Clear-TokenCache -TenantKey "$($t.key)" } catch { } }
    })
    $c.btnCheckAllSecrets.Add_Click({
        $c.btnCheckAllSecrets.IsEnabled = $false
        $c.btnCheckAllSecrets.Content = 'Pruefe ... (gespeicherte Tenants)'
        $script:SettingsRefresh = { try { & $refreshList $st.Cur; & $tenantToForm; $c.btnCheckAllSecrets.IsEnabled = $true; $c.btnCheckAllSecrets.Content = "$($script:KeyIcon) Alle Secrets pruefen" } catch { } }
        Start-HUSecretCheckAll -Force -Done { if ($script:SettingsRefresh) { & $script:SettingsRefresh } }
    })

    # ---------------- Update ----------------
    $ucfg = Update-UpdateConfig
    $uRaw = Read-HUJsonFile (Join-Path $script:ConfigDir 'update.json')
    & $selTag $c.cmbChannel $(if ($ucfg) { "$($ucfg.Channel)" } else { 'Stable' })
    $c.chkRequireSig.IsChecked = -not ($uRaw -and $uRaw.PSObject.Properties['AllowUnsigned'] -and $uRaw.AllowUnsigned -eq $true)
    $c.chkCheckOnStart.IsChecked = [bool](Get-HUProp $S.ui 'checkUpdatesOnStart' $true)
    $inst = Get-HUInstalledInfo
    $c.txtUpdateInfo.Text = "Installiert: v$($script:Version)$(if ($inst -and $inst.PSObject.Properties['Date']) { " (geladen $($inst.Date), $(Get-HUProp $inst 'Check' ''))" } else { ' (nicht ueber Pull.ps1 installiert)' })`nQuelle: github.com/$(if ($ucfg) { "$($ucfg.Owner)/$($ucfg.Repo)" } else { 'ChiliApple/HU-MultiTenant' })`nSignierte Releases werden mit dem Zertifikat des Herausgebers geprueft (Fingerabdruck im Programm). Eigene Quelle: Config\update.json (Owner, Repo, SignerThumbprint)."
    $c.btnCheckNow.Add_Click({ Invoke-UpdateCheck; Show-HUMessage 'Die Pruefung laeuft im Hintergrund - das Ergebnis steht im Protokoll (Reiter Extensions), bei neuer Version wird der Knopf Update gold.' -Owner $w })
    $c.btnOtherVersion.Add_Click({ $w.Close(); Show-HUVersionPicker })

    # ---------------- Speichern ----------------
    $c.btnSave.Add_Click({
        & $formToTenant
        $keys = @{}
        for ($i = 0; $i -lt $st.Tenants.Count; $i++) {
            $t = $st.Tenants[$i]
            $why = if (-not "$($t.key)") { 'Schluessel fehlt' } elseif ($keys.ContainsKey("$($t.key)")) { "Schluessel '$($t.key)' doppelt" }
                   elseif (-not "$($t.displayName)") { 'Anzeigename fehlt' } elseif (-not (Test-HUGuid "$($t.tenantId)")) { 'Tenant-ID ist keine GUID' }
                   elseif (-not (Test-HUGuid "$($t.appId)")) { 'Anwendungs-ID ist keine GUID' } else { '' }
            if ($why) { $c.tabSettings.SelectedItem = $c.tabTenants; & $refreshList -1; $st.Cur = -1; $c.lstTenants.SelectedIndex = $i; Show-HUMessage "Tenant $($i + 1): $why" -Icon Warning -Owner $w; return }
            $keys["$($t.key)"] = $true
        }
        $et = $c.tExpires.Text.Trim(); $dtx = [datetime]::MinValue
        if ($st.Cur -ge 0 -and $et -and -not [datetime]::TryParseExact($et, @('dd.MM.yyyy', 'd.M.yyyy', 'yyyy-MM-dd'), [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$dtx)) {
            $c.tabSettings.SelectedItem = $c.tabTenants; Show-HUMessage "'Secret gueltig bis' bitte als TT.MM.JJJJ eingeben (oder leer lassen)." -Icon Warning -Owner $w; return
        }
        # Backup-Ordner: Backups enthalten Skripte im Klartext - nicht in OneDrive/Programmordner ohne Rueckfrage
        $bp = $c.txtBackupPath.Text.Trim()
        if ($bp -and $bp -ne "$(Get-HUProp $S.ui 'backupPath' '')") {
            $full = try { [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($bp)).TrimEnd('\') + '\' } catch { $bp }
            $risky = @(@($env:OneDrive, $env:OneDriveCommercial, $env:OneDriveConsumer, $script:AppRoot) | Where-Object { $_ } | Where-Object { $full.StartsWith(($_.TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase) })
            if ($risky.Count -and -not (Confirm-HU "Der Backup-Ordner liegt in OneDrive bzw. im Programmordner:`n$bp`n`nBackups enthalten Skripte und Richtlinien im Klartext (auch Kennwoerter aus Wartungsskripten) und wuerden damit synchronisiert bzw. mitkopiert.`n`nTrotzdem verwenden?" 'Backup-Ordner' -Warning -Owner $w)) { $c.tabSettings.SelectedItem = $c.tabGeneral; return }
        }
        $lm = 0
        if ($c.chkLockEnabled.IsChecked) {
            if (-not [int]::TryParse($c.txtLockMinutes.Text.Trim(), [ref]$lm) -or $lm -lt 1 -or $lm -gt 240) { $c.tabSettings.SelectedItem = $c.tabGeneral; Show-HUMessage 'Sperre: Minuten als Zahl zwischen 1 und 240.' -Icon Warning -Owner $w; return }
            if (-not (Test-HULockPinSet)) { $c.tabSettings.SelectedItem = $c.tabGeneral; Show-HUMessage 'Fuer die Sperre bitte zuerst eine PIN festlegen (Ersatz, falls Windows Hello nicht geht).' -Icon Warning -Owner $w; return }
        } else { [void][int]::TryParse($c.txtLockMinutes.Text.Trim(), [ref]$lm); if ($lm -lt 1) { $lm = 3 } }
        $wd = 0
        if (-not [int]::TryParse($c.txtWarnDays.Text.Trim(), [ref]$wd) -or $wd -lt 1 -or $wd -gt 365) { $c.tabSettings.SelectedItem = $c.tabGeneral; Show-HUMessage 'Warnschwelle: Zahl zwischen 1 und 365.' -Icon Warning -Owner $w; return }

        # im Hintergrund erneuerte Zertifikate nicht mit dem alten Stand ueberschreiben
        foreach ($t in $st.Tenants) {
            if (-not (Test-HUTenantCertAuth $t)) { continue }
            $cur = @($script:Settings.tenants | Where-Object { "$($_.tenantId)" -eq "$($t.tenantId)" -and "$($_.appId)" -eq "$($t.appId)" })[0]
            if ($cur -and "$($cur.certThumbprint)" -and "$($cur.certThumbprint)" -ne "$($t.certThumbprint)") { Set-HUProp $t 'certThumbprint' "$($cur.certThumbprint)" }
        }
        $abErr = Save-HUAbSettingsFromForm $c $S
        if ($abErr) { $c.tabSettings.SelectedItem = $c.tabAppBackup; Show-HUMessage $abErr -Icon Warning -Owner $w; return }
        Set-HUProp $S 'tenants' @($st.Tenants.ToArray())
        Set-HUProp $S.ui 'startTab' "$($c.cmbStartTab.SelectedItem.Tag)"
        Set-HUProp $S.ui 'splashAnimation' ([bool]$c.chkSplashAnim.IsChecked)
        $themeNew = $(if ($c.cmbTheme.SelectedItem) { "$($c.cmbTheme.SelectedItem.Tag)" } else { $themeOld })
        # bei jedem Speichern neu entscheiden (auch nach einem fehlgeschlagenen Versuch): unveraendert = Rohwert aus der Datei bleibt
        $st.ThemeChanged = ($themeNew -ne $themeOld)
        $st.ThemeText = $(if ($st.ThemeChanged) { "$($c.cmbTheme.SelectedItem.Content)" } else { '' })
        Set-HUProp $S.ui 'theme' $(if ($st.ThemeChanged) { $themeNew } else { $themeRaw })
        try { if ($c.cmbPsHost.SelectedItem) { Set-HUPsHostSetting "$($c.cmbPsHost.SelectedItem.Tag)" } } catch { Write-HULogWarn "PowerShell beim Start nicht gespeichert: $($_.Exception.Message)" }
        Set-HUProp $S.ui 'secretWarnDays' $wd
        Set-HUProp $S.ui 'checkSecretsOnStart' ([bool]$c.chkSecretCheckStart.IsChecked)
        Set-HUProp $S.ui 'author' $c.txtAuthor.Text.Trim()
        Set-HUProp $S.ui 'backupPath' $c.txtBackupPath.Text.Trim()
        Set-HUProp $S.ui 'setupPath' $c.txtSetupPath.Text.Trim()
        $bk = 30; if (-not [int]::TryParse($c.txtBackupKeep.Text.Trim(), [ref]$bk) -or $bk -lt 1) { $bk = 30 }
        Set-HUProp $S.ui 'backupKeep' $bk
        $bd = 365; if (-not [int]::TryParse($c.txtBackupDays.Text.Trim(), [ref]$bd) -or $bd -lt 0) { $bd = 365 }
        Set-HUProp $S.ui 'backupMaxDays' $bd
        Set-HUProp $S.ui 'backupDaily' ([bool]$c.chkBackupDaily.IsChecked)
        Set-HUProp $S.ui 'wingetSource' $(if ($c.cmbWingetSource.SelectedItem) { "$($c.cmbWingetSource.SelectedItem)" } else { 'winget' })
        Set-HUProp $S.ui 'lockEnabled' ([bool]$c.chkLockEnabled.IsChecked)
        Set-HUProp $S.ui 'lockMinutes' $lm
        Set-HUProp $S.ui 'lockOnStart' ([bool]$c.chkLockOnStart.IsChecked)
        Set-HUProp $S.ui 'checkUpdatesOnStart' ([bool]$c.chkCheckOnStart.IsChecked)
        Set-HUProp $S.logging 'logLevel' "$($c.cmbLogLevel.SelectedItem.Tag)"
        Set-HUProp $S.reporting 'outputPath' $c.txtReports.Text.Trim()
        if (-not (Save-HUSettings)) { Show-HUMessage 'settings.json konnte nicht gespeichert werden (Protokoll).' -Icon Error -Owner $w; return }

        # update.json (andere Schluessel bleiben)
        try {
            $u = if ($uRaw) { $uRaw } else { [pscustomobject]@{} }
            Set-HUProp $u 'Channel' "$($c.cmbChannel.SelectedItem.Tag)"
            if ($c.chkRequireSig.IsChecked) { if ($u.PSObject.Properties['AllowUnsigned']) { $u.PSObject.Properties.Remove('AllowUnsigned') } } else { Set-HUProp $u 'AllowUnsigned' $true }
            Write-HUJsonFile -Path (Join-Path $script:ConfigDir 'update.json') -Object $u -Depth 4
        } catch { Write-HULogWarn "update.json: $($_.Exception.Message)" }
        # Kanal in der Kopfzeile sofort nachziehen
        try { Update-VersionDisplay } catch { }

        if ($c.cmbScale.SelectedItem) { Set-HUUiScale ([double]::Parse("$($c.cmbScale.SelectedItem.Tag)", [Globalization.CultureInfo]::InvariantCulture)) }

        # Module mit der neuen Datei neu laden
        $script:Settings = Initialize-HUSettingsDefaults (Import-TenantSettings -SettingsPath (Join-Path $script:AppRoot 'Config\settings.json'))
        $st.Saved = $true
        Write-HULogOK 'Einstellungen gespeichert.'
        $w.Close()
    })
    $c.btnCancel.Add_Click({ $w.Close() })
    $w.Add_Closing({ Save-HUDialogState $w 'SettingsWindow'; $script:AbDlg = $null })

    # Start-Reiter / Tenant
    & $refreshList -1
    $idx = 0
    if ($TenantKey) { for ($i = 0; $i -lt $st.Tenants.Count; $i++) { if ("$($st.Tenants[$i].key)" -eq $TenantKey) { $idx = $i } } }
    if ($st.Tenants.Count) { $st.Cur = -1; $c.lstTenants.SelectedIndex = $idx } else { $st.Cur = -1; & $tenantToForm }
    switch ($Tab) { 'Tenants' { $c.tabSettings.SelectedItem = $c.tabTenants } 'Update' { $c.tabSettings.SelectedItem = $c.tabUpdate } 'Sicherung' { $c.tabSettings.SelectedItem = $c.tabAppBackup } default { } }
    $c.txtSettingsInfo.Text = "Programmordner: $($script:AppRoot)"
    [void]$w.ShowDialog()
    # ein geaendertes Farbschema wirkt erst nach dem Neustart
    if ($st.Saved -and $st.ThemeChanged) {
        if ((Confirm-HU "Das Farbschema '$($st.ThemeText)' wirkt nach dem Neustart.`n`nJetzt neu starten?" 'Farbschema' -Owner $script:Window) -and (Test-HURestartAllowed)) { Restart-HUApp; return $false }
    }
    return ($st.Saved -or $st.SetupDone)
}
