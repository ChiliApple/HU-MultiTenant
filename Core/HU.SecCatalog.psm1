#Requires -Version 5.1
<#
.SYNOPSIS
    Sicherheitskatalog: Regeln, Sammler, Ausnahmen, Sollwerte und Verlauf. Nur lesend.
.DESCRIPTION
    Drei Schichten:
      1. Sammler  (Get-HUSecFact)       - ruft Graph ab, merkt sich je Lauf, liefert Grund-Code statt leerer Listen
      2. Regeln   ($script:HUSecRules)  - reine Funktionen auf den abgerufenen Daten
      3. Lauf     (Invoke-HUSecCatalog) - Rechte/Lizenz vorab pruefen, Regeln auswerten, Ausnahmen anwenden
    Status: OK, Abweichung, Ausnahme, NichtPruefbar (Grund: Recht, Lizenz, Technisch, Manuell, NichtAnwendbar), Fehler, Info.
    Handpruefung (Regeln mit Manual = $true): nicht per Graph pruefbar; von Hand bestaetigt = Info/Handgeprueft (12 Monate),
    sonst NichtPruefbar/Manuell. Zaehlt nicht zur Ampel und nicht zur Abdeckung.
    Ein Fehler beim Abruf ergibt nie OK. Gespeichert werden nur Zahlen und Status, keine Namen oder IDs von Personen.
.NOTES
    Zielmaschine: der PC, auf dem HU-MultiTenant laeuft. Ablage: %APPDATA%\HU-MultiTenant\katalog\
#>

# ============================================================================
# Ablage
# ============================================================================
function Get-HUSecPath {
    $p = Join-Path (Join-Path $env:APPDATA 'HU-MultiTenant') 'katalog'
    if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
    return $p
}

function Write-HUSecJson([string]$Path, $Object) {
    $json = $Object | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding $false))
}

function Read-HUSecJson([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

# ============================================================================
# Sammler
# ============================================================================
# Einziger Netzwerk-Zugriff des Katalogs (in Tests ersetzbar). Wirft bei Fehlern; Statuscode steht in Exception.Data.
function Invoke-HUSecFetch {
    param([string]$TenantKey, $Settings, [string]$Endpoint, [switch]$All, [switch]$Beta)
    # Beta nur, wo v1.0 nachweislich Eintraege auslaesst (Conditional Access: eine Richtlinie fehlte in v1.0, in beta vorhanden)
    if ($All) { return @(Get-HUIntuneGraphAll -TenantKey $TenantKey -Settings $Settings -Endpoint $Endpoint -V1:(-not $Beta)) }
    return (Invoke-HUIntuneGraph -TenantKey $TenantKey -Settings $Settings -Endpoint $Endpoint -V1:(-not $Beta))
}

# Rechte des Tokens (roles-Claim); leer = unbekannt
function Get-HUSecTokenRoles([string]$TenantKey, $Settings) {
    try {
        # frisch holen: neu erteilte Rechte stehen sonst erst nach Ablauf des zwischengespeicherten Tokens im roles-Claim
        $tok = Get-GraphToken -TenantKey $TenantKey -Settings $Settings -ForceRefresh -ErrorAction Stop
        if ($tok) { return @(Get-TokenPermissions -Token $tok) }
    } catch { }
    return @()
}

# Anwendungsrechte auf Microsoft Graph, mit denen eine App den Tenant uebernehmen oder alle Daten lesen/aendern kann (A42)
$script:HUSecCriticalPerms = @(
    'RoleManagement.ReadWrite.Directory', 'AppRoleAssignment.ReadWrite.All', 'Application.ReadWrite.All', 'Directory.ReadWrite.All',
    'Domain.ReadWrite.All', 'Policy.ReadWrite.ConditionalAccess', 'Policy.ReadWrite.Authorization', 'User.ReadWrite.All',
    'UserAuthenticationMethod.ReadWrite.All', 'Group.ReadWrite.All', 'GroupMember.ReadWrite.All', 'Mail.ReadWrite', 'Mail.Send',
    'Files.ReadWrite.All', 'Sites.ReadWrite.All', 'Sites.FullControl.All', 'DeviceManagementConfiguration.ReadWrite.All',
    'DeviceManagementManagedDevices.PrivilegedOperations.All', 'DeviceManagementRBAC.ReadWrite.All',
    # lesend, aber alle Postfaecher bzw. alle Dateien (in Schulen mit Schuelerdaten) - Review 039
    'Mail.Read', 'Files.Read.All', 'Sites.Read.All'
)

# Abrufbare Daten: Schluessel -> Endpunkt, Recht, Lizenz
$script:HUSecFacts = @{
    ca     = @{ Custom = 'ca'; All = $true; Perms = @('Policy.Read.All'); Lic = 'P1' }
    authz  = @{ Ep = '/policies/authorizationPolicy'; All = $false; Perms = @('Policy.Read.All'); Lic = '' }
    # A21: das Feld blockMsolPowerShell liefert Graph nur mit Policy.ReadWrite.Authorization (Beobachtung aus dem Betrieb; in der Microsoft-Doku nicht ausdruecklich belegt)
    authzbl = @{ Ep = '/policies/authorizationPolicy'; All = $false; Perms = @('Policy.ReadWrite.Authorization'); Lic = ''; Manual = 'Feld ist nur mit dem weitreichenden Schreibrecht Policy.ReadWrite.Authorization lesbar, das der Katalog nicht anfordert - bitte im Entra Admin Center selbst pruefen' }
    secdef = @{ Ep = '/policies/identitySecurityDefaultsEnforcementPolicy'; All = $false; Perms = @('Policy.Read.All'); Lic = '' }
    ga     = @{ Ep = "/roleManagement/directory/roleAssignments?`$filter=roleDefinitionId%20eq%20'62e90394-69f5-4237-9190-012177145e10'&`$expand=principal"; All = $true; Perms = @('RoleManagement.Read.Directory'); Lic = '' }
    guests = @{ Ep = "/users?`$filter=userType%20eq%20'Guest'&`$select=id"; All = $true; Perms = @('User.Read.All'); Lic = '' }
    apps   = @{ Ep = "/applications?`$select=id,displayName,passwordCredentials,keyCredentials"; All = $true; Perms = @('Application.Read.All'); Lic = '' }
    compl  = @{ Ep = "/deviceManagement/deviceCompliancePolicies?`$expand=assignments"; All = $true; Perms = @('DeviceManagementConfiguration.Read.All'); Lic = '' }
    devs   = @{ Ep = "/deviceManagement/managedDevices?`$select=id,deviceName,userPrincipalName,complianceState,isEncrypted,operatingSystem,lastSyncDateTime"; All = $true; Perms = @('DeviceManagementManagedDevices.Read.All'); Lic = '' }
    reg    = @{ Ep = "/reports/authenticationMethods/userRegistrationDetails?`$filter=isAdmin%20eq%20true"; All = $true; Perms = @('AuditLog.Read.All'); Lic = 'P1' }
    guestsx = @{ Ep = "/users?`$filter=userType%20eq%20'Guest'&`$select=id,displayName,mail,createdDateTime,externalUserState,externalUserStateChangeDateTime"; All = $true; Perms = @('User.Read.All'); Lic = '' }
    adminact = @{ Custom = 'adminact'; Perms = @('RoleManagement.Read.Directory', 'User.Read.All', 'AuditLog.Read.All'); Lic = 'P1' }
    pwdset = @{ Ep = '/groupSettings'; All = $true; Perms = @('Group.Read.All'); Lic = '' }
    xtpart = @{ Ep = '/policies/crossTenantAccessPolicy/partners'; All = $true; Perms = @('Policy.Read.All'); Lic = '' }
    score  = @{ Ep = '/security/secureScores?$top=1'; All = $false; Perms = @('SecurityEvents.Read.All'); Lic = '' }
    disabled = @{ Ep = "/users?`$filter=accountEnabled%20eq%20false&`$select=id"; All = $true; Perms = @('User.Read.All'); Lic = '' }
    repset = @{ Ep = '/admin/reportSettings'; All = $false; Perms = @('ReportSettings.Read.All'); Lic = '' }
    spset  = @{ Ep = '/admin/sharepoint/settings'; All = $false; Perms = @('SharePointTenantSettings.Read.All'); Lic = '' }
    skus   = @{ Ep = '/subscribedSkus'; All = $true; Perms = @('Organization.Read.All'); Lic = '' }
    org    = @{ Ep = '/organization?$select=id,onPremisesSyncEnabled,onPremisesLastSyncDateTime'; All = $false; Perms = @('Organization.Read.All'); Lic = '' }
    authm  = @{ Ep = '/policies/authenticationMethodsPolicy'; All = $false; Perms = @('Policy.Read.All'); Lic = '' }
    acrp   = @{ Ep = '/policies/adminConsentRequestPolicy'; All = $false; Perms = @('Policy.Read.All'); Lic = '' }
    adminsync = @{ Custom = 'adminsync'; Perms = @('RoleManagement.Read.Directory', 'User.Read.All'); Lic = '' }
    syncerr = @{ Custom = 'syncerr'; Perms = @('User.Read.All', 'Group.Read.All'); Lic = '' }
    graphapps = @{ Custom = 'graphapps'; Perms = @('Application.Read.All'); Lic = '' }
    v1ex   = @{ Custom = 'v1ex'; Perms = @('Policy.Read.All', 'Group.Read.All'); Lic = 'P1' }
    nloc   = @{ Ep = '/identity/conditionalAccess/namedLocations'; All = $true; Perms = @('Policy.Read.All'); Lic = 'P1' }
    # Teams und Gruppen (2.3.0): M365-Gruppen mit Besitzern ($expand liefert hoechstens 20 Besitzer je Gruppe - reicht fuer "keiner" und "nur einer")
    m365grp = @{ Ep = "/groups?`$filter=groupTypes/any(c:c%20eq%20'Unified')&`$select=id,displayName,visibility,resourceProvisioningOptions&`$expand=owners(`$select=id,displayName)"; All = $true; Perms = @('Group.Read.All'); Lic = '' }
    grpguest = @{ Custom = 'grpguest'; Perms = @('Group.Read.All', 'User.Read.All'); Lic = '' }
    grpset = @{ Custom = 'grpset'; Perms = @('Group.Read.All'); Lic = '' }
    # Intune-Pruefpaket (2.3.0)
    dmset  = @{ Custom = 'dmset'; Perms = @('DeviceManagementConfiguration.Read.All'); Lic = '' }
    devcfg = @{ Ep = '/deviceManagement/deviceConfigurations?$expand=assignments'; All = $true; Perms = @('DeviceManagementConfiguration.Read.All'); Lic = '' }
    esec   = @{ Custom = 'esec'; Perms = @('DeviceManagementConfiguration.Read.All'); Lic = '' }
    mtd    = @{ Ep = '/deviceManagement/mobileThreatDefenseConnectors'; All = $true; Perms = @('DeviceManagementServiceConfig.Read.All'); Lic = '' }
    # K06: nur mit Entra ID P2 ueber Graph lesbar (Microsoft Learn; im Betrieb mit P1 bestaetigt: Graph verweigert wegen Lizenz) - ohne P2 kein Abruf
    riskyu = @{ Ep = "/identityProtection/riskyUsers?`$filter=riskState%20eq%20'atRisk'"; All = $true; Perms = @('IdentityRiskyUser.Read.All'); Lic = 'P2' }
    # Rest der Security Baseline (2.3.0)
    xtdef  = @{ Ep = '/policies/crossTenantAccessPolicy/default'; All = $false; Perms = @('Policy.Read.All'); Lic = '' }
    # A45: Zustimmungen fuer alle Benutzer lesen laut Microsoft Learn nur mit Directory.Read.All (kein schmaleres Leserecht fuer Apps)
    grants = @{ Custom = 'grants'; Perms = @('Directory.Read.All', 'Application.Read.All'); Lic = '' }
    # Konten, Lizenzen und Anmeldungen (2.3.0)
    usersx = @{ Ep = '/users?$select=id,displayName,userPrincipalName,accountEnabled,userType,createdDateTime,signInActivity,assignedLicenses,onPremisesSyncEnabled&$top=500'; All = $true; Perms = @('User.Read.All', 'AuditLog.Read.All'); Lic = 'P1' }
    k01grp = @{ Custom = 'k01grp'; Perms = @('Group.Read.All'); Lic = '' }
    signfail = @{ Custom = 'signfail'; Perms = @('AuditLog.Read.All'); Lic = 'P1' }
    signok = @{ Custom = 'signok'; Perms = @('AuditLog.Read.All'); Lic = 'P1' }
    # K07: Anmeldungen mit Risikostatus atRisk aus dem Anmeldeprotokoll - anders als K06 (riskyUsers) auch mit Entra ID P1 lesbar (live geprueft)
    signrisk = @{ Custom = 'signrisk'; Perms = @('AuditLog.Read.All'); Lic = 'P1' }
    alerts = @{ Ep = "/security/alerts_v2?`$filter=status%20eq%20'new'%20or%20status%20eq%20'inProgress'&`$top=999"; All = $true; Perms = @('SecurityAlert.Read.All'); Lic = '' }
    # Aenderungsprotokoll (L-Regeln): Entra-Ueberwachungsprotokoll der letzten 30 Tage, nur vier Kategorien (sonst tausende Eintraege)
    audits = @{ Custom = 'audits'; Perms = @('AuditLog.Read.All'); Lic = '' }
}

# Aenderungsprotokoll: Kategorien im Entra-Ueberwachungsprotokoll und Zuordnung der Ereignisse zur Art (Muster, weil Microsoft
# Namen mit Gedankenstrich und Leerzeichen am Ende liefert, z. B. "Update application - Certificates and secrets management ")
$script:HUSecAuditDays = 30
$script:HUSecGuidRx = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
$script:HUSecAuditCategories = @('RoleManagement', 'DirectoryManagement', 'ApplicationManagement', 'Policy')
$script:HUSecAuditKinds = @(
    @{ Kind = 'Rolle'; Label = 'Admin-Rolle vergeben'; Category = 'RoleManagement'; Match = '^Add (eligible |scoped )?member to role'; Skip = '(?i)activation' }
    # nur Eintraege aus dem gezielten Abruf (Fakt audits markiert sie mit __RoleGroup), nie beliebige Gruppenaenderungen
    @{ Kind = 'RolleGruppe'; Label = 'Admin-Rolle ueber Gruppe'; Category = 'GroupManagement'; Match = '^Add member to group$'; Skip = '' }
    @{ Kind = 'Domaene'; Label = 'Domaene oder Verbund'; Category = 'DirectoryManagement'; Match = '(?i)domain|federation'; Skip = '' }
    @{ Kind = 'Zugangsdaten'; Label = 'Zugangsdaten an App'; Category = 'ApplicationManagement'; Match = '(?i)certificates and secrets management|add service principal credentials'; Skip = '(?i)^(delete|remove)' }
    @{ Kind = 'AppRechte'; Label = 'App-Recht oder Zustimmung'; Category = 'ApplicationManagement'; Match = '(?i)^(add app role assignment to service principal|consent to application|add delegated permission grant)'; Skip = '' }
    @{ Kind = 'CA'; Label = 'Bedingter Zugriff'; Category = 'Policy'; Match = '(?i)conditional access policy|named location'; Skip = '' }
)

function New-HUSecContext {
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings)
    $ctx = [pscustomobject]@{ TenantKey = $TenantKey; Settings = $Settings; Cache = @{}; Roles = @(Get-HUSecTokenRoles $TenantKey $Settings); Plans = $null }
    # Lizenz aus subscribedSkus bestimmen (nicht aus Fehlertexten ableiten); unbekannt = $null
    $f = Get-HUSecFact -Ctx $ctx -Key 'skus' -SkipLicense
    if ($f.Ok) {
        $names = New-Object System.Collections.Generic.List[string]
        foreach ($sku in @($f.Data)) { foreach ($sp in @($sku.servicePlans)) { if ("$($sp.provisioningStatus)" -eq 'Success') { $names.Add("$($sp.servicePlanName)") } } }
        $ctx.Plans = $names.ToArray()
    }
    return $ctx
}

function Test-HUSecLicense($Ctx, [string]$Lic) {
    # $true/$false; unbekannt (Lizenzliste nicht lesbar) = $true, damit der Abruf entscheidet
    if (-not $Lic) { return $true }
    if ($null -eq $Ctx.Plans) { return $true }
    $p = @($Ctx.Plans)
    switch ($Lic) {
        'P1' { return [bool]($p -contains 'AAD_PREMIUM' -or $p -contains 'AAD_PREMIUM_P2') }
        'P2' { return [bool]($p -contains 'AAD_PREMIUM_P2') }
        default { return $true }
    }
}

# Abrufe aus mehreren Einzelaufrufen (nur lesend); jeder Fehler wirft und macht die Regel nicht pruefbar
# Fehler mit Klartext fuer die Anzeige (z.B. Obergrenzen) - wird nicht durch "Abruf fehlgeschlagen" ersetzt
function New-HUSecError([string]$Message) { $e = New-Object System.Exception($Message); $e.Data['HUSecMsg'] = $true; return $e }

# Viele GET-Abfragen gebuendelt (Graph JSON-Batching, je 20); Schluessel -> Antwort-Body, fehlende Schluessel = Fehler
function Invoke-HUSecBatch($Ctx, [hashtable]$Requests) {
    $tok = Get-GraphToken -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -ErrorAction Stop
    return (Invoke-GraphBatchGet -Token $tok -Requests $Requests)
}

# Intune-Sicherheitsrichtlinie einer Art vorhanden und zugewiesen; eine zugewiesene Sicherheits-Baseline zaehlt ersatzweise (Inhalt nicht einzeln geprueft)
function Get-HUSecEsecResult($List, [string]$Art, [string]$Label, [switch]$NoBaseline, [scriptblock]$Where = $null) {
    $all = @($List | Where-Object { $_ -and $_.Art -eq $Art })
    if ($Where) { $all = @($all | Where-Object $Where) }
    $on = @($all | Where-Object { $_.Zugewiesen })
    $off = $all.Count - $on.Count
    if ($on.Count) { return @{ Status = 'OK'; Count = $on.Count; Detail = "$($on.Count) zugewiesene $Label-Richtlinie(n): $(@($on | Select-Object -First 3 | ForEach-Object { $_.Name }) -join ', ')$(if ($on.Count -gt 3) { ' ...' })$(if ($off) { "; $off ohne Zuweisung" })" } }
    $bl = @($List | Where-Object { $_ -and $_.Art -eq 'Baseline' -and $_.Zugewiesen })
    if (-not $NoBaseline -and $bl.Count) { return @{ Status = 'OK'; Count = 0; Detail = "keine eigene $Label-Richtlinie, aber Sicherheits-Baseline zugewiesen ($($bl[0].Name)) - deren Inhalt wird nicht einzeln geprueft" } }
    return @{ Status = 'Abweichung'; Count = 0; Detail = $(if ($off) { "$off $Label-Richtlinie(n), aber keine zugewiesen" } else { "keine $Label-Richtlinie in Intune" }) }
}

# K01: aktive Mitglieds-Konten ohne erfolgreiche Anmeldung seit staleDays; Konten juenger als staleDays zaehlen nicht
function Get-HUSecK01($F, $B, [switch]$Items) {
    $lim = [datetime]::UtcNow.AddDays(-[int]$B.staleDays)
    $ids = if ($F.k01grp) { $F.k01grp.Ids } else { $null }
    $chk = @($F.usersx | Where-Object { $_ -and $_.accountEnabled -ne $false -and "$($_.userType)" -ne 'Guest' -and ($null -eq $ids -or $ids.Contains("$($_.id)".ToLowerInvariant())) })
    $stale = New-Object System.Collections.Generic.List[object]; $never = 0
    foreach ($u in $chk) {
        $cr = ConvertTo-HUSecUtc $u.createdDateTime
        if ($cr -and $cr -gt $lim) { continue }
        $s = $u.signInActivity
        $last = $null
        if ($s) { $last = ConvertTo-HUSecUtc $(if ($s.PSObject.Properties['lastSuccessfulSignInDateTime'] -and $s.lastSuccessfulSignInDateTime) { $s.lastSuccessfulSignInDateTime } else { $s.lastSignInDateTime }) }
        if ($last -and $last -gt $lim) { continue }
        if (-not $last) { $never++ }
        $stale.Add([pscustomobject]@{ Konto = "$($u.userPrincipalName)"; Name = "$($u.displayName)"; Erstellt = $(if ($cr) { $cr.ToString('yyyy-MM-dd') } else { '' }); LetzteAnmeldung = $(if ($last) { $last.ToString('yyyy-MM-dd') } else { 'nie' }); Lizenzen = @($u.assignedLicenses).Count; AusAD = $(if ($u.onPremisesSyncEnabled -eq $true) { 'ja' } else { 'nein' }) })
    }
    if ($Items) { return $stale.ToArray() }
    return [pscustomobject]@{ Checked = $chk.Count; Stale = $stale.Count; Never = $never }
}

# K05: erfolgreiche Anmeldungen aus nicht erlaubten Laendern, ohne die als Sollwert ausgenommenen Konten (Objekt-IDs)
# K07: Zeitraum in Tagen aus dem Sollwert, begrenzt auf 1 bis 30 (laenger bewahrt Entra das Anmeldeprotokoll nicht auf)
function Get-HUSecK07Days($Value) {
    $d = 0
    if (-not [int]::TryParse("$Value", [ref]$d)) { $d = 7 }
    if ($d -lt 1) { $d = 1 }
    if ($d -gt 30) { $d = 30 }
    return $d
}

# K07: Einstufung einer riskanten Anmeldung nach dem Fehlercode.
#   Erfolg   = 0
#   Gestoppt = Kennwort angenommen, Anmeldung erst danach aufgehalten: MFA verlangt (50072, 50074, 50076, 50079, 50158),
#              bedingter Zugriff (53000 bis 53004; greift laut Microsoft erst nach dem ersten Faktor), Kennwort abgelaufen (50055),
#              Rueckfrage "Angemeldet bleiben?" (50140, kommt erst nach der Anmeldung)
#   Abgewehrt = alles andere (falsches Kennwort, gesperrtes Konto ...)
# Quellen: https://learn.microsoft.com/en-us/entra/identity-platform/reference-error-codes
#          https://learn.microsoft.com/en-us/entra/identity/conditional-access/overview
$script:HUSecK07Stopped = @(50055, 50072, 50074, 50076, 50079, 50140, 50158, 53000, 53001, 53002, 53003, 53004)
function Get-HUSecK07Kind($SignIn) {
    $c = -1
    if (-not [int]::TryParse("$($SignIn.status.errorCode)", [ref]$c)) { return 'Abgewehrt' }
    if ($c -eq 0) { return 'Erfolg' }
    if ($script:HUSecK07Stopped -contains $c) { return 'Gestoppt' }
    return 'Abgewehrt'
}

# K07: Anmeldungen je Konto zusammengefasst (Konto = userId, sonst Anmeldename). Counted = Konto zaehlt als Abweichung.
function Get-HUSecK07($F) {
    foreach ($g in @($F.signrisk | Where-Object { $_ } | Group-Object { if ("$($_.userId)") { "$($_.userId)".ToLowerInvariant() } else { "$($_.userPrincipalName)".ToLowerInvariant() } })) {
        $kinds = @($g.Group | ForEach-Object { Get-HUSecK07Kind $_ })
        $ok = @($kinds | Where-Object { $_ -eq 'Erfolg' }).Count
        $st = @($kinds | Where-Object { $_ -eq 'Gestoppt' }).Count
        # neuestes zaehlendes Ereignis (erfolgreich oder gestoppt) - fuer Teams-Meldung und Ausnahmen (gleitender Zeitraum);
        # zaehlt eines ohne lesbare Zeit, gilt es als jetzt (sonst bliebe es fuer Teams-Meldung und Ausnahme unsichtbar)
        $hot = @(for ($i = 0; $i -lt $g.Group.Count; $i++) { if ($kinds[$i] -ne 'Abgewehrt') { ConvertTo-HUSecUtc $g.Group[$i].createdDateTime } }) | Where-Object { $_ } | Sort-Object
        $ts = @($g.Group | ForEach-Object { ConvertTo-HUSecUtc $_.createdDateTime } | Where-Object { $_ } | Sort-Object)
        [pscustomobject]@{ First = $g.Group[0]; Rows = @($g.Group); Total = $g.Count; Ok = $ok; Stopped = $st; Blocked = ($g.Count - $ok - $st)
            Counted = [bool]($ok + $st); Latest = $(if (@($hot).Count) { @($hot)[-1] } elseif ($ok + $st) { [datetime]::UtcNow } else { $null }); Times = $ts }
    }
}

function Get-HUSecK05($F, $B) {
    $ok = @(@($B.countries) | ForEach-Object { "$_".ToUpperInvariant() })
    $skip = @(@($B.accounts) | ForEach-Object { "$_".ToLowerInvariant() })
    return @($F.signok | Where-Object { $_ -and "$($_.location.countryOrRegion)" -and $ok -notcontains "$($_.location.countryOrRegion)".ToUpperInvariant() -and $skip -notcontains "$($_.userId)".ToLowerInvariant() })
}

# Delegierte Rechte, mit denen eine App im Namen JEDES Benutzers Postfaecher, Dateien oder das Verzeichnis lesen bzw. aendern kann (A45)
$script:HUSecCriticalScopes = @('Mail.Read', 'Mail.ReadWrite', 'Mail.Send', 'Mail.Read.Shared', 'Mail.ReadWrite.Shared', 'MailboxSettings.ReadWrite', 'Calendars.ReadWrite',
    'Files.Read.All', 'Files.ReadWrite.All', 'Sites.Read.All', 'Sites.ReadWrite.All', 'Sites.FullControl.All', 'Notes.ReadWrite.All',
    'Directory.ReadWrite.All', 'Directory.AccessAsUser.All', 'User.ReadWrite.All', 'Group.ReadWrite.All', 'GroupMember.ReadWrite.All', 'RoleManagement.ReadWrite.Directory',
    'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All', 'Policy.ReadWrite.ConditionalAccess', 'UserAuthenticationMethod.ReadWrite.All',
    'full_access_as_user', 'EWS.AccessAsUser.All', 'EAS.AccessAsUser.All', 'IMAP.AccessAsUser.All', 'POP.AccessAsUser.All', 'SMTP.Send', 'Chat.ReadWrite', 'ChannelMessage.Read.All', 'DeviceManagementManagedDevices.PrivilegedOperations.All')

# Team oder reine M365-Gruppe (resourceProvisioningOptions enthaelt 'Team')
function Get-HUSecGrpKind($G) { if (@($G.resourceProvisioningOptions) -contains 'Team') { return 'Team' } return 'Gruppe' }

function Get-HUSecCustomFact {
    param([Parameter(Mandatory)]$Ctx, [Parameter(Mandatory)][string]$Name)
    switch ($Name) {
        'adminact' {
            # Konten mit aktiver Verzeichnisrolle: direkt und ueber rollenzuweisbare Gruppen (eine Ebene, keine Verschachtelung moeglich).
            # Anmeldedaten per Massenabruf (/users mit signInActivity, seitenweise) statt Einzelabfragen - signInActivity ist stark gedrosselt (Review 037 B7/B8).
            $asg = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/roleManagement/directory/roleAssignments?$expand=principal' -All)
            $via = @{}; $ext = @{}; $sps = New-Object System.Collections.Generic.List[string]
            foreach ($x in $asg) {
                $t = "$($x.principal.'@odata.type')"; $prin = "$($x.principalId)".ToLowerInvariant()
                if (-not $prin) { continue }
                if ($t -like '*user') { if (-not $via.ContainsKey($prin)) { $via[$prin] = '' } }
                elseif ($t -like '*group') {
                    # Gruppen eines Partners (z. B. AdminAgents eines Dienstleisters, Partnerzugriff) liegen im fremden Tenant: Mitglieder geben 404.
                    # Dann die Gruppe nennen und nicht bewerten, statt die ganze Regel abzubrechen (live 17.11.2026 bei drei Tenants).
                    # Rollen je Partner-Gruppe sammeln (Anzeige, Pruefung 2.6.18 B4); die Gruppe nur einmal abfragen
                    $rid = "$($x.roleDefinitionId)".ToLowerInvariant()
                    if ($ext.ContainsKey($prin)) { if ($rid -and $ext[$prin].roles -notcontains $rid) { $ext[$prin].roles.Add($rid) }; continue }
                    $mem = $null
                    try { $mem = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups/$prin/members/microsoft.graph.user?`$select=id" -All) }
                    catch { $code = 0; try { $code = [int]$_.Exception.Data['StatusCode'] } catch { }; if ($code -ne 404) { throw } }
                    if ($null -eq $mem) {
                        $ext[$prin] = @{ name = "$($x.principal.displayName)"; roles = (New-Object System.Collections.Generic.List[string]) }
                        if ($rid) { $ext[$prin].roles.Add($rid) }
                        continue
                    }
                    foreach ($m in $mem) {
                        $mid = "$($m.id)".ToLowerInvariant(); if ($mid -and -not $via.ContainsKey($mid)) { $via[$mid] = "$($x.principal.displayName)" }
                    }
                }
                elseif ($t -like '*servicePrincipal') { if (-not $sps.Contains($prin)) { $sps.Add($prin) } }
            }
            if ($via.Count -gt 300) { throw (New-HUSecError 'mehr als 300 Konten mit Admin-Rolle - zu viele fuer diese Pruefung') }
            if ($via.Count) {
                foreach ($u in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/users?$select=id,userPrincipalName,accountEnabled,createdDateTime,signInActivity&$top=500' -All)) {
                    $id = "$($u.id)".ToLowerInvariant()
                    if (-not $via.ContainsKey($id)) { continue }
                    $s = $u.signInActivity
                    [pscustomobject]@{ kind = 'user'; id = $id; upn = "$($u.userPrincipalName)"
                        enabled = $(if ($u.PSObject.Properties['accountEnabled'] -and $null -ne $u.accountEnabled) { [bool]$u.accountEnabled } else { $true })   # fehlt = aktiv (fail-closed)
                        created = $u.createdDateTime; lastOk = $(if ($s) { $s.lastSuccessfulSignInDateTime }); lastAny = $(if ($s) { $s.lastSignInDateTime }); group = $via[$id] }
                }
            }
            foreach ($sp in $sps) { [pscustomobject]@{ kind = 'sp'; id = $sp } }
            foreach ($g in $ext.Keys) { [pscustomobject]@{ kind = 'extgroup'; id = $g; name = $ext[$g].name; roles = @($ext[$g].roles) } }
        }
        'ca' {
            # v1.0 fuehrt; beta wird nur zum Abgleich der Ids gelesen. Fehlt eine Richtlinie in v1.0 (in einem Tenant beobachtet, Ursache unklar), kommt sie aus beta dazu und wird markiert. Schlaegt beta fehl, gilt nur v1.0.
            $v1 = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/identity/conditionalAccess/policies' -All)
            $bt = @(); try { $bt = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/identity/conditionalAccess/policies' -All -Beta) } catch { $bt = @() }
            $have = @{}; foreach ($p in $v1) { $have["$($p.id)"] = $true }
            $extra = @($bt | Where-Object { $_ -and "$($_.id)" -and -not $have.ContainsKey("$($_.id)") })
            foreach ($e in $extra) { $e | Add-Member -NotePropertyName __OnlyBeta -NotePropertyValue $true -Force }
            $v1
            $extra
        }
        'v1ex' {
            # V1: je zaehlende Richtlinie die wirksam ausgenommenen Benutzer (direkt + transitiv ueber Gruppen, nur Benutzer).
            # Platzhalter (GuestsOrExternalUsers, None, All) und Rollen zaehlen nicht; geloeschte Gruppe (404) = leer; sonstiger Fehler = nicht aufloesbar.
            $ca = Get-HUSecFact -Ctx $Ctx -Key 'ca'
            if (-not $ca.Ok) { $ex = New-Object System.Exception("Richtlinien nicht lesbar: $($ca.Detail)"); $ex.Data['StatusCode'] = $(if ($ca.Reason -eq 'Recht') { 403 } else { 500 }); throw $ex }
            $grp = @{}
            foreach ($pol in @($ca.Data | Where-Object { Test-HUSecCaHitsBreakGlass $_ })) {
                $users = New-Object System.Collections.Generic.HashSet[string]
                foreach ($u in @($pol.conditions.users.excludeUsers | Where-Object { $_ -and "$_" -notin 'GuestsOrExternalUsers', 'None', 'All' })) { [void]$users.Add("$u".ToLowerInvariant()) }
                $bad = 0; $gcount = 0
                foreach ($g in @($pol.conditions.users.excludeGroups | Where-Object { $_ })) {
                    $gid = "$g".ToLowerInvariant(); $gcount++
                    if (-not $grp.ContainsKey($gid)) {
                        try { $grp[$gid] = @(@(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups/$gid/transitiveMembers/microsoft.graph.user?`$select=id" -All) | ForEach-Object { "$($_.id)".ToLowerInvariant() }) }
                        catch { $code = 0; try { $code = [int]$_.Exception.Data['StatusCode'] } catch { }; $grp[$gid] = $(if ($code -eq 404) { @() } else { $null }) }
                    }
                    if ($null -eq $grp[$gid]) { $bad++ } else { foreach ($m in $grp[$gid]) { [void]$users.Add($m) } }
                }
                [pscustomobject]@{ id = "$($pol.id)"; name = "$($pol.displayName)"; all = (Test-HUSecCaTargetsAll $pol); roles = @($pol.conditions.users.includeRoles | Where-Object { $_ }).Count
                    users = @($users); groups = $gcount; badGroups = $bad; exRoles = @($pol.conditions.users.excludeRoles | Where-Object { $_ }).Count
                    exU = @($pol.conditions.users.excludeUsers | Where-Object { $_ -and "$_" -notin 'GuestsOrExternalUsers', 'None', 'All' }); exG = @($pol.conditions.users.excludeGroups | Where-Object { $_ }) }
            }
        }
        'adminsync' {
            # Benutzer mit aktiver Verzeichnisrolle (direkt oder ueber rollenzuweisbare Gruppe) und ob das Konto aus dem lokalen AD synchronisiert wird
            $asg = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/roleManagement/directory/roleAssignments?$expand=principal' -All)
            $defs = @{}
            foreach ($d in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/roleManagement/directory/roleDefinitions?$select=id,displayName' -All)) { $defs["$($d.id)"] = "$($d.displayName)" }
            $roles = @{}
            $add = { param($id, $rn) if (-not $roles.ContainsKey($id)) { $roles[$id] = New-Object System.Collections.Generic.List[string] }; if (-not $roles[$id].Contains($rn)) { $roles[$id].Add($rn) } }
            $gm = @{}
            foreach ($a in @($asg | Where-Object { "$($_.principalId)" })) {
                $t = "$($a.principal.'@odata.type')"; $id = "$($a.principalId)".ToLowerInvariant()
                $rn = if ($defs.ContainsKey("$($a.roleDefinitionId)")) { $defs["$($a.roleDefinitionId)"] } else { "$($a.roleDefinitionId)" }
                if ($t -like '*user') { & $add $id $rn }
                elseif ($t -like '*group') {
                    # Rolle ueber rollenzuweisbare Gruppe (eine Ebene, nicht verschachtelbar) - Mitglieder zaehlen wie direkte Rolleninhaber
                    if (-not $gm.ContainsKey($id)) { $gm[$id] = @(@(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups/$id/members/microsoft.graph.user?`$select=id" -All) | ForEach-Object { "$($_.id)".ToLowerInvariant() }) }
                    foreach ($m in $gm[$id]) { if ($m) { & $add $m "$rn (ueber Gruppe $($a.principal.displayName))" } }
                }
            }
            $ids = @($roles.Keys | Sort-Object)
            if ($ids.Count -gt 300) { throw (New-HUSecError 'mehr als 300 Konten mit Admin-Rolle - zu viele fuer diese Pruefung') }
            for ($i = 0; $i -lt $ids.Count; $i += 15) {
                $chunk = @($ids[$i..([math]::Min($i + 14, $ids.Count - 1))])
                $f = ($chunk | ForEach-Object { "'$_'" }) -join ','
                foreach ($u in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/users?`$filter=id%20in%20($f)&`$select=id,userPrincipalName,onPremisesSyncEnabled" -All)) {
                    [pscustomobject]@{ id = "$($u.id)"; upn = "$($u.userPrincipalName)"; synced = ("$($u.onPremisesSyncEnabled)" -match '^(?i)true$'); roles = (@($roles["$($u.id)"]) -join ', ') }
                }
            }
        }
        'grants' {
            # Delegierte Zustimmungen fuer alle Benutzer (consentType AllPrincipals); App- und API-Namen gebuendelt nachschlagen
            $gr = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/oauth2PermissionGrants?`$filter=consentType%20eq%20'AllPrincipals'" -All)
            $ids = @($gr | ForEach-Object { "$($_.clientId)"; "$($_.resourceId)" } | Where-Object { $_ -match '^[0-9a-fA-F-]{36}$' } | Sort-Object -Unique)
            $nm = @{}
            if ($ids.Count) {
                $req = @{}; foreach ($i in $ids) { $req[$i] = "/servicePrincipals/$($i)?`$select=displayName" }
                $res = Invoke-HUSecBatch $Ctx $req
                foreach ($i in $ids) { if ($res[$i]) { $nm[$i] = "$($res[$i].displayName)" } }
            }
            , @($gr | ForEach-Object { [pscustomobject]@{ client = "$($_.clientId)"; app = $(if ($nm[$_.clientId]) { $nm[$_.clientId] } else { "$($_.clientId)" }); api = $(if ($nm[$_.resourceId]) { $nm[$_.resourceId] } else { "$($_.resourceId)" }); scopes = @("$($_.scope)" -split '\s+' | Where-Object { $_ }) } })
        }
        'k01grp' {
            # K01: Mitglieder der als Sollwert hinterlegten Gruppen (auch verschachtelt); keine Gruppen = $null (alle Konten)
            $bl = Get-HUSecBaseline -TenantKey $Ctx.TenantKey -Rules (Get-HUSecRules)
            $gs = @(@($bl.Values['K01'].groups) | Where-Object { "$_" })
            if (-not $gs.Count) { return [pscustomobject]@{ Groups = 0; Ids = $null } }
            $ids = New-Object System.Collections.Generic.HashSet[string]
            foreach ($g in $gs) {
                foreach ($m in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups/$g/transitiveMembers/microsoft.graph.user?`$select=id&`$top=999" -All)) { [void]$ids.Add("$($m.id)".ToLowerInvariant()) }
            }
            [pscustomobject]@{ Groups = $gs.Count; Ids = $ids }
        }
        { $_ -in 'signfail', 'signok' } {
            # Anmeldeprotokoll der letzten 24 Stunden, nur falsche Kennwoerter (50126) bzw. nur erfolgreiche (0) - Graph filtert errorCode nur mit eq
            $since = [datetime]::UtcNow.AddHours(-24).ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
            $code = if ($Name -eq 'signfail') { 50126 } else { 0 }
            , @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/auditLogs/signIns?`$filter=createdDateTime%20ge%20$since%20and%20status/errorCode%20eq%20$code&`$top=1000" -All)
        }
        'signrisk' {
            # K07: Anmeldeprotokoll, nur Anmeldungen mit Risikostatus atRisk oder confirmedCompromised (Filter mit or live geprueft). Stufe und Grund (riskLevel..., riskDetail) liefert Graph ohne P2 als
            # "hidden", die Erkennungsart (riskEventTypes_v2) kommt auch mit P1. Enthalten sind nur interaktive Anmeldungen.
            # Zeitraum = Sollwert K07 days (1 bis 30, Standard 7): 30 Tage dauerten live 25 bis 45 Sekunden je Tenant, 7 Tage rund 8.
            # Quelle: https://learn.microsoft.com/en-us/graph/api/resources/signin?view=graph-rest-1.0
            $bl = Get-HUSecBaseline -TenantKey $Ctx.TenantKey -Rules (Get-HUSecRules)
            $days = Get-HUSecK07Days $bl.Values['K07'].days
            $since = [datetime]::UtcNow.AddDays(-$days).ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
            , @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/auditLogs/signIns?`$filter=createdDateTime%20ge%20$since%20and%20(riskState%20eq%20'atRisk'%20or%20riskState%20eq%20'confirmedCompromised')&`$top=1000" -All)
        }
        'audits' {
            # Je Kategorie ein gefilterter Abruf (ohne Filter rund 7.700 Eintraege in 30 Tagen bei einem kleinen Tenant; Gesamtabruf lief in 429)
            $since = [datetime]::UtcNow.AddDays(-$script:HUSecAuditDays).ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture)
            $rows = New-Object System.Collections.Generic.List[object]
            foreach ($cat in $script:HUSecAuditCategories) {
                foreach ($x in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/auditLogs/directoryAudits?`$filter=activityDateTime%20ge%20$since%20and%20category%20eq%20'$cat'&`$top=999" -All)) { if ($x) { $rows.Add($x) } }
            }
            # Aufnahmen in rollenzuweisbare Gruppen sind ein ueblicher Weg zu einer Admin-Rolle (Pruefung 2.6.17 B4). Alle Gruppenaenderungen
            # zu lesen waere in Schulen mit vielen Klassen-Teams zu viel; deshalb erst die (wenigen) rollenzuweisbaren Gruppen holen und dann
            # gezielt nach Aufnahmen in genau diese fragen, bis zu 15 Gruppen je Abruf (Filter live geprueft 17.11.2026).
            # Ohne solche Gruppen kein weiterer Abruf. Fehler: nur L01 wird nicht pruefbar (RoleGroupError), L02-L05 bleiben.
            $rgN = 0; $rgErr = ''
            try {
                $rg = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups?`$filter=isAssignableToRole%20eq%20true&`$select=id,displayName" -All | Where-Object { $_ -and "$($_.id)" })
                $rgN = $rg.Count
                for ($i = 0; $i -lt $rg.Count; $i += 15) {
                    $chunk = @($rg[$i..([Math]::Min($i + 14, $rg.Count - 1))])
                    $any = @($chunk | ForEach-Object { "t/id eq '$("$($_.id)" -replace "'", '')'" }) -join ' or '
                    $flt = "activityDateTime ge $since and category eq 'GroupManagement' and activityDisplayName eq 'Add member to group' and targetResources/any(t:$any)"
                    foreach ($x in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint ("/auditLogs/directoryAudits?`$filter=" + [uri]::EscapeDataString($flt) + "&`$top=999") -All)) {
                        if ($x) { $x | Add-Member -NotePropertyName __RoleGroup -NotePropertyValue $true -Force; $rows.Add($x) }
                    }
                }
            }
            catch {
                $code = 0; try { $code = [int]$_.Exception.Data['StatusCode'] } catch { }
                $rgErr = $(if ($code) { "HTTP $code" } else { 'Abruf fehlgeschlagen' })
            }
            # eigene App: deren Eintraege (Zertifikat erneuern, Muster uebertragen) werden gekennzeichnet und nicht mitgezaehlt.
            # Microsoft traegt bei Zertifikats-Ereignissen oft keine appId ein, nur servicePrincipalId und Namen (live geprueft) -
            # deshalb auch den eigenen Dienstprinzipal bestimmen (fehlt das Recht, bleibt es bei der appId).
            # Bewusst nur der AUSLOESER zaehlt, nicht die eigene App als Ziel: ein fremdes Secret an dieser App muss sichtbar bleiben.
            $own = ''; $ownSp = ''
            try { $t = @($Ctx.Settings.tenants | Where-Object { $_.key -eq $Ctx.TenantKey })[0]; if ($t) { $own = "$($t.appId)".ToLowerInvariant() } } catch { }
            if ($own) {
                try { $ownSp = "$(@(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/servicePrincipals?`$filter=appId%20eq%20'$own'&`$select=id" -All)[0].id)".ToLowerInvariant() } catch { }
            }
            # Aufbewahrung laut Microsoft Learn: Entra ID Free 7 Tage, P1/P2 30 Tage (Lizenz unbekannt = 30)
            # https://learn.microsoft.com/en-us/entra/identity/monitoring-health/reference-reports-data-retention
            $days = if (Test-HUSecLicense $Ctx 'P1') { $script:HUSecAuditDays } else { 7 }
            [pscustomobject]@{ Rows = $rows.ToArray(); OwnAppId = $own; OwnSpId = $ownSp; Days = $days; RoleGroups = $rgN; RoleGroupError = $rgErr }
        }
        'dmset' {
            # Compliance-Grundeinstellungen (deviceManagement.settings): v1.0 mit $select lieferte im Test nichts - der Reihe nach versuchen
            $got = $null
            foreach ($try in @(@{ Ep = '/deviceManagement?$select=settings'; Beta = $false }, @{ Ep = '/deviceManagement'; Beta = $false }, @{ Ep = '/deviceManagement?$select=settings'; Beta = $true }, @{ Ep = '/deviceManagement'; Beta = $true })) {
                try { $r = Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint $try.Ep -Beta:$try.Beta } catch { continue }
                if ($r -and $r.PSObject.Properties['settings'] -and $r.settings -and $r.settings.PSObject.Properties['secureByDefault']) { $got = $r; break }
            }
            if (-not $got) { return [pscustomobject]@{ Manual = $true } }
            $got
        }
        'esec' {
            # Sicherheitsrichtlinien aus Intune je Art: Endpoint-Sicherheit (Einstellungskatalog, beta), alte Endpoint-Sicherheits-Vorlagen
            # (intents, beta) und Konfigurationsprofile "Endpoint Protection" (v1.0). Sicherheits-Baselines werden mitgefuehrt (Art Baseline).
            $list = New-Object System.Collections.Generic.List[object]
            $fam = @{ endpointSecurityAntivirus = 'Antivirus'; endpointSecurityDiskEncryption = 'DiskEncryption'; endpointSecurityFirewall = 'Firewall'
                endpointSecurityEndpointDetectionAndResponse = 'EDR'; endpointSecurityAttackSurfaceReduction = 'ASR'; endpointSecurityAccountProtection = 'AccountProtection'; baseline = 'Baseline' }
            foreach ($p in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/deviceManagement/configurationPolicies?$select=id,name,platforms,templateReference,isAssigned' -All -Beta)) {
                $f = "$($p.templateReference.templateFamily)"
                if ($fam.ContainsKey($f)) { $list.Add([pscustomobject]@{ Name = "$($p.name)"; Art = $fam[$f]; Vorlage = "$($p.templateReference.templateDisplayName)"; Quelle = 'Endpoint-Sicherheit'; Zugewiesen = [bool]$p.isAssigned }) }
            }
            # alte Vorlagen (vor dem Einstellungskatalog): Art ueber den Untertyp der Vorlage
            $sub = @{ antivirus = 'Antivirus'; diskEncryption = 'DiskEncryption'; firewall = 'Firewall'; endpointDetectionReponse = 'EDR'; attackSurfaceReduction = 'ASR'; accountProtection = 'AccountProtection' }
            $tpl = @{}
            try { foreach ($t in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/deviceManagement/templates?$select=id,displayName,templateType,templateSubtype' -All -Beta)) { $tpl["$($t.id)"] = $t } } catch { }
            try {
                foreach ($i in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/deviceManagement/intents?$select=id,displayName,templateId,isAssigned' -All -Beta)) {
                    $t = $tpl["$($i.templateId)"]; if (-not $t) { continue }
                    $a = if ($sub.ContainsKey("$($t.templateSubtype)")) { $sub["$($t.templateSubtype)"] } elseif ("$($t.templateType)" -like '*securityBaseline*' -or "$($t.templateType)" -like '*Baseline') { 'Baseline' } else { '' }
                    if ($a) { $list.Add([pscustomobject]@{ Name = "$($i.displayName)"; Art = $a; Vorlage = "$($t.displayName)"; Quelle = 'Vorlage (alt)'; Zugewiesen = [bool]$i.isAssigned }) }
                }
            } catch { }
            # Konfigurationsprofile Endpoint Protection: BitLocker und Firewall
            $dc = Get-HUSecFact -Ctx $Ctx -Key 'devcfg'
            if ($dc.Ok) {
                foreach ($c in @($dc.Data | Where-Object { "$($_.'@odata.type')" -eq '#microsoft.graph.windows10EndpointProtectionConfiguration' })) {
                    $as = [bool]@($c.assignments).Count
                    if ($c.bitLockerEncryptDevice -eq $true) { $list.Add([pscustomobject]@{ Name = "$($c.displayName)"; Art = 'DiskEncryption'; Vorlage = 'Endpoint Protection'; Quelle = 'Konfigurationsprofil'; Zugewiesen = $as }) }
                    if (@('firewallProfileDomain', 'firewallProfilePrivate', 'firewallProfilePublic' | Where-Object { $c.PSObject.Properties[$_] -and "$($c.$_.firewallEnabled)" -eq 'allowed' }).Count) {
                        $list.Add([pscustomobject]@{ Name = "$($c.displayName)"; Art = 'Firewall'; Vorlage = 'Endpoint Protection'; Quelle = 'Konfigurationsprofil'; Zugewiesen = $as })
                    }
                }
            }
            , $list.ToArray()
        }
        'grpset' {
            # Einstellungen fuer M365-Gruppen (Vorlage Group.Unified laut Microsoft Learn); fehlt das Objekt, gelten die Microsoft-Standardwerte
            $o = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint '/groupSettings' -All | Where-Object { "$($_.templateId)" -eq '62375ab9-6b52-47ed-826b-58e47e0e304b' -or "$($_.displayName)" -eq 'Group.Unified' }) | Select-Object -First 1
            $v = @{}; if ($o) { foreach ($x in @($o.values)) { $v["$($x.name)"] = "$($x.value)" } }
            $gid = "$($v['GroupCreationAllowedGroupId'])".Trim(); $gname = ''
            if ($gid -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
                try { $g = Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/groups/$($gid)?`$select=displayName"; $gname = "$($g.displayName)" } catch { $gname = '' }
                if (-not $gname) { $gname = '(Gruppe nicht gefunden)' }
            }
            [pscustomobject]@{ Present = [bool]$o; Values = $v; GroupId = $gid; GroupName = $gname }
        }
        'grpguest' {
            # Gaeste in M365-Gruppen und Teams: Mitglieder je Gruppe lesen und mit den Gastkonten abgleichen
            # (memberOf je Gast braeuchte Directory.Read.All - das breite Recht fordert der Katalog nicht an)
            $gx = Get-HUSecFact -Ctx $Ctx -Key 'guestsx'
            if (-not $gx.Ok) { throw (New-HUSecError "Gastkonten nicht lesbar: $($gx.Detail)") }
            $gmap = @{}; foreach ($u in @($gx.Data | Where-Object { $_ })) { $gmap["$($u.id)".ToLowerInvariant()] = $u }
            $list = New-Object System.Collections.Generic.List[object]; $fail = 0; $groups = @()
            if ($gmap.Count) {
                $gr = Get-HUSecFact -Ctx $Ctx -Key 'm365grp'
                if (-not $gr.Ok) { throw (New-HUSecError "Gruppen nicht lesbar: $($gr.Detail)") }
                $groups = @($gr.Data | Where-Object { $_ })
                if ($groups.Count -gt 5000) { throw (New-HUSecError 'mehr als 5000 Teams und Gruppen - zu viele fuer diese Pruefung') }
                # Mitglieder gebuendelt (je 20 Gruppen ein Abruf); Gruppen mit mehr als 999 Mitgliedern werden einzeln nachgelesen
                $req = @{}; foreach ($g in $groups) { $req["$($g.id)"] = "/groups/$($g.id)/members/microsoft.graph.user?`$select=id&`$top=999" }
                $res = Invoke-HUSecBatch $Ctx $req
                foreach ($g in $groups) {
                    $body = $res["$($g.id)"]
                    if ($null -eq $body) { $fail++; continue }
                    $mem = @($body.value)
                    if ($body.PSObject.Properties['@odata.nextLink'] -and $body.'@odata.nextLink') {
                        try { $mem = @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint $req["$($g.id)"] -All) } catch { $fail++; continue }
                    }
                    foreach ($m in $mem) {
                        $u = $gmap["$($m.id)".ToLowerInvariant()]
                        if ($u) { $list.Add([pscustomobject]@{ Gast = "$($u.displayName)"; Mail = "$($u.mail)"; Gruppe = "$($g.displayName)"; Art = (Get-HUSecGrpKind $g); Sichtbarkeit = "$($g.visibility)" }) }
                    }
                }
            }
            [pscustomobject]@{ Guests = $gmap.Count; Groups = $groups.Count; Failed = $fail; Items = $list.ToArray() }
        }
        'syncerr' {
            # Benutzer und Gruppen mit Fehlern der Verzeichnissynchronisierung (Graph filtert die Sammlung nicht zuverlaessig - daher alle lesen, lokal filtern)
            foreach ($kind in @(@{ Ep = '/users?$select=id,userPrincipalName,onPremisesSyncEnabled,onPremisesProvisioningErrors&$top=999'; Typ = 'Benutzer' }, @{ Ep = '/groups?$select=id,displayName,onPremisesSyncEnabled,onPremisesProvisioningErrors&$top=999'; Typ = 'Gruppe' })) {
                foreach ($o in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint $kind.Ep -All)) {
                    $errs = @($o.onPremisesProvisioningErrors | Where-Object { $_ })
                    foreach ($e in $errs) {
                        [pscustomobject]@{ Typ = $kind.Typ; Name = $(if ($kind.Typ -eq 'Benutzer') { "$($o.userPrincipalName)" } else { "$($o.displayName)" }); Eigenschaft = "$($e.propertyCausingError)"; Wert = "$($e.value)"; Seit = "$($e.occurredDateTime)" }
                    }
                }
            }
        }
        'graphapps' {
            # Anwendungsrechte auf Microsoft Graph je Dienstprinzipal; die eigene App (Client-ID aus den Einstellungen) wird markiert
            $gsp = Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')?`$select=id,appRoles"
            if ($gsp -and $gsp.PSObject.Properties['value']) { $gsp = @($gsp.value) | Select-Object -First 1 }
            $names = @{}; foreach ($r in @($gsp.appRoles)) { $names["$($r.id)"] = "$($r.value)" }
            $own = ''
            try {
                $t = @($Ctx.Settings.tenants | Where-Object { "$($_.key)" -eq "$($Ctx.TenantKey)" }) | Select-Object -First 1
                if ($t -and "$($t.appId)") {
                    $osp = Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/servicePrincipals(appId='$($t.appId)')?`$select=id"
                    if ($osp -and $osp.PSObject.Properties['value']) { $osp = @($osp.value) | Select-Object -First 1 }
                    $own = "$($osp.id)"
                }
            } catch { $own = '' }
            foreach ($a in @(Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint "/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')/appRoleAssignedTo" -All)) {
                [pscustomobject]@{ principalId = "$($a.principalId)"; app = "$($a.principalDisplayName)"; perm = $(if ($names.ContainsKey("$($a.appRoleId)")) { $names["$($a.appRoleId)"] } else { "$($a.appRoleId)" }); own = ($own -and "$($a.principalId)" -eq $own) }
            }
        }
        default { throw "Unbekannter Abruf $Name" }
    }
}

# Ergebnis: Ok, Data, Reason (Recht|Lizenz|Technisch), Detail (kurz, ohne Personendaten)
function Get-HUSecFact {
    param([Parameter(Mandatory)]$Ctx, [Parameter(Mandatory)][string]$Key, [switch]$SkipLicense)
    if ($Ctx.Cache.ContainsKey($Key)) { return $Ctx.Cache[$Key] }
    $def = $script:HUSecFacts[$Key]
    $res = $null
    if (-not $def) {
        $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Technisch'; Detail = "Unbekannte Datenquelle $Key" }
    }
    else {
        $miss = @()
        if (@($Ctx.Roles).Count) { $miss = @($def.Perms | Where-Object { $Ctx.Roles -notcontains $_ }) }
        # Lizenz zuerst: ohne Lizenz ist die Pruefung auch mit Recht nicht moeglich (K06: sonst "? Recht" bei Tenants ohne P2)
        if (-not $SkipLicense -and -not (Test-HUSecLicense $Ctx $def.Lic)) {
            $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Lizenz'; Detail = "Lizenz fehlt: $($def.Lic)" }
        }
        elseif ($miss.Count) {
            if ($def.ContainsKey('Manual')) { $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Manuell'; Detail = "$($def.Manual)" } }
            else { $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Recht'; Detail = "Recht fehlt: $($miss -join ', ')" } }
        }
        else {
            try {
                if ($def.ContainsKey('Custom')) { $d = Get-HUSecCustomFact -Ctx $Ctx -Name $def.Custom }
                else { $d = Invoke-HUSecFetch -TenantKey $Ctx.TenantKey -Settings $Ctx.Settings -Endpoint $def.Ep -All:$def.All }
                # Einzelobjekt: manche Endpunkte liefern ein Objekt, andere eine Liste mit einem Eintrag
                if (-not $def.All -and $d -and $d.PSObject.Properties['value']) { $d = @($d.value) | Select-Object -First 1 }
                $res = [pscustomobject]@{ Ok = $true; Data = $d; Reason = ''; Detail = '' }
            }
            catch {
                $code = 0
                try { $code = [int]$_.Exception.Data['StatusCode'] } catch { }
                $em = "$($_.Exception.Message)"
                if ($code -eq 403 -and $em -match '(?i)licen|premium|P2|not.*entitled') { $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Lizenz'; Detail = 'Graph verweigert den Abruf wegen fehlender Lizenz (Entra ID P2)' } }
                elseif ($code -in 401, 403) { $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = 'Recht'; Detail = "HTTP $code (Recht oder Rolle fehlt)" } }
                else {
                    # kurze Fehlermeldung von Graph (ohne GUIDs, gekuerzt) - hilft bei HTTP 400 & Co.
                    $msg = ''
                    try { $msg = ("$($_.Exception.Message)" -replace '^[^:]*:\s*', '' -replace '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', '<id>' -replace '\s+', ' ').Trim(); if ($msg.Length -gt 110) { $msg = $msg.Substring(0, 110) + '...' } } catch { }
                    $det = $(if ($code) { "HTTP $code$(if ($msg) { ": $msg" })" } elseif ($_.Exception.Data['HUSecMsg']) { "$($_.Exception.Message)" } else { 'Abruf fehlgeschlagen oder unvollstaendig' })
                    # bekannte Anmeldefehler von Microsoft in Klartext (Dienst fehlt im Tenant, meist Microsoft-seitig)
                    $why = 'Technisch'
                    if ("$($_.Exception.Message)" -match 'AADSTS500011') { $why = 'Technisch'; $det = 'Secure Score im Tenant nicht verfuegbar (Dienst nicht bereitgestellt, AADSTS500011) - Secure Score einmal im Defender-Portal oeffnen, danach erneut pruefen' }
                    $res = [pscustomobject]@{ Ok = $false; Data = $null; Reason = $why; Detail = $det }
                }
            }
        }
    }
    $Ctx.Cache[$Key] = $res
    return $res
}

# ============================================================================
# Ergebnis
# ============================================================================
function New-HUSecResult {
    param($Rule, [string]$Tenant, [string]$Status, [string]$Reason = '', $Count = $null, [string]$Detail = '', [bool]$Complete = $true)
    [pscustomobject]@{
        RuleId = "$($Rule.Id)"; Area = "$($Rule.Area)"; Title = "$($Rule.Title)"; Sev = "$($Rule.Sev)"; Tenant = $Tenant
        Status = $Status; Reason = $Reason; Count = $Count; Detail = $Detail; Complete = $Complete; ExceptionId = ''
    }
}

# ============================================================================
# Sollwerte (Standard im Code, Ueberschreibung je Tenant in baseline.json)
# ============================================================================
$script:HUSecDefaults = @{
    A01 = @{ minEnabled = 1 }
    A08 = @{ min = 2; max = 4 }
    A09 = @{ allowedWithout = 2 }
    A19 = @{ warnDays = 30 }
    A26 = @{ maxAgeDays = 30 }
    A27 = @{ staleDays = 90 }
    A38 = @{ maxSyncAgeMinutes = 180 }
    V1  = @{ accounts = @() }
    A25 = @{ adminGroups = @(); maxUsers = 4 }
    A23 = @{ maxHours = 24 }
    A17 = @{ allowed = 'keine' }
    E03 = @{ maxPercent = 5 }
    E04 = @{ minPercent = 95 }
    E07 = @{ maxQualityDays = 7 }
    E12 = @{ staleDays = 30 }
    K01 = @{ staleDays = 180; groups = @() }
    K03 = @{ maxPercent = 95 }
    K04 = @{ maxFailed = 20 }
    K05 = @{ countries = @('AT', 'DE'); accounts = @() }
    K07 = @{ days = 7 }
    V5 = @{ policies = @() }
    A42 = @{ allowedApps = @() }
    # Katalog-weite Einstellungen: abgeschaltete Regeln (z. B. ohne P2-Lizenz)
    # statusOnly: nur Wechsel ok <-> Abweichung melden, nicht jede Aenderung der Anzahl (Regeln mit taeglich schwankenden Zahlen)
    # silent: in der Teams-Meldung und beim Soll-Hinweis gar nicht melden (Matrix bleibt unveraendert)
    # basic: Grundschutz-Liste der Einfach-Ansicht (nur Ebene "alle Tenants")
    Katalog = @{ disabled = @(); statusOnly = @('E03', 'E04', 'E16', 'K01', 'K04', 'K05', 'C03', 'C06'); silent = @()
        basic = @('V5', 'A02', 'A09', 'A17', 'V1', 'A04', 'A08', 'A27', 'A15', 'A42', 'E01', 'E04', 'E07', 'E09', 'E11') }
}

# Sollwerte zum Bearbeiten im Dialog (Analyse > Sicherheit > Sollwerte): Regel, Schluessel, Art, Bedeutung
$script:HUSecBaselineInfo = @(
    @{ Rule = 'Katalog'; Key = 'disabled';      Kind = 'rules'; Text = 'Abgeschaltete Regeln (Nummern, mit Komma getrennt, z. B. A29, A30, K06): Zelle zeigt "aus", zaehlt weder in der Ampel noch im Soll-Stand. Regeln mit Mindeststandard lassen sich nicht abschalten.' }
    @{ Rule = 'Katalog'; Key = 'statusOnly';    Kind = 'rules'; Text = 'Teams-Meldung: bei diesen Regeln nur den Wechsel ok/Abweichung melden, nicht jede Aenderung der Anzahl (z. B. Defender-Alarme, Konten, Geraete). Regeln mit Mindeststandard werden immer voll gemeldet.' }
    @{ Rule = 'Katalog'; Key = 'silent';        Kind = 'rules'; Text = 'Teams-Meldung "Sicherheits-Aenderung": diese Regeln gar nicht melden (Matrix und Ampel bleiben). Regeln mit Mindeststandard werden immer gemeldet. Die Meldung "Sicherheits-Regeln" meldet ihre gewaehlten Regeln trotzdem.' }
    @{ Rule = 'Katalog'; Key = 'basic';         Kind = 'rulesAny'; Text = 'Grundschutz fuer die Ansicht "Einfach" (Nummern, mit Komma getrennt). Gilt fuer alle Tenants; ein Wert je Tenant wird hier nicht verwendet.' }
    @{ Rule = 'V1';  Key = 'accounts';          Kind = 'guids'; Text = 'Notfallkonten (Objekt-IDs der Benutzer, mit Komma getrennt). Jedes muss in jeder aussperrfaehigen Richtlinie ausgenommen sein; gilt auch fuer A25 und A27.' }
    @{ Rule = 'V5';  Key = 'policies';          Kind = 'names'; Text = 'Richtlinien, die zusammen den MFA-Grundschutz bilden (Nummer am Namensanfang wie 100, 200 oder voller Name; mit Komma getrennt). Sind alle vorhanden und aktiv, gilt V5 als erfuellt - auch ohne eine einzelne Richtlinie fuer alle Benutzer.' }
    @{ Rule = 'A42'; Key = 'allowedApps';       Kind = 'names'; Text = 'Apps, deren kritische Rechte gewollt sind (am besten Objekt-ID des Dienstprinzipals - steht in der Liste; Anzeigename gilt nur, solange er eindeutig ist; mit Komma getrennt, z. B. die Sync-App der Schulverwaltung). Sie werden angezeigt, aber nicht mitgezaehlt.' }
    @{ Rule = 'A25'; Key = 'adminGroups';       Kind = 'guids'; Text = 'Admin-Gruppen (Objekt-IDs), die bei der Adminportal-Sperre ausgenommen sein duerfen.' }
    @{ Rule = 'A25'; Key = 'maxUsers';          Kind = 'int';   Text = 'Hoechstens so viele einzelne Konten duerfen bei der Adminportal-Sperre ausgenommen sein (Notfallkonten zaehlen nicht).' }
    @{ Rule = 'A01'; Key = 'minEnabled';        Kind = 'int';   Text = 'Mindestens so viele aktive Richtlinien fuer bedingten Zugriff.' }
    @{ Rule = 'A08'; Key = 'min';               Kind = 'int';   Text = 'Mindestens so viele Global Administratoren.' }
    @{ Rule = 'A08'; Key = 'max';               Kind = 'int';   Text = 'Hoechstens so viele Global Administratoren.' }
    @{ Rule = 'A09'; Key = 'allowedWithout';    Kind = 'int';   Text = 'So viele Administratoren duerfen ohne MFA-Registrierung sein (z. B. Notfallkonten).' }
    @{ Rule = 'A17'; Key = 'allowed';           Kind = 'choice'; Choices = @('keine', 'gering', 'empfohlen'); Text = 'Benutzer-Consent, der noch ok ist: keine | gering (verifizierte Herausgeber, schwache Berechtigungen) | empfohlen (zusaetzlich von Microsoft verwaltet). Rest mit Admin-Freigabe (A41).' }
    @{ Rule = 'A19'; Key = 'warnDays';          Kind = 'int';   Text = 'Secrets und Zertifikate von Apps: so viele Tage vor Ablauf warnen.' }
    @{ Rule = 'A23'; Key = 'maxHours';          Kind = 'int';   Text = 'Gaeste muessen sich spaetestens nach so vielen Stunden neu anmelden.' }
    @{ Rule = 'A26'; Key = 'maxAgeDays';        Kind = 'int';   Text = 'Offene Gaesteinladungen gelten nach so vielen Tagen als veraltet.' }
    @{ Rule = 'A27'; Key = 'staleDays';         Kind = 'int';   Text = 'Admin-Konten ohne erfolgreiche Anmeldung seit so vielen Tagen gelten als veraltet.' }
    @{ Rule = 'A38'; Key = 'maxSyncAgeMinutes'; Kind = 'int';   Text = 'Der letzte Verzeichnissync darf hoechstens so viele Minuten her sein.' }
    @{ Rule = 'E03'; Key = 'maxPercent';        Kind = 'int';   Text = 'Hoechstens so viel Prozent nicht konforme Geraete.' }
    @{ Rule = 'E04'; Key = 'minPercent';        Kind = 'int';   Text = 'Mindestens so viel Prozent verschluesselte Windows-Geraete.' }
    @{ Rule = 'E07'; Key = 'maxQualityDays';    Kind = 'int';   Text = 'Qualitaetsupdates duerfen hoechstens so viele Tage zurueckgestellt werden.' }
    @{ Rule = 'E12'; Key = 'staleDays';         Kind = 'int';   Text = 'Geraete ohne Sync seit so vielen Tagen gelten als veraltet.' }
    @{ Rule = 'K01'; Key = 'staleDays';         Kind = 'int';   Text = 'Aktive Konten ohne erfolgreiche Anmeldung seit so vielen Tagen gelten als veraltet.' }
    @{ Rule = 'K01'; Key = 'groups';            Kind = 'guids'; Text = 'Nur Mitglieder dieser Gruppen pruefen (Objekt-IDs, z. B. Lehrkraefte und Personal); leer = alle Konten.' }
    @{ Rule = 'K03'; Key = 'maxPercent';        Kind = 'int';   Text = 'Ab so viel Prozent belegter Lizenzen warnen.' }
    @{ Rule = 'K04'; Key = 'maxFailed';         Kind = 'int';   Text = 'Ab so vielen falschen Kennwoertern je Konto in 24 Stunden melden.' }
    @{ Rule = 'K05'; Key = 'countries';         Kind = 'codes'; Text = 'Erlaubte Laender fuer Anmeldungen (Laendercodes, mit Komma getrennt, z. B. AT, DE).' }
    @{ Rule = 'K05'; Key = 'accounts';          Kind = 'guids'; Text = 'Konten, deren Anmeldungen aus dem Ausland nicht zaehlen (Objekt-IDs, z. B. Admin mit VPN).' }
    @{ Rule = 'K07'; Key = 'days';              Kind = 'int';   Text = 'Riskante Anmeldungen der letzten so vielen Tage pruefen (1 bis 30; mehr Tage machen das Pruefen langsamer).' }
)

function ConvertTo-HUSecBaselineText($Value) {
    if ($null -eq $Value) { return '' }
    if ($Value -is [System.Array] -or $Value -is [System.Collections.IList]) { return (@($Value) -join ', ') }
    return "$Value"
}

# Zeilen fuer den Dialog: Wert in dieser Ebene ('' = alle Tenants), Wert fuer alle Tenants, Standard
function Get-HUSecBaselineEdit {
    param([string]$Scope = '')
    $j = $null; try { $j = Read-HUSecJson (Join-Path (Get-HUSecPath) 'baseline.json') } catch { }
    $glob = if ($j -and $j.global) { $j.global } else { $null }
    $mine = if (-not $Scope) { $glob } elseif ($j -and $j.tenants -and $j.tenants.PSObject.Properties[$Scope]) { $j.tenants.$Scope } else { $null }
    foreach ($i in $script:HUSecBaselineInfo) {
        $def = $script:HUSecDefaults[$i.Rule][$i.Key]
        $g = if ($glob -and $glob.PSObject.Properties[$i.Rule] -and $glob.($i.Rule).PSObject.Properties[$i.Key]) { $glob.($i.Rule).($i.Key) } else { $null }
        $v = if ($mine -and $mine.PSObject.Properties[$i.Rule] -and $mine.($i.Rule).PSObject.Properties[$i.Key]) { $mine.($i.Rule).($i.Key) } else { $null }
        [pscustomobject]@{ Rule = $i.Rule; Key = $i.Key; Kind = $i.Kind; Text = $i.Text; Default = (ConvertTo-HUSecBaselineText $def); Global = (ConvertTo-HUSecBaselineText $g); Value = (ConvertTo-HUSecBaselineText $v) }
    }
}

# Speichert die Werte einer Ebene ('' = alle Tenants). $Values: 'Regel.Schluessel' -> Text; leer = Eintrag entfernen (dann gilt Standard bzw. alle Tenants).
# Prueft vorher alles: IDs als GUID, Zahlen 0-3650. Rueckgabe: Fehlerliste (leer = gespeichert). Andere Eintraege der Datei bleiben erhalten.
function Save-HUSecBaselineEdit {
    param([string]$Scope = '', [Parameter(Mandatory)][hashtable]$Values)
    $errs = New-Object System.Collections.Generic.List[string]
    $clean = @{}
    foreach ($i in $script:HUSecBaselineInfo) {
        $k = "$($i.Rule).$($i.Key)"
        if (-not $Values.ContainsKey($k)) { continue }
        $t = "$($Values[$k])".Trim()
        if (-not $t) { $clean[$k] = $null; continue }
        if ($i.Kind -eq 'guids') {
            $parts = @($t -split '[,;\s]+' | Where-Object { $_ })
            $g = [guid]::Empty
            $bad = @($parts | Where-Object { -not [guid]::TryParse($_, [ref]$g) })
            if ($bad.Count) { $errs.Add("$k`: keine gueltige Objekt-ID: $($bad -join ', ')"); continue }
            $clean[$k] = @($parts | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique)
        }
        elseif ($i.Kind -in 'rules', 'rulesAny') {
            $parts = @($t -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { $_.ToUpperInvariant() } | Sort-Object -Unique)
            $known = @{}; foreach ($r in @(Get-HUSecRules)) { $known["$($r.Id)"] = $r }
            $bad = @($parts | Where-Object { -not $known.ContainsKey($_) })
            if ($bad.Count) { $errs.Add("$k`: unbekannte Regelnummer: $($bad -join ', ')"); continue }
            $min = @($parts | Where-Object { $i.Kind -eq 'rules' -and $known[$_].Min })
            if ($min.Count) { $errs.Add("$k`: Mindeststandard, nicht abschaltbar (nur Ausnahme mit Ablauf): $($min -join ', ')"); continue }
            $clean[$k] = $parts
        }
        elseif ($i.Kind -eq 'choice') {
            $hit = @($i.Choices | Where-Object { $_ -eq $t.ToLowerInvariant() })
            if (-not $hit.Count) { $errs.Add("$k`: erlaubt sind $($i.Choices -join ', ') ('$t')"); continue }
            $clean[$k] = $hit[0]
        }
        elseif ($i.Kind -eq 'names') {
            # Namen (Richtlinien, Apps): mit Komma oder Semikolon getrennt, Leerzeichen im Namen erlaubt
            $parts = @($t -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            $bad = @($parts | Where-Object { $_.Length -gt 150 -or $_ -match '[\p{Cc}\p{Cf}]' })
            if ($bad.Count -or $parts.Count -gt 50) { $errs.Add("$k`: hoechstens 50 Namen mit je bis zu 150 Zeichen"); continue }
            $clean[$k] = @($parts | Sort-Object -Unique)
        }
        elseif ($i.Kind -eq 'codes') {
            $parts = @($t -split '[,;\s]+' | Where-Object { $_ })
            $bad = @($parts | Where-Object { $_ -notmatch '^[A-Za-z]{2}$' })
            if ($bad.Count) { $errs.Add("$k`: Laendercode aus zwei Buchstaben erwartet: $($bad -join ', ')"); continue }
            $clean[$k] = @($parts | ForEach-Object { $_.ToUpperInvariant() } | Sort-Object -Unique)
        }
        else {
            $n = 0
            if (-not [int]::TryParse($t, [ref]$n) -or $n -lt 0 -or $n -gt 3650) { $errs.Add("$k`: ganze Zahl von 0 bis 3650 erwartet ('$t')"); continue }
            $clean[$k] = $n
        }
    }
    if ($errs.Count) { return @($errs.ToArray()) }
    $file = Join-Path (Get-HUSecPath) 'baseline.json'
    $j = $null; try { $j = Read-HUSecJson $file } catch { return @('Sollwerte-Datei ist nicht lesbar - bitte pruefen oder umbenennen') }
    # in Hashtables umwandeln (bestehende, auch unbekannte Eintraege bleiben)
    $toH = { param($o) $h = [ordered]@{}; if ($o) { foreach ($p in $o.PSObject.Properties) { $r = [ordered]@{}; foreach ($q in $p.Value.PSObject.Properties) { $r[$q.Name] = $q.Value }; $h[$p.Name] = $r } }; $h }
    $glob = & $toH $(if ($j) { $j.global })
    $ten = [ordered]@{}
    if ($j -and $j.tenants) { foreach ($p in $j.tenants.PSObject.Properties) { $ten[$p.Name] = & $toH $p.Value } }
    $layer = if ($Scope) { if (-not $ten.Contains($Scope)) { $ten[$Scope] = [ordered]@{} }; $ten[$Scope] } else { $glob }
    foreach ($k in $clean.Keys) {
        $rule, $key = $k -split '\.', 2
        if ($null -eq $clean[$k]) { if ($layer.Contains($rule)) { $layer[$rule].Remove($key); if (-not $layer[$rule].Count) { $layer.Remove($rule) } }; continue }
        if (-not $layer.Contains($rule)) { $layer[$rule] = [ordered]@{} }
        $layer[$rule][$key] = $clean[$k]
    }
    if ($Scope -and -not $ten[$Scope].Count) { $ten.Remove($Scope) }
    Write-HUSecJson $file ([ordered]@{ global = $glob; tenants = $ten })
    return @()
}

# Regeln mit Min = true (Mindeststandard) lassen sich in den Sollwerten nicht abschalten, nur per Ausnahme mit Ablauf
function Get-HUSecBaseline {
    param([string]$TenantKey, [object[]]$Rules = @())
    $b = @{}
    foreach ($k in $script:HUSecDefaults.Keys) { $b[$k] = @{} + $script:HUSecDefaults[$k] }
    $errs = New-Object System.Collections.Generic.List[string]
    $file = Join-Path (Get-HUSecPath) 'baseline.json'
    $j = $null
    try { $j = Read-HUSecJson $file } catch { $errs.Add('Sollwerte-Datei nicht lesbar (Schema)') }
    if ($j) {
        $ids = @($Rules | ForEach-Object { $_.Id })
        foreach ($layer in @($j.global, $(if ($TenantKey -and $j.tenants) { $j.tenants.$TenantKey } else { $null }))) {
            if (-not $layer) { continue }
            foreach ($p in $layer.PSObject.Properties) {
                if ($ids.Count -and $ids -notcontains $p.Name -and $p.Name -ne 'Katalog') { $errs.Add("Unbekannte Regel $($p.Name) in den Sollwerten"); continue }
                if (-not $b.ContainsKey($p.Name)) { $b[$p.Name] = @{} }
                foreach ($q in $p.Value.PSObject.Properties) {
                    # Zahlen-Sollwerte nur als ganze Zahl 0 bis 3650 uebernehmen, sonst Standard behalten und melden (Review 037 B15)
                    $def = if ($script:HUSecDefaults.ContainsKey($p.Name)) { $script:HUSecDefaults[$p.Name][$q.Name] } else { $null }
                    if ($def -is [int]) {
                        $n = 0
                        if (-not [int]::TryParse("$($q.Value)", [ref]$n) -or $n -lt 0 -or $n -gt 3650) { $errs.Add("Sollwert $($p.Name).$($q.Name) ungueltig ('$($q.Value)') - Standard $def bleibt"); continue }
                        $b[$p.Name][$q.Name] = $n; continue
                    }
                    $b[$p.Name][$q.Name] = $q.Value
                }
            }
        }
    }
    return [pscustomobject]@{ Values = $b; Errors = $errs.ToArray() }
}

# ============================================================================
# Ausnahmen (je Regel + Tenant + Objekt, mit Ablauf)
# ============================================================================
function Get-HUSecExceptions {
    $j = $null
    try { $j = Read-HUSecJson (Join-Path (Get-HUSecPath) 'exceptions.json') } catch { }
    if (-not $j) { return @() }
    return @($j.items)
}

function Test-HUSecExceptionInput {
    param([string]$Reason, [datetime]$ValidUntil, [string]$Sev, [datetime]$Now = (Get-Date))
    if (("$Reason").Trim().Length -lt 20) { return 'Begruendung: mindestens 20 Zeichen.' }
    if ($ValidUntil -le $Now) { return 'Gueltig bis muss in der Zukunft liegen.' }
    $maxMonths = if ($Sev -eq 'Kritisch') { 3 } else { 12 }
    if ($ValidUntil -gt $Now.AddMonths($maxMonths)) { return "Gueltig bis: hoechstens $maxMonths Monate (Schweregrad $Sev)." }
    return ''
}

function Add-HUSecException {
    param([Parameter(Mandatory)][string]$RuleId, [Parameter(Mandatory)][string]$TenantKey, [string]$ObjectId = '-',
        [Parameter(Mandatory)][string]$Reason, [Parameter(Mandatory)][datetime]$ValidUntil, [Parameter(Mandatory)][string]$Responsible, [string]$Sev = 'Hoch',
        # Regeln mit gleitendem Zeitraum: neuestes Ereignis beim letzten Pruefen ('' = keines). Fehlt der Parameter, gilt der Zeitpunkt des Anlegens.
        [AllowEmptyString()][string]$CoversUntil)
    $err = Test-HUSecExceptionInput -Reason $Reason -ValidUntil $ValidUntil -Sev $Sev
    if ($err) { throw $err }
    $items = @(Get-HUSecExceptions | Where-Object { -not ($_.ruleId -eq $RuleId -and $_.tenant -eq $TenantKey -and $_.objectId -eq $ObjectId) })
    $new = [pscustomobject]@{
        id = [guid]::NewGuid().ToString('N').Substring(0, 8); ruleId = $RuleId; tenant = $TenantKey; objectId = $ObjectId
        reason = $Reason.Trim(); responsible = $Responsible; created = (Get-Date).ToUniversalTime().ToString('o'); validUntil = $ValidUntil.ToUniversalTime().ToString('o')
    }
    if ($PSBoundParameters.ContainsKey('CoversUntil')) { $new | Add-Member -NotePropertyName coversUntil -NotePropertyValue "$CoversUntil" }
    Write-HUSecJson (Join-Path (Get-HUSecPath) 'exceptions.json') ([pscustomobject]@{ version = 1; items = @($items + $new) })
    return $new
}

function Remove-HUSecException([string]$Id) {
    $items = @(Get-HUSecExceptions | Where-Object { $_.id -ne $Id })
    Write-HUSecJson (Join-Path (Get-HUSecPath) 'exceptions.json') ([pscustomobject]@{ version = 1; items = $items })
}

# Regeln mit gleitendem Zeitraum (L01, L02, K07; Ergebnis mit Latest): eine Ausnahme deckt nur die Ereignisse, die beim letzten Pruefen zu sehen waren.
# Ein neueres Ereignis hebt sie auf, sonst bliebe z. B. eine spaeter vergebene Admin-Rolle bis zum Ablauf stumm (Pruefung 2.6.17 B1).
# Rueckgabe $true = Ausnahme deckt das Ergebnis nicht mehr.
function Test-HUSecExceptionOutdated($Exception, $Result) {
    if (-not $Result -or -not $Result.PSObject.Properties['Latest'] -or "$($Result.Latest)" -eq '') { return $false }
    $lt = ConvertTo-HUSecUtc $Result.Latest
    if (-not $lt) { return $false }
    # Bezug: neuestes Ereignis beim Anlegen (coversUntil, leer = keines gesehen); aeltere Ausnahmen ohne das Feld: Zeitpunkt des Anlegens
    if ($Exception.PSObject.Properties['coversUntil']) {
        if ("$($Exception.coversUntil)" -eq '') { return $true }
        $cv = ConvertTo-HUSecUtc $Exception.coversUntil
        if (-not $cv) { return $true }
        return ($lt -gt $cv)
    }
    $cr = ConvertTo-HUSecUtc $Exception.created
    if (-not $cr) { return $true }
    return ($lt -gt $cr)
}

# Gueltige Ausnahme zu Ergebnis? Abgelaufen = zaehlt nicht (Abweichung bleibt)
function Find-HUSecException($Result, [object[]]$Exceptions, [datetime]$Now = (Get-Date)) {
    foreach ($e in @($Exceptions)) {
        if ($e.ruleId -eq $Result.RuleId -and $e.tenant -eq $Result.Tenant -and $e.objectId -eq '-') {
            # beide Seiten in UTC (validUntil steht als UTC in der Datei, $Now ist meist Ortszeit; PS 7 liefert evtl. schon DateTime)
            $until = ConvertTo-HUSecUtc $e.validUntil
            if ($until -and $until -gt $Now.ToUniversalTime() -and -not (Test-HUSecExceptionOutdated $e $Result)) { return $e }
        }
    }
    return $null
}

function Get-HUSecExceptionState {
    # Zustand einer Ausnahme fuer die Liste: aktiv, abgelaufen oder wirkungslos (Regel unbekannt,
    # abgeschaltet, Mindeststandard-frei nie pruefbar). $Results = letzte Pruefergebnisse (optional).
    param([Parameter(Mandatory)]$Exception, [object[]]$Results = @(), [datetime]$Now = (Get-Date))
    # beide Seiten in UTC vergleichen (wie Find-HUSecException); nicht lesbares Datum gilt als abgelaufen
    $until = ConvertTo-HUSecUtc $Exception.validUntil
    if (-not $until -or $until -le $Now.ToUniversalTime()) { return 'abgelaufen' }
    $rid = "$($Exception.ruleId)"; $tk = "$($Exception.tenant)"
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $rid })[0]
    if (-not $rule) { return 'wirkungslos: Regel unbekannt' }
    $k = (Get-HUSecBaseline -TenantKey $tk -Rules (Get-HUSecRules)).Values['Katalog']
    $rb = (Get-HUSecBaseline -TenantKey $tk -Rules (Get-HUSecRules)).Values[$rid]
    if (-not $rule.Min -and ((@(@($k.disabled) | ForEach-Object { "$_".Trim().ToUpperInvariant() }) -contains $rid) -or ($rb -and $rb.ContainsKey('enabled') -and $rb.enabled -eq $false))) { return 'wirkungslos: Regel abgeschaltet' }
    $r = @($Results | Where-Object { "$($_.RuleId)" -eq $rid -and "$($_.Tenant)" -eq $tk })[0]
    if ($r -and $r.Status -eq 'NichtPruefbar') { return "wirkungslos: nicht pruefbar ($($r.Reason))" }
    if ($r -and $r.Status -eq 'Info' -and $r.Reason -eq 'Aus') { return 'wirkungslos: Regel abgeschaltet' }
    if ($r -and (Test-HUSecExceptionOutdated $Exception $r)) { return 'wirkungslos: neues Ereignis nach dem Anlegen' }
    return 'aktiv'
}

# ============================================================================
# Handpruefung: Punkte der Baseline, die Graph nicht liefert (lokales AD, Ablauf von Freigabelinks).
# Bestaetigung je Regel und Tenant in manual.json (Datum, Rolle, Notiz), gueltig 12 Monate.
# ============================================================================
$script:HUSecManualMonths = 12

function Get-HUSecManual {
    $j = $null
    try { $j = Read-HUSecJson (Join-Path (Get-HUSecPath) 'manual.json') } catch { }
    if (-not $j) { return @() }
    return @($j.items)
}

function Test-HUSecManualRule([string]$RuleId) {
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    return [bool]($rule -and $rule.PSObject.Properties['Manual'] -and $rule.Manual)
}

function Set-HUSecManual {
    param([Parameter(Mandatory)][string]$RuleId, [Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)][string]$Note,
        [Parameter(Mandatory)][string]$Responsible, [datetime]$Now = (Get-Date))
    if (-not (Test-HUSecManualRule $RuleId)) { throw "Regel $RuleId ist keine Handpruefung." }
    if (("$Note").Trim().Length -lt 10) { throw 'Notiz: mindestens 10 Zeichen (was wurde wie geprueft?).' }
    if (-not ("$Responsible").Trim()) { throw 'Bitte eine verantwortliche Rolle eintragen.' }
    $items = @(Get-HUSecManual | Where-Object { -not ($_.ruleId -eq $RuleId -and $_.tenant -eq $TenantKey) })
    $new = [pscustomobject]@{ ruleId = $RuleId; tenant = $TenantKey; confirmed = $Now.ToUniversalTime().ToString('o'); responsible = $Responsible.Trim(); note = $Note.Trim() }
    Write-HUSecJson (Join-Path (Get-HUSecPath) 'manual.json') ([pscustomobject]@{ version = 1; items = @($items + $new) })
    return $new
}

function Remove-HUSecManual([string]$RuleId, [string]$TenantKey) {
    $items = @(Get-HUSecManual | Where-Object { -not ($_.ruleId -eq $RuleId -and $_.tenant -eq $TenantKey) })
    Write-HUSecJson (Join-Path (Get-HUSecPath) 'manual.json') ([pscustomobject]@{ version = 1; items = $items })
}

# Auswertung einer Handpruefung ($B.__manual = Eintrag des Tenants oder $null, $B.__now = Stichtag)
$script:HUSecManualEval = { param($F, $B)
    $e = $B['__manual']; $now = if ($B['__now']) { [datetime]$B['__now'] } else { Get-Date }
    if (-not $e) { return @{ Status = 'NichtPruefbar'; Reason = 'Manuell'; Detail = 'noch nicht von Hand bestaetigt - Details > "Von Hand geprueft ..."' } }
    $c = [datetime]::Parse("$($e.confirmed)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
    $due = $c.AddMonths($script:HUSecManualMonths)
    if ($due -le $now) { return @{ Status = 'NichtPruefbar'; Reason = 'Manuell'; Detail = "Bestaetigung vom $($c.ToString('yyyy-MM-dd')) abgelaufen - bitte erneut pruefen" } }
    @{ Status = 'Info'; Reason = 'Handgeprueft'; Detail = "von Hand bestaetigt am $($c.ToString('yyyy-MM-dd')) ($($e.responsible)): $($e.note) - erneut pruefen bis $($due.ToString('yyyy-MM-dd'))" }
}

function Get-HUSecManualResult {
    # Ergebnis einer Handpruefung ohne Graph (fuer sofortige Anzeige nach dem Bestaetigen)
    param([Parameter(Mandatory)][string]$RuleId, [Parameter(Mandatory)][string]$TenantKey, [datetime]$Now = (Get-Date))
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    if (-not $rule -or -not ($rule.PSObject.Properties['Manual'] -and $rule.Manual)) { return $null }
    $e = @(Get-HUSecManual | Where-Object { $_.ruleId -eq $RuleId -and $_.tenant -eq $TenantKey })[0]
    $r = & $script:HUSecManualEval @{} @{ __manual = $e; __now = $Now }
    return (New-HUSecResult -Rule $rule -Tenant $TenantKey -Status $r.Status -Reason $r.Reason -Detail "$($r.Detail)")
}

function Get-HUSecManualIds { return @(Get-HUSecRules | Where-Object { $_.PSObject.Properties['Manual'] -and $_.Manual } | ForEach-Object { "$($_.Id)" }) }

# ============================================================================
# Regeln (reine Funktionen: $F = Daten nach Schluessel, $B = Sollwerte der Regel)
# ============================================================================
function Test-HUSecCaTargetsAll($P) {
    $u = @($P.conditions.users.includeUsers)
    return [bool]($u -contains 'All')
}
function Test-HUSecCaBlocks($P) {
    return [bool](@($P.grantControls.builtInControls) -contains 'block')
}

# Aktive Richtlinie, die MFA (oder eine Authentifizierungsstaerke) fuer alle Apps verlangt
function Test-HUSecCaMfa($P) {
    return [bool]("$($P.state)" -eq 'enabled' -and (@($P.conditions.applications.includeApplications) -contains 'All') -and
        ((@($P.grantControls.builtInControls) -contains 'mfa') -or $P.grantControls.authenticationStrength))
}

# MFA verlangt (ohne Blick auf den Status der Richtlinie)
function Test-HUSecCaMfaAny($P) {
    return [bool]((@($P.conditions.applications.includeApplications) -contains 'All') -and ((@($P.grantControls.builtInControls) -contains 'mfa') -or $P.grantControls.authenticationStrength))
}

# Liste der Richtlinien fuer "Richtlinien anzeigen": alle Richtlinien, mit Hinweis ob und warum sie fuer die Regel zaehlen
# A42 Sollwert allowedApps (Review 066 B2): Objekt-ID des Dienstprinzipals ist eindeutig; Anzeigename nur, wenn er unter den
# Apps mit kritischen Rechten genau einmal vorkommt - sonst zaehlt keine davon als erlaubt (gleichnamige fremde App).
# Ergebnis je principalId: 'id' | 'name' | 'mehrdeutig' (Name passt, aber mehrfach vorhanden)
function Get-HUSecA42Allowed($Crit, $Allow) {
    $allow = @($Allow | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $res = @{}
    if (-not $allow.Count) { return $res }
    $byName = @{}
    foreach ($x in @($Crit | Where-Object { -not $_.own })) {
        $n = "$($x.app)".Trim().ToLowerInvariant()
        if (-not $byName.ContainsKey($n)) { $byName[$n] = New-Object System.Collections.Generic.HashSet[string] }
        [void]$byName[$n].Add("$($x.principalId)")
    }
    foreach ($x in @($Crit | Where-Object { -not $_.own })) {
        $id = "$($x.principalId)"
        if ($res.ContainsKey($id) -and $res[$id] -eq 'id') { continue }
        if (@($allow | Where-Object { $_ -ieq $id }).Count) { $res[$id] = 'id'; continue }
        if (@($allow | Where-Object { $_ -ieq "$($x.app)".Trim() }).Count) {
            $res[$id] = $(if ($byName["$($x.app)".Trim().ToLowerInvariant()].Count -eq 1) { 'name' } else { 'mehrdeutig' })
        }
    }
    return $res
}

# Sollwert-Eintrag zu Richtlinie: Nummer am Namensanfang ("100" trifft "100 - ...", nicht "1000") oder voller Name
function Test-HUSecPolicyNameMatch([string]$Entry, [string]$Name) {
    $e = "$Entry".Trim(); $n = "$Name".Trim()
    if (-not $e) { return $false }
    if ($e -match '^\d+$') { return ($n -match ('^' + [regex]::Escape($e) + '(?!\d)')) }
    return (($n -replace '\s+', ' ') -ieq ($e -replace '\s+', ' '))
}

function Get-HUSecPolicyItems($Policies, [scriptblock]$Match) {
    foreach ($pol in @($Policies)) {
        $m = $false; try { $m = [bool](& $Match $pol) } catch { }
        $state = "$($pol.state)"
        $blocks = Test-HUSecCaBlocks $pol
        $aktion = if ($blocks) { 'Blockieren' } else { (@($pol.grantControls.builtInControls) -join ', ') }
        if (-not $aktion -and $pol.grantControls.authenticationStrength) { $aktion = 'Authentifizierungsstaerke' }
        $u = $pol.conditions.users
        $gilt = if (Test-HUSecCaTargetsAll $pol) { 'Alle Benutzer' } elseif (@($u.includeRoles | Where-Object { $_ }).Count) { "$(@($u.includeRoles | Where-Object { $_ }).Count) Admin-Rollen" } elseif (@($u.includeGroups | Where-Object { $_ }).Count) { 'Gruppen' } elseif ($u.includeGuestsOrExternalUsers) { 'Gaeste' } else { 'einzelne Benutzer' }
        $why = if ($m -and $state -eq 'enabled') { '' } elseif ($m) { "Status $state" } else { 'trifft die Regel nicht' }
        if ($pol.PSObject.Properties['__OnlyBeta']) { $why = ("$why (nur ueber beta sichtbar)").Trim() }
        [pscustomobject]@{ Richtlinie = "$($pol.displayName)"; Status = $state; Aktion = $aktion; GiltFuer = $gilt; ZaehltFuerRegel = $(if ($m -and $state -eq 'enabled') { 'Ja' } else { 'Nein' }); Grund = $why
            # 2.5.6: wuerde zaehlen, ist aber nicht aktiv -> Zeile dezent einfaerben
            Bewertung = $(if ($m -and $state -ne 'enabled') { "abweichend: zaehlt erst aktiv (Status $state)" } else { '' }) }
    }
}

# Geoblock-Richtlinie: blockiert, hat eine Standortbedingung, ist keine Spezialrichtlinie (z.B. Geraetecode-Flow, nur bestimmte Client-Apps) und trifft nicht nur Gaeste
# Geoblock (Review 037 B5): Grund, warum eine Richtlinie KEIN Geoblock ist ('' = ist einer). $Locs: Id -> @odata.type der benannten Orte.
# Zaehlt nur: Blockieren, alle Benutzer, alle Apps (ohne Ausnahmen, ohne Benutzeraktionen/Authentifizierungskontext), keine Spezialbedingung,
# und Laender-Standorte: Sperrliste (Laender eingeschlossen) oder Erlaubnisliste (alle Orte ausser Laender bzw. vertrauenswuerdige). Reine IP-Orte zaehlen nicht.
function Get-HUSecGeoReason($P, $Locs) {
    if (-not (Test-HUSecCaBlocks $P)) { return 'blockiert nicht' }
    $c = $P.conditions
    $inc = @($c.locations.includeLocations | Where-Object { $_ }); $exc = @($c.locations.excludeLocations | Where-Object { $_ })
    if (-not $inc.Count) { return 'keine Standortbedingung' }
    if ($c.authenticationFlows -and "$($c.authenticationFlows.transferMethods)" -match 'deviceCodeFlow|authenticationTransfer') { return 'Spezialrichtlinie (Authentifizierungsfluss)' }
    if (@(@($c.clientAppTypes) | Where-Object { $_ -and "$_" -ne 'all' }).Count) { return 'Spezialrichtlinie (nur bestimmte Client-Apps)' }
    if (@($c.applications.includeApplications) -notcontains 'All') { return 'nicht fuer alle Apps' }
    if (@($c.applications.excludeApplications | Where-Object { $_ }).Count) { return 'Apps ausgenommen' }
    if (@($c.applications.includeUserActions | Where-Object { $_ }).Count -or @($c.applications.includeAuthenticationContextClassReferences | Where-Object { $_ }).Count) { return 'Benutzeraktion oder Authentifizierungskontext' }
    if (@($c.users.includeUsers) -notcontains 'All') { return 'nicht fuer alle Benutzer' }
    if ($c.platforms -or $c.devices -or $c.clientApplications -or @($c.signInRiskLevels | Where-Object { $_ }).Count -or @($c.userRiskLevels | Where-Object { $_ }).Count -or @($c.servicePrincipalRiskLevels | Where-Object { $_ }).Count) { return 'Spezialrichtlinie (Plattform, Geraet, Risiko)' }
    $isC = { param($id) "$($Locs["$id"])" -like '*countryNamedLocation' }
    if (@($inc | Where-Object { & $isC $_ }).Count) { return '' }                                                    # Sperrliste
    if ($inc -contains 'All' -and (@($exc | Where-Object { (& $isC $_) -or "$_" -eq 'AllTrusted' }).Count)) { return '' }   # Erlaubnisliste
    return 'keine Laender-Standorte (nur IP-Bereiche)'
}
function Test-HUSecCaGeoblock($P, $Locs = @{}) { return (-not (Get-HUSecGeoReason $P $Locs)) }

# Richtlinie trifft alle Benutzer oder Admin-Rollen (dort waeren Notfallkonten betroffen); reine Gruppen-/Benutzerrichtlinien nicht
# Richtlinie blockiert oder verlangt etwas vom Konto (MFA, Authentifizierungsstaerke, Geraet, Nutzungsbedingungen ...); reine Sitzungsrichtlinien nicht
function Test-HUSecCaRestricts($P) {
    if (Test-HUSecCaBlocks $P) { return $true }
    $g = $P.grantControls
    if (-not $g) { return $false }
    return [bool](@($g.builtInControls | Where-Object { $_ }).Count -or $g.authenticationStrength -or @($g.termsOfUse | Where-Object { $_ }).Count -or @($g.customAuthenticationFactors | Where-Object { $_ }).Count)
}

# A25 (Review 037 B6): Grund, warum eine Adminportal-Sperre nicht zaehlt ('' = zaehlt). Ausnahmen duerfen nur sein:
# Admin-Rollen, hinterlegte Admin-Gruppen (Sollwert adminGroups) und hoechstens maxUsers einzelne Konten (Notfallkonten).
function Get-HUSecA25Reason($P, $B) {
    if (-not (Test-HUSecCaTargetsAll $P)) { return 'nicht fuer alle Benutzer' }
    $u = $P.conditions.users
    $roles = @($u.excludeRoles | Where-Object { $_ }).Count
    $allowG = @(Get-HUSecGuidList $B.adminGroups)
    $grp = @($u.excludeGroups | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() })
    $other = @($grp | Where-Object { $allowG -notcontains $_ }).Count
    $bg = @(Get-HUSecGuidList $B.__breakGlass)
    $usr = @($u.excludeUsers | Where-Object { $_ -and "$_" -notin 'None' -and $bg -notcontains "$_".ToLowerInvariant() }).Count
    $max = 4; try { if ($null -ne $B.maxUsers) { $max = [int]$B.maxUsers } } catch { }
    if (-not $roles -and -not ($grp.Count - $other)) { return 'keine Ausnahme fuer Admin-Rollen oder Admin-Gruppe' }
    if ($other) { return "zu breite Ausnahme: $other Gruppe(n) ausgenommen, die nicht als Admin-Gruppe hinterlegt sind" }
    if ($usr -gt $max) { return "zu breite Ausnahme: $usr einzelne Konten (mehr als $max)" }
    return ''
}

# Datum aus Graph (unter PS 5.1 String, unter PS 7 DateTime) kulturunabhaengig nach UTC (Review 037 B9)
function ConvertTo-HUSecUtc($Value) {
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime }
    try { return [datetimeoffset]::Parse("$Value", [cultureinfo]::InvariantCulture).UtcDateTime } catch { return $null }
}

# A27: Bewertung je aktivem Admin-Konto (Review 037 B7/B19). Gewertet wird nur die letzte ERFOLGREICHE Anmeldung
# (lastSignInDateTime enthaelt auch Fehlversuche). Ersatz nur, wenn lastSignInDateTime vor dem 1.12.2023 liegt (Feld seitdem gefuellt).
# Hinterlegte Notfallkonten (Sollwert V1 accounts) sind ausgenommen.
function Get-HUSecA27($Facts, $B, [datetime]$Now = [datetime]::UtcNow) {
    $max = [int]$B.staleDays
    $bg = @(Get-HUSecGuidList $B.__breakGlass)
    $since = [datetime]::new(2023, 12, 1, 0, 0, 0, [DateTimeKind]::Utc)
    foreach ($u in @($Facts | Where-Object { $_.kind -eq 'user' -and $_.enabled -and $bg -notcontains $_.id })) {
        $ok = ConvertTo-HUSecUtc $u.lastOk; $any = ConvertTo-HUSecUtc $u.lastAny; $cr = ConvertTo-HUSecUtc $u.created
        $last = $ok; $state = 'ok'; $txt = ''
        if (-not $ok -and $any -and $any -lt $since) { $last = $any }
        if ($last) { if (($Now - $last).TotalDays -gt $max) { $state = 'stale'; $txt = "seit $([int]($Now - $last).TotalDays) Tagen nicht angemeldet" } }
        elseif ($any) { $state = 'unknown'; $txt = 'nur Fehlversuche bekannt (keine erfolgreiche Anmeldung)' }
        elseif ($cr -and ($Now - $cr).TotalDays -gt $max) { $state = 'never'; $txt = 'nie angemeldet' }
        [pscustomobject]@{ User = $u; State = $state; Last = $last; Text = $txt }
    }
}

# Lizenz-Plaene aus subscribedSkus (Review 037 B11/B18): nur bereitgestellt (Success) und SKU aktiv (Enabled)
$script:HUSecPlanP2  = 'eec0eb4f-6444-4f95-aba0-50c24d67f998'   # AAD_PREMIUM_P2
function Test-HUSecPlan($Skus, [string[]]$Ids = @(), [string[]]$Names = @()) {
    foreach ($sku in @($Skus | Where-Object { $_ -and (-not $_.PSObject.Properties['capabilityStatus'] -or "$($_.capabilityStatus)" -eq 'Enabled') })) {
        foreach ($sp in @($sku.servicePlans | Where-Object { "$($_.provisioningStatus)" -eq 'Success' })) {
            if ($Ids -contains "$($sp.servicePlanId)".ToLowerInvariant() -or $Names -contains "$($sp.servicePlanName)") { return $true }
        }
    }
    return $false
}

# Aenderungsprotokoll: Art eines Eintrags aus dem Ueberwachungsprotokoll ('' = nicht heikel)
function Get-HUSecAuditKind($Entry) {
    if (-not $Entry) { return '' }
    $act = "$($Entry.activityDisplayName)".Trim()
    foreach ($k in $script:HUSecAuditKinds) {
        if ("$($Entry.category)" -ne $k.Category) { continue }
        if ($act -notmatch $k.Match) { continue }
        if ($k.Skip -and $act -match $k.Skip) { continue }
        if ($k.Kind -eq 'Zugangsdaten' -and -not (Test-HUSecAuditKeyAdded $Entry)) { continue }
        if ($k.Kind -eq 'RolleGruppe' -and -not ($Entry.PSObject.Properties['__RoleGroup'] -and $Entry.__RoleGroup)) { continue }
        return $k.Kind
    }
    return ''
}

# "Certificates and secrets management" meldet Microsoft fuer Hinzufuegen UND Loeschen. Hinzugefuegt = im neuen Wert mehr
# Schluessel (KeyIdentifier=) als im alten (live geprueft: rund die Haelfte der Eintraege waren Loeschungen). Ohne Angabe: zaehlen.
function Test-HUSecAuditKeyAdded($Entry) {
    if ("$($Entry.activityDisplayName)" -notmatch '(?i)certificates and secrets management') { return $true }
    $kd = @(@($Entry.targetResources | Where-Object { $_ }) | ForEach-Object { @($_.modifiedProperties) } | Where-Object { $_ -and "$($_.displayName)" -eq 'KeyDescription' })[0]
    if (-not $kd) { return $true }
    # Mengen vergleichen, nicht zaehlen: ein Austausch in einem Ereignis (einer weg, einer neu) ist auch ein neues Secret (Pruefung 2.6.17 B2)
    $ids = { param($v) @([regex]::Matches("$v", 'KeyIdentifier=([^,\]\s"]+)') | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() }) }
    $old = @(& $ids $kd.oldValue)
    $new = @(& $ids $kd.newValue)
    foreach ($k in $new) { if ($old -notcontains $k) { return $true } }
    return $false
}

# Wert einer geaenderten Eigenschaft (Microsoft liefert JSON-Text mit Anfuehrungszeichen)
function Get-HUSecAuditProp($Target, [string]$Name) {
    if (-not $Target) { return '' }
    $p = @(@($Target.modifiedProperties) | Where-Object { $_ -and "$($_.displayName)" -eq $Name })[0]
    if (-not $p) { return '' }
    return "$($p.newValue)".Trim().Trim('"').Trim()
}

# Eine Listenzeile (nur Anzeige, wird nie gespeichert): Zeit lokal, Art, Ereignis, Ziel, ausgeloest von; Eigen = durch diese App
# -WithDetail: Detailzeilen fuers Detailfenster anhaengen (nur Anzeige; kostet Zeit, deshalb nicht bei Regelauswertung und Teams-Pruefung)
function ConvertTo-HUSecAuditRow($Entry, [string]$OwnAppId = '', [string]$OwnSpId = '', [switch]$WithDetail) {
    $kind = Get-HUSecAuditKind $Entry
    $label = @($script:HUSecAuditKinds | Where-Object { $_.Kind -eq $kind })[0].Label
    $t = ConvertTo-HUSecUtc $Entry.activityDateTime
    $by = $Entry.initiatedBy
    $usr = if ($by -and $by.PSObject.Properties['user'] -and $by.user) { "$($by.user.userPrincipalName)" } else { '' }
    $hasApp = [bool]($by -and $by.PSObject.Properties['app'] -and $by.app)
    $appId = if ($hasApp) { "$($by.app.appId)".ToLowerInvariant() } else { '' }
    $spId = if ($hasApp -and $by.app.PSObject.Properties['servicePrincipalId']) { "$($by.app.servicePrincipalId)".ToLowerInvariant() } else { '' }
    $appName = if ($hasApp) { "$($by.app.displayName)" } else { '' }
    # eigen = ausgeloest von dieser App ohne Benutzer; Microsoft liefert dabei mal die appId, mal nur die servicePrincipalId
    $own = [bool](-not $usr -and (($OwnAppId -and $appId -and $appId -eq $OwnAppId.ToLowerInvariant()) -or ($OwnSpId -and $spId -and $spId -eq $OwnSpId.ToLowerInvariant())))
    $wer = if ($own) { 'HU-MultiTenant' } elseif ($usr) { $usr } elseif ($appName) { "App: $appName" } else { 'Microsoft (System)' }
    $tg = @($Entry.targetResources | Where-Object { $_ })
    $act = "$($Entry.activityDisplayName)".Trim()
    # Hauptziel: bei App-Rechten und delegierten Rechten steht an Stelle 0 die Ressource (z. B. Microsoft Graph), die App an Stelle 1
    # (live geprueft; bei delegierten Rechten ohne Anzeigenamen - den ergaenzt Get-HUSecAuditRows aus anderen Eintraegen derselben App)
    $main = @($tg)[0]; $res = $null; $rest = ''
    if ($kind -eq 'AppRechte' -and $tg.Count -gt 1 -and $act -match '(?i)^add (app role assignment to service principal|delegated permission grant)') {
        $res = $tg[0]; $main = $tg[1]
        $perm = if ($act -match '(?i)delegated') { Get-HUSecAuditProp $res 'DelegatedPermissionGrant.Scope' } else { Get-HUSecAuditProp $res 'AppRole.Value' }
        $rest = "$(if ($perm) { ": $perm" })$(if ("$($res.displayName)") { " ($($res.displayName))" })"
    }
    elseif ($kind -eq 'Rolle') {
        # Rollenname steht bei "Add member to role" in den geaenderten Eigenschaften des Ziels
        $rn = @($tg | ForEach-Object { Get-HUSecAuditProp $_ 'Role.DisplayName' } | Where-Object { $_ })[0]
        if ($rn) { $rest = " ($rn)" }
    }
    elseif ($kind -eq 'RolleGruppe') {
        # "Add member to group": Stelle 0 = aufgenommenes Konto mit Group.DisplayName in den Eigenschaften, Stelle 1 = Gruppe (live geprueft)
        $gn = Get-HUSecAuditProp $tg[0] 'Group.DisplayName'
        if (-not $gn -and $tg.Count -gt 1) { $gn = "$($tg[1].displayName)" }
        $rest = " (Gruppe mit Admin-Rolle$(if ($gn) { ": $gn" }))"
    }
    $name = if (-not $main) { '' } elseif ("$($main.displayName)") { "$($main.displayName)" } else { "$($main.userPrincipalName)" }
    # bei App-Rechten steht an Stelle 1 als Name oft nur die App-ID; der echte Name steckt in den Eigenschaften der Ressource (live geprueft)
    if ($res -and ($name -match $script:HUSecGuidRx -or -not $name)) { $alt = Get-HUSecAuditProp $res 'ServicePrincipal.DisplayName'; if ($alt) { $name = $alt } }
    if ($name -match $script:HUSecGuidRx) { $name = '' }
    [pscustomobject]@{
        Zeit = $(if ($t) { $t.ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' })
        Art = "$label"; Ereignis = $act; Ziel = "$name$rest"; Von = $wer
        Ergebnis = $(if ("$($Entry.result)" -eq 'success') { 'ok' } else { "$($Entry.result)" }); Eigen = $own; Kind = $kind
        ZielId = $(if ($main) { "$($main.id)" } else { '' }); ZielName = $name; ZielRest = $rest
        Utc = $(if ($t) { $t.ToUniversalTime().ToString('o', [cultureinfo]::InvariantCulture) } else { '' })
        __Detail = $(if ($WithDetail) { try { @(ConvertTo-HUSecAuditDetail $Entry) } catch { @() } } else { @() })
    }
}

# Detail je Ereignis: Wert aus modifiedProperties flach machen. Microsoft liefert Text, JSON-Text oder doppelt kodierten
# JSON-Text (bei bedingtem Zugriff die ganze Richtlinie, live bis rund 6.000 Zeichen) - Ergebnis: Pfad -> Text
# Listen aus einfachen Werten bleiben Listen ([string[]]), damit die Anzeige hinzugefuegte und entfernte Eintraege einzeln zeigt.
function Format-HUSecAuditScalar($V) {
    if ($V -is [datetime]) {
        # PS 7 macht aus Datumstext ein DateTime: nur echte UTC- bzw. Ortszeit umrechnen, ohne Zeitzone unveraendert lassen
        switch ($V.Kind) { 'Utc' { return $V.ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture) } 'Local' { return $V.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [cultureinfo]::InvariantCulture) } default { return $V.ToString('yyyy-MM-ddTHH:mm:ss', [cultureinfo]::InvariantCulture) } }
    }
    if ($V -is [bool]) { return $(if ($V) { 'true' } else { 'false' }) }
    if ($V -is [double] -or $V -is [decimal] -or $V -is [single]) { return $V.ToString([cultureinfo]::InvariantCulture) }
    return "$V"
}

function Add-HUSecAuditFlat($Flat, [string]$Path, $Obj) {
    if ($null -eq $Obj) { $Flat[$Path] = ''; return }
    if ($Obj -is [string] -or $Obj -is [datetime] -or $Obj.GetType().IsValueType) { $Flat[$Path] = Format-HUSecAuditScalar $Obj; return }
    if ($Obj -is [System.Collections.IEnumerable] -and -not ($Obj -is [System.Collections.IDictionary])) {
        $items = @($Obj)
        if (-not $items.Count) { $Flat[$Path] = ''; return }
        if (-not @($items | Where-Object { $null -ne $_ -and -not ($_ -is [string] -or $_ -is [datetime] -or $_.GetType().IsValueType) }).Count) { $Flat[$Path] = [string[]]@($items | ForEach-Object { Format-HUSecAuditScalar $_ }); return }
        for ($i = 0; $i -lt $items.Count; $i++) { Add-HUSecAuditFlat $Flat "$Path[$i]" $items[$i] }
        return
    }
    $props = @($Obj.PSObject.Properties)
    if (-not $props.Count) { $Flat[$Path] = ''; return }
    foreach ($p in $props) { Add-HUSecAuditFlat $Flat $(if ($Path) { "$Path.$($p.Name)" } else { "$($p.Name)" }) $p.Value }
}

function ConvertFrom-HUSecAuditValue([string]$Value) {
    $flat = [ordered]@{}
    $v = "$Value".Trim()
    if (-not $v) { return $flat }
    $o = $null
    # nur lesen, was nach JSON aussieht ({, [ oder "): sonst wuerden Texte wie 0012, 1e5 oder true zu Zahlen bzw. Wahrheitswerten
    for ($n = 0; $n -lt 3; $n++) {
        if ($v -notmatch '^[\[\{"]') { break }
        try {
            # PS 7 loest Listen mit einem Eintrag sonst auf; -NoEnumerate gibt es in 5.1 nicht (dort ohnehin keine Aufloesung)
            $o = if ($PSVersionTable.PSVersion.Major -ge 7) { ConvertFrom-Json -InputObject $v -NoEnumerate -ErrorAction Stop } else { ConvertFrom-Json -InputObject $v -ErrorAction Stop }
        }
        catch { $o = $null; break }
        if ($o -is [string]) { $v = $o.Trim(); $o = $null; continue }
        break
    }
    if ($null -eq $o) { $flat[''] = $v; return $flat }
    Add-HUSecAuditFlat $flat '' $o
    return $flat
}

# Detailzeilen eines Eintrags (Bereich, Feld, Vorher, Nachher) - nur Anzeige, nie speichern oder protokollieren (Namen, IP-Adressen).
# Bei Aenderungen nur abweichende Werte; lange Werte gekuerzt, hoechstens -MaxRows Zeilen.
# MaxLen 1000: live waren erteilte Berechtigungen bis 639 Zeichen lang (17.11.2026); lange Listen bekommen eine Zeile je Eintrag
function ConvertTo-HUSecAuditDetail($Entry, [int]$MaxRows = 300, [int]$MaxLen = 1000) {
    $rows = New-Object System.Collections.Generic.List[object]
    $cut = { param($s) $s = "$s"; if ($s.Length -gt $MaxLen) { $s.Substring(0, $MaxLen) + " ... ($($s.Length) Zeichen)" } else { $s } }
    $add = { param($b, $f, $old, $new) if ("$old$new" -ne '') { $rows.Add([pscustomobject]@{ Bereich = "$b"; Feld = "$f"; Vorher = (& $cut $old); Nachher = (& $cut $new) }) } }
    if (-not $Entry) { return @() }
    $t = ConvertTo-HUSecUtc $Entry.activityDateTime
    & $add 'Ereignis' 'Zeit' '' $(if ($t) { $t.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture) } else { '' })
    & $add 'Ereignis' 'Ereignis' '' "$($Entry.activityDisplayName)".Trim()
    & $add 'Ereignis' 'Kategorie' '' "$($Entry.category)"
    & $add 'Ereignis' 'Ergebnis' '' "$($Entry.result)$(if ("$($Entry.resultReason)") { " ($($Entry.resultReason))" })"
    & $add 'Ereignis' 'Vorgang' '' "$($Entry.operationType)"
    & $add 'Ereignis' 'Protokolliert von' '' "$($Entry.loggedByService)"
    & $add 'Ereignis' 'Korrelations-ID' '' "$($Entry.correlationId)"
    & $add 'Ereignis' 'Eintrags-ID' '' "$($Entry.id)"
    $by = $Entry.initiatedBy
    if ($by -and $by.PSObject.Properties['user'] -and $by.user) {
        & $add 'Ausgeloest von' 'Konto' '' "$($by.user.userPrincipalName)"
        & $add 'Ausgeloest von' 'Name' '' "$($by.user.displayName)"
        if ($by.user.PSObject.Properties['ipAddress']) { & $add 'Ausgeloest von' 'IP-Adresse' '' "$($by.user.ipAddress)" }
    }
    if ($by -and $by.PSObject.Properties['app'] -and $by.app) {
        & $add 'Ausgeloest von' 'App' '' "$($by.app.displayName)"
        & $add 'Ausgeloest von' 'App-ID' '' "$($by.app.appId)"
        if ($by.app.PSObject.Properties['servicePrincipalId']) { & $add 'Ausgeloest von' 'Dienstprinzipal-ID' '' "$($by.app.servicePrincipalId)" }
    }
    $n = 0
    foreach ($tg in @($Entry.targetResources | Where-Object { $_ })) {
        $n++
        $b = "Ziel $n ($($tg.type))"
        & $add $b 'Name' '' $(if ("$($tg.displayName)") { "$($tg.displayName)" } else { "$($tg.userPrincipalName)" })
        & $add $b 'ID' '' "$($tg.id)"
        foreach ($p in @($tg.modifiedProperties | Where-Object { $_ })) {
            $old = ConvertFrom-HUSecAuditValue "$($p.oldValue)"; $new = ConvertFrom-HUSecAuditValue "$($p.newValue)"
            $both = ($old.Count -and $new.Count)
            $keys = New-Object System.Collections.Generic.List[string]
            foreach ($k in @($old.Keys) + @($new.Keys)) { if (-not $keys.Contains("$k")) { $keys.Add("$k") } }
            foreach ($k in $keys) {
                $f = if ($k) { "$($p.displayName).$k" } else { "$($p.displayName)" }
                $ov = if ($old.Contains($k)) { $old[$k] } else { '' }
                $nv = if ($new.Contains($k)) { $new[$k] } else { '' }
                if ($both -and ($ov -is [array] -or $nv -is [array])) {
                    # Listen: je Eintrag neu bzw. entfernt (Gross-/Kleinschreibung zaehlt), sonst verschwindet z. B. ein neues Secret hinter der Kuerzung
                    $oa = @(@($ov) | Where-Object { "$_" -ne '' } | ForEach-Object { "$_" }); $na = @(@($nv) | Where-Object { "$_" -ne '' } | ForEach-Object { "$_" })
                    foreach ($x in $na) { if (-not ($oa -ccontains $x)) { & $add $b "$f (neu)" '' $x } }
                    foreach ($x in $oa) { if (-not ($na -ccontains $x)) { & $add $b "$f (entfernt)" $x '' } }
                    continue
                }
                $os = (@($ov) | ForEach-Object { "$_" }) -join ', '; $ns = (@($nv) | ForEach-Object { "$_" }) -join ', '
                # neu angelegt oder geloescht mit langer Liste (live: Rollenlisten bis 5.500 Zeichen): eine Zeile je Eintrag statt Kuerzung
                if (-not $both -and ($ov -is [array] -or $nv -is [array]) -and ("$os$ns").Length -gt $MaxLen) {
                    $i = 0
                    foreach ($x in @(@($ov) + @($nv) | Where-Object { "$_" -ne '' })) { $i++; if ($ov -is [array]) { & $add $b "$f [$i]" "$x" '' } else { & $add $b "$f [$i]" '' "$x" } }
                    continue
                }
                if ($both -and $os -ceq $ns) { continue }
                & $add $b $f $os $ns
            }
        }
    }
    foreach ($d in @($Entry.additionalDetails | Where-Object { $_ })) { & $add 'Weitere Angaben' "$($d.key)" '' "$($d.value)" }
    $all = $rows.ToArray()
    if ($all.Count -gt $MaxRows) { $all = @($all[0..($MaxRows - 1)]) + [pscustomobject]@{ Bereich = 'Hinweis'; Feld = 'gekuerzt'; Vorher = ''; Nachher = "weitere $($rows.Count - $MaxRows) Zeilen nicht angezeigt" } }
    return $all
}

# Heikle Eintraege einer oder mehrerer Arten aus dem Fakt 'audits', neueste zuerst
function Get-HUSecAuditRows($Fact, [string[]]$Kinds = @(), [switch]$WithDetail) {
    if (-not $Fact) { return @() }
    $own = "$($Fact.OwnAppId)"
    $ownSp = if ($Fact.PSObject.Properties['OwnSpId']) { "$($Fact.OwnSpId)" } else { '' }
    # Details nur fuer die gewuenschten Arten (Namensergaenzung braucht alle Zeilen, Details nicht)
    $all = @(foreach ($e in @($Fact.Rows | Where-Object { $_ })) { $k = Get-HUSecAuditKind $e; if ($k) { ConvertTo-HUSecAuditRow $e $own $ownSp -WithDetail:($WithDetail -and (-not $Kinds.Count -or $Kinds -contains $k)) } })
    # fehlende Namen (delegierte Rechte) aus anderen Eintraegen mit derselben Objekt-ID ergaenzen
    $names = @{}
    foreach ($r in $all) { if ($r.ZielId -and $r.ZielName -and -not $names.ContainsKey($r.ZielId)) { $names[$r.ZielId] = $r.ZielName } }
    foreach ($r in $all) {
        if ($r.ZielName) { continue }
        if ($r.ZielId -and $names.ContainsKey($r.ZielId)) { $r.ZielName = $names[$r.ZielId]; $r.Ziel = "$($r.ZielName)$($r.ZielRest)" }
        elseif ($r.ZielRest) { $r.Ziel = "(Name unbekannt)$($r.ZielRest)" }
    }
    $rows = @($all | Where-Object { -not $Kinds.Count -or $Kinds -contains $_.Kind })
    return @($rows | Sort-Object Utc -Descending)
}

# Auswertung einer L-Regel: gezaehlt werden Ziele (z. B. Apps), nicht Ereignisse - je Berechtigung entsteht ein eigener Eintrag.
# Eintraege dieser App zaehlen nicht. -Info: nur Hinweis (Status Info), sonst Abweichung ab einem Ziel.
function Get-HUSecAuditEval($Fact, [string[]]$Kinds, [string]$What, [switch]$Info) {
    $rows = @(Get-HUSecAuditRows $Fact $Kinds)
    $mine = @($rows | Where-Object { -not $_.Eigen })
    $tg = @($mine | ForEach-Object { if ($_.ZielId) { $_.ZielId } else { $_.Ziel } } | Sort-Object -Unique).Count
    $ownN = @($rows | Where-Object { $_.Eigen }).Count
    $d = "$($mine.Count) Ereignis(se) zu $tg $What in $($Fact.Days) Tagen$(if ($ownN) { "; $ownN durch HU-MultiTenant (nicht gezaehlt)" })"
    # Latest: Zeitpunkt (UTC) des neuesten gezaehlten Ereignisses - fuer die Teams-Meldung "neu seit dem Soll-Stand" (keine Personendaten)
    $latest = "$(@($mine | Where-Object { $_.Utc } | Sort-Object Utc -Descending)[0].Utc)"
    if ($Info) { return @{ Status = 'Info'; Count = $tg; Detail = $d; Latest = $latest } }
    if ($tg) { return @{ Status = 'Abweichung'; Count = $tg; Detail = $d; Latest = $latest } }
    return @{ Status = 'OK'; Count = 0; Detail = $d; Latest = '' }
}

# Benannte Orte: Id -> @odata.type (countryNamedLocation / ipNamedLocation)
function Get-HUSecLocTypes($Locs) {
    $h = @{}; foreach ($l in @($Locs | Where-Object { $_ })) { $h["$($l.id)"] = "$($l.'@odata.type')" }
    return $h
}

# A30 (Review 037 B11): Anmelderisiko mittel oder hoch, fuer alle Benutzer oder Admin-Rollen, und Blockieren
# oder MFA/Authentifizierungsstaerke mit Anmeldehaeufigkeit "jedes Mal" (Microsoft-Vorlage risikobasierter bedingter Zugriff)
function Test-HUSecCaRiskOk($P) {
    $lv = @($P.conditions.signInRiskLevels | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() })
    if (-not ($lv -contains 'medium' -or $lv -contains 'high')) { return $false }
    if (-not ((Test-HUSecCaTargetsAll $P) -or @($P.conditions.users.includeRoles | Where-Object { $_ }).Count)) { return $false }
    if (Test-HUSecCaBlocks $P) { return $true }
    $mfa = (@($P.grantControls.builtInControls) -contains 'mfa') -or $P.grantControls.authenticationStrength
    return [bool]($mfa -and "$($P.sessionControls.signInFrequency.frequencyInterval)" -eq 'everyTime')
}

# Richtlinie gilt fuer Gaeste: Gast-/Externen-Typen gewaehlt oder alle Benutzer
function Test-HUSecCaGuests($P) {
    $u = $P.conditions.users
    return [bool]($u.includeGuestsOrExternalUsers -or (@($u.includeUsers) -contains 'All') -or (@($u.includeUsers) -contains 'GuestsOrExternalUsers'))
}
# Anmeldehaeufigkeit in Stunden ("jedes Mal" = 0); $null = keine bzw. ausgeschaltet
function Get-HUSecSifHours($P) {
    $f = $P.sessionControls.signInFrequency
    if (-not $f -or -not [bool]$f.isEnabled) { return $null }
    if ("$($f.frequencyInterval)" -eq 'everyTime') { return 0 }
    $v = 0; if (-not [int]::TryParse("$($f.value)", [ref]$v) -or $v -le 0) { return $null }
    if ("$($f.type)" -eq 'days') { return $v * 24 }
    return $v
}

# Gueltige GUIDs aus einem Sollwert (Liste oder Einzelwert), klein geschrieben; ungueltige werden ignoriert (Review 037 B15)
function Get-HUSecGuidList($Value) {
    $g = [guid]::Empty
    return @(@($Value) | Where-Object { $_ -and [guid]::TryParse("$_", [ref]$g) } | ForEach-Object { "$_".ToLowerInvariant() } | Sort-Object -Unique)
}
# Schnittmenge der wirksam ausgenommenen Benutzer aller V1-Richtlinien
function Get-HUSecV1Common([object[]]$Pols) {
    $p = @($Pols | Where-Object { $_ })
    if (-not $p.Count) { return @() }
    $set = @($p[0].users)
    foreach ($x in $p | Select-Object -Skip 1) { $u = @($x.users); $set = @($set | Where-Object { $u -contains $_ }) }
    return @($set)
}

function Test-HUSecCaHitsBreakGlass($P) {
    return [bool]("$($P.state)" -eq 'enabled' -and ((Test-HUSecCaTargetsAll $P) -or @($P.conditions.users.includeRoles | Where-Object { $_ }).Count) -and (Test-HUSecCaRestricts $P))
}

# Wichtige Admin-Rollen (Rollenvorlagen-IDs laut Microsoft Learn; nicht gegen jeden Tenant verifiziert)
$script:HUSecAdminRoles = [ordered]@{
    '62e90394-69f5-4237-9190-012177145e10' = 'Global Administrator'
    'e8611ab8-c189-46e8-94e1-60213ab1f814' = 'Privileged Role Administrator'
    '194ae4cb-b126-40b2-bd5b-6091b380977d' = 'Security Administrator'
    'fe930be7-5e62-47db-91af-98c3a49a38b1' = 'User Administrator'
    '29232cdf-9323-42fd-ade2-1d097af3e4de' = 'Exchange Administrator'
    'f28a1f50-f6e7-4571-818b-6a12f2af6b6c' = 'SharePoint Administrator'
    '3a2c62db-5318-420d-8d74-23affee5d9d5' = 'Intune Administrator'
    'b1be1c3e-b65d-4f19-8427-f6fa0d97feb9' = 'Conditional Access Administrator'
    '729827e3-9c14-49f7-bb1b-9608f156bbb8' = 'Helpdesk Administrator'
    '966707d0-3269-4727-9be2-8c3a10f19b9d' = 'Password Administrator'
}

# A27: Partner-Gruppen mit ihren Rollen anzeigen (Pruefung 2.6.18 B4). Bekannte hohe Rollen mit Namen zuerst, Rest als Anzahl.
# Rollenvorlagen-IDs laut Microsoft Learn (Microsoft Entra built-in roles); dazu Privileged Authentication Administrator.
function Format-HUSecExtGroups([object[]]$Groups) {
    # Reihenfolge = Gewicht: Global Admin, die beiden "Privileged"-Rollen, dann die uebrigen wichtigen Rollen
    $known = [ordered]@{
        '62e90394-69f5-4237-9190-012177145e10' = 'Global Administrator'
        'e8611ab8-c189-46e8-94e1-60213ab1f814' = 'Privileged Role Administrator'
        '7be44c8a-adaf-4e2a-84d6-ab2649e08a13' = 'Privileged Authentication Administrator'
    }
    foreach ($k in $script:HUSecAdminRoles.Keys) { if (-not $known.Contains($k)) { $known[$k] = $script:HUSecAdminRoles[$k] } }
    $parts = foreach ($g in @($Groups | Where-Object { $_ })) {
        $ids = @(@($g.roles) | ForEach-Object { "$_".ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
        $named = @($known.Keys | Where-Object { $ids -contains $_ } | ForEach-Object { $known[$_] })
        $more = $ids.Count - $named.Count
        $nm = ("$($g.name)" -replace '\s*@\s*\(.*$', '').Trim(); if (-not $nm) { $nm = 'Gruppe' }
        $r = @($named | Select-Object -First 3) -join ', '
        $rest = ($named.Count - [Math]::Min(3, $named.Count)) + $more
        "${nm}: $(if ($r) { $r } else { "$($ids.Count) Rolle(n)" })$(if ($r -and $rest -gt 0) { " und $rest weitere" })"
    }
    return (@($parts) -join '; ')
}

$script:HUSecRules = @(
    @{ Id = 'A01'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Conditional Access: mindestens eine Richtlinie ist aktiv (nicht nur Berichtsmodus)'; Facts = @('ca'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) $true } }
        Eval = { param($F, $B)
            $all = @($F.ca)
            $on = @($all | Where-Object { "$($_.state)" -eq 'enabled' }).Count
            $rep = @($all | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' }).Count
            $off = $all.Count - $on - $rep
            $d = "$on aktiv, $rep nur Berichtsmodus, $off aus"
            if ($on -ge [int]$B.minEnabled) { @{ Status = 'OK'; Count = $on; Detail = $d } } else { @{ Status = 'Abweichung'; Count = $on; Detail = $d } }
        } }
    @{ Id = 'A04'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Legacy-Authentifizierung ist per Richtlinie blockiert'; Facts = @('ca'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) $t = @($P.conditions.clientAppTypes); (Test-HUSecCaTargetsAll $P) -and (Test-HUSecCaBlocks $P) -and ($t -contains 'exchangeActiveSync') -and ($t -contains 'other') } }
        Eval = { param($F, $B)
            $hit = @($F.ca | Where-Object {
                    $t = @($_.conditions.clientAppTypes)
                    (Test-HUSecCaTargetsAll $_) -and (Test-HUSecCaBlocks $_) -and ($t -contains 'exchangeActiveSync') -and ($t -contains 'other')
                })
            $on = @($hit | Where-Object { "$($_.state)" -eq 'enabled' }).Count
            $rep = @($hit | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' }).Count
            if ($on) { @{ Status = 'OK'; Count = $on; Detail = "$on aktive Richtlinie(n)" } }
            elseif ($rep) { @{ Status = 'Abweichung'; Count = 0; Detail = 'nur im Berichtsmodus' } }
            else { @{ Status = 'Abweichung'; Count = 0; Detail = 'keine passende Richtlinie' } }
        } }
    @{ Id = 'A08'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Anzahl Global Administratoren'; Facts = @('ga'); Min = $false; ItemsLabel = 'Konten'; ItemsSort = 'Name'
        Items = { param($F, $B)
            foreach ($r in @($F.ga)) {
                $t = "$($r.principal.'@odata.type')"
                $typ = if ($t -like '*user') { 'Benutzer' } elseif ($t -like '*group') { 'Gruppe' } elseif ($t -like '*servicePrincipal') { 'Dienstprinzipal' } else { $t }
                $nm = if ($t -like '*user') { "$($r.principal.userPrincipalName)" } else { "$($r.principal.displayName)" }
                [pscustomobject]@{ Name = $nm; Typ = $typ; Anzeigename = "$($r.principal.displayName)" }
            }
        }
        Eval = { param($F, $B)
            $rows = @($F.ga)
            $groups = @($rows | Where-Object { "$($_.principal.'@odata.type')" -like '*group' }).Count
            $users = @($rows | Where-Object { "$($_.principal.'@odata.type')" -like '*user' }).Count
            $sps = @($rows | Where-Object { "$($_.principal.'@odata.type')" -like '*servicePrincipal' }).Count
            if ($groups) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Count = $users; Detail = "$groups Gruppe(n) in der Rolle - Mitglieder werden noch nicht aufgeloest"; Complete = $false } }
            $d = "$users Benutzer, $sps Dienstprinzipal(e)"
            if ($users -ge [int]$B.min -and $users -le [int]$B.max) { @{ Status = 'OK'; Count = $users; Detail = $d } } else { @{ Status = 'Abweichung'; Count = $users; Detail = "$d (Soll $($B.min)-$($B.max))" } }
        } }
    @{ Id = 'A14'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Gaeste haben die am staerksten eingeschraenkte Verzeichnisrolle'; Facts = @('authz'); Min = $false
        Eval = { param($F, $B)
            $id = "$($F.authz.guestUserRoleId)"
            if (-not $id) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld guestUserRoleId nicht gefunden'; Complete = $false } }
            if ($id -eq '2af84b1e-32c8-42b7-82bc-daa82404023b') { @{ Status = 'OK'; Detail = 'eingeschraenkt' } }
            elseif ($id -eq '10dae51f-b6af-4016-8d66-8c2a99b929b3') { @{ Status = 'Abweichung'; Detail = 'Standard-Gastrolle (sieht Verzeichnisobjekte)' } }
            else { @{ Status = 'Abweichung'; Detail = 'Gaeste haben Mitglieder-Rechte' } }
        } }
    @{ Id = 'A15'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Gaeste einladen duerfen nur Administratoren und Gast-Einlader'; Facts = @('authz'); Min = $false
        Eval = { param($F, $B)
            $v = "$($F.authz.allowInvitesFrom)"
            if (-not $v) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld allowInvitesFrom nicht gefunden'; Complete = $false } }
            if ($v -in 'adminsAndGuestInviters', 'none') { @{ Status = 'OK'; Detail = $v } } else { @{ Status = 'Abweichung'; Detail = $v } }
        } }
    @{ Id = 'A17'; Area = 'Entra'; Sev = 'Kritisch'; Title = 'Benutzer duerfen Apps nicht selbst zustimmen (User Consent)'; Facts = @('authz'); Min = $true
        Eval = { param($F, $B)
            $d = $F.authz.defaultUserRolePermissions
            $prop = $null
            if ($d -and $d.PSObject.Properties['permissionGrantPoliciesAssigned']) { $prop = $d.permissionGrantPoliciesAssigned }
            elseif ($F.authz.PSObject.Properties['permissionGrantPolicyIdsAssignedToDefaultUserRole']) { $prop = $F.authz.permissionGrantPolicyIdsAssignedToDefaultUserRole }
            else { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld fuer Consent-Richtlinien nicht gefunden'; Complete = $false } }
            # Sollwert A17 allowed: keine (Standard) | gering (-low) | empfohlen (-low und -recommended); Legacy (alle Apps) nie ok
            $al = "$($B.allowed)".ToLowerInvariant()
            $okRx = $(if ($al -eq 'empfohlen') { '(-low|recommended)$' } elseif ($al -eq 'gering') { '-low$' } else { '^$' })
            $allList = @(@($prop) | Where-Object { "$_" -like 'ManagePermissionGrantsForSelf.*' })
            $badList = @($allList | Where-Object { "$_" -notmatch $okRx })
            $bad = $badList.Count
            $names = @($badList | ForEach-Object {
                    switch -Wildcard ("$_") {
                        '*legacy' { 'alle Apps (Legacy)' }
                        '*-low' { 'verifizierte Herausgeber, schwache Berechtigungen' }
                        '*recommended' { 'von Microsoft verwaltet (empfohlen)' }
                        default { ("$_" -replace '^ManagePermissionGrantsForSelf\.', '') }
                    }
                }) -join '; '
            $okNames = @($allList | Where-Object { "$_" -match $okRx } | ForEach-Object { if ("$_" -like '*-low') { 'verifizierte Herausgeber, schwache Berechtigungen' } else { 'von Microsoft verwaltet (empfohlen)' } }) -join '; '
            if ($bad -eq 0) { @{ Status = 'OK'; Count = 0; Detail = $(if ($okNames) { "erlaubt laut Sollwert A17 ($al): $okNames" } else { 'kein Benutzer-Consent' }) } }
            else { @{ Status = 'Abweichung'; Count = $bad; Detail = "Benutzer-Consent aktiv: $names$(if ($al -ne 'keine' -and $al) { " (Sollwert A17 erlaubt: $al)" })" } }
        } }
    @{ Id = 'V5'; Area = 'Entra'; Sev = 'Kritisch'; Title = 'MFA-Grundschutz vorhanden (Security Defaults oder CA-Richtlinie fuer alle)'; Facts = @('ca', 'secdef'); Min = $true; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B)
            $want = @($B.policies | Where-Object { "$_".Trim() })
            # mit Sollwert policies (und ohne Security Defaults) zaehlen nur die genannten Richtlinien
            if ($want.Count -and -not [bool]$F.secdef.isEnabled) { Get-HUSecPolicyItems $F.ca { param($P) [bool]@($want | Where-Object { Test-HUSecPolicyNameMatch $_ "$($P.displayName)" }).Count } }
            else { Get-HUSecPolicyItems $F.ca { param($P) ((Test-HUSecCaMfaAny $P) -and (Test-HUSecCaTargetsAll $P)) -or [bool]@($want | Where-Object { Test-HUSecPolicyNameMatch $_ "$($P.displayName)" }).Count } }
        }
        Eval = { param($F, $B)
            $sd = [bool]$F.secdef.isEnabled
            # Sollwert V5 policies: diese Richtlinien zusammen gelten als Grundschutz (alle vorhanden und aktiv)
            $want = @($B.policies | Where-Object { "$_".Trim() })
            if (-not $sd -and $want.Count) {
                $miss = @(); $off = @()
                foreach ($w in $want) {
                    $hit = @($F.ca | Where-Object { Test-HUSecPolicyNameMatch $w "$($_.displayName)" })
                    if (-not $hit.Count) { $miss += $w } elseif (-not @($hit | Where-Object { "$($_.state)" -eq 'enabled' }).Count) { $off += $(if (@($hit | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' }).Count) { "$w (nur Bericht)" } else { $w }) }
                }
                if (-not $miss.Count -and -not $off.Count) { return @{ Status = 'OK'; Count = $want.Count; Detail = "Grundschutz laut Sollwert: alle $($want.Count) Richtlinien aktiv ($($want -join ', '))" } }
                $txt = @(); if ($miss.Count) { $txt += "fehlt: $($miss -join ', ')" }; if ($off.Count) { $txt += "nicht aktiv: $($off -join ', ')" }
                return @{ Status = 'Abweichung'; Count = ($miss.Count + $off.Count); Detail = "Grundschutz laut Sollwert unvollstaendig - $($txt -join '; ')" }
            }
            $mfa = @($F.ca | Where-Object {
                    "$($_.state)" -eq 'enabled' -and (Test-HUSecCaTargetsAll $_) -and (@($_.conditions.applications.includeApplications) -contains 'All') -and
                    ((@($_.grantControls.builtInControls) -contains 'mfa') -or $_.grantControls.authenticationStrength)
                }).Count
            if ($sd -or $mfa) { @{ Status = 'OK'; Count = $mfa; Detail = "Security Defaults $(if ($sd) { 'an' } else { 'aus' }), $mfa CA-Richtlinie(n) mit MFA fuer alle" } }
            else { @{ Status = 'Abweichung'; Count = 0; Detail = 'Security Defaults aus und keine aktive MFA-Richtlinie fuer alle' } }
        } }
    @{ Id = 'A02'; Area = 'Entra'; Sev = 'Kritisch'; Title = 'MFA fuer Administratoren erzwungen (wichtige Admin-Rollen abgedeckt)'; Facts = @('ca', 'secdef'); Min = $true; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) (Test-HUSecCaMfaAny $P) -and ((Test-HUSecCaTargetsAll $P) -or @($P.conditions.users.includeRoles | Where-Object { $_ }).Count) } }
        Eval = { param($F, $B)
            if ([bool]$F.secdef.isEnabled) { return @{ Status = 'OK'; Count = 0; Detail = 'Security Defaults an (MFA fuer Administratoren)' } }
            $pols = @($F.ca | Where-Object { Test-HUSecCaMfa $_ })
            $exU = @($pols | ForEach-Object { @($_.conditions.users.excludeUsers) } | Where-Object { $_ } | Sort-Object -Unique).Count
            $exG = @($pols | ForEach-Object { @($_.conditions.users.excludeGroups) } | Where-Object { $_ } | Sort-Object -Unique).Count
            $ex = if ($exU -or $exG) { " | Ausgenommen in diesen Richtlinien: $exU Benutzer, $exG Gruppe(n) - bitte pruefen (nur Notfallkonten)" } else { '' }
            if (@($pols | Where-Object { Test-HUSecCaTargetsAll $_ }).Count) { return @{ Status = 'OK'; Count = 0; Detail = "MFA-Richtlinie fuer alle Benutzer deckt Administratoren ab$ex" } }
            $cov = @($pols | ForEach-Object { @($_.conditions.users.includeRoles) } | ForEach-Object { "$_".ToLowerInvariant() })
            $miss = @($script:HUSecAdminRoles.Keys | Where-Object { $cov -notcontains $_ } | ForEach-Object { $script:HUSecAdminRoles[$_] })
            if ($miss.Count -eq 0) { @{ Status = 'OK'; Count = 0; Detail = "alle geprueften Admin-Rollen durch MFA-Richtlinien abgedeckt$ex" } }
            else { @{ Status = 'Abweichung'; Count = $miss.Count; Detail = "ohne MFA-Richtlinie: $($miss -join ', ')$ex" } }
        } }
    @{ Id = 'A03'; Area = 'Entra'; Sev = 'Hoch'; Title = 'MFA gilt auch fuer Gaeste'; Facts = @('ca', 'secdef'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) (Test-HUSecCaMfaAny $P) -and ((Test-HUSecCaTargetsAll $P) -or ($P.conditions.users.includeGuestsOrExternalUsers -and "$($P.conditions.users.includeGuestsOrExternalUsers.guestOrExternalUserTypes)" -like '*b2bCollaborationGuest*')) } }
        Eval = { param($F, $B)
            if ([bool]$F.secdef.isEnabled) { return @{ Status = 'OK'; Count = 0; Detail = 'Security Defaults an' } }
            $pols = @($F.ca | Where-Object { Test-HUSecCaMfa $_ })
            $grp = @($pols | Where-Object { @($_.conditions.users.includeGroups).Count }).Count
            $hit = @($pols | Where-Object { (Test-HUSecCaTargetsAll $_) -or ($_.conditions.users.includeGuestsOrExternalUsers -and "$($_.conditions.users.includeGuestsOrExternalUsers.guestOrExternalUserTypes)" -like '*b2bCollaborationGuest*') }).Count
            if ($hit) { @{ Status = 'OK'; Count = $hit; Detail = "$hit MFA-Richtlinie(n) gelten fuer Gaeste. Gruppenbasierte MFA-Richtlinien (Lehrer, Schueler): $grp - ob alle Gruppen abgedeckt sind, wird noch nicht geprueft" } }
            else { @{ Status = 'Abweichung'; Count = 0; Detail = "keine aktive MFA-Richtlinie fuer Gaeste ($grp gruppenbasierte MFA-Richtlinie(n) vorhanden)" } }
        } }
    @{ Id = 'A09'; Area = 'Entra'; Sev = 'Kritisch'; Title = 'Administratoren haben MFA registriert'; Facts = @('reg', 'disabled'); Min = $true; ItemsSignIn = $true
        Items = { param($F, $B)
            $dis = @{}; foreach ($x in @($F.disabled)) { $dis["$($x.id)"] = $true }
            @($F.reg | Where-Object { ($_.isMfaRegistered -eq $false) -and -not $dis.ContainsKey("$($_.id)") } | ForEach-Object {
                    [pscustomobject]@{ Anmeldename = "$($_.userPrincipalName)"; Anzeigename = "$($_.userDisplayName)"; Methoden = (@($_.methodsRegistered) -join ', '); __Id = "$($_.id)" }
                })
        }
        Eval = { param($F, $B)
            $dis = @{}; foreach ($x in @($F.disabled)) { $dis["$($x.id)"] = $true }
            $all = @($F.reg)
            $adm = @($all | Where-Object { -not $dis.ContainsKey("$($_.id)") })
            $nDis = $all.Count - $adm.Count
            if (-not $adm.Count) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'keine Administratoren in den Registrierungsdaten gefunden'; Complete = $false } }
            $no = @($adm | Where-Object { $_.isMfaRegistered -eq $false }).Count
            $d = "$no von $($adm.Count) Administratoren ohne MFA-Registrierung (erlaubt: $($B.allowedWithout), z.B. Notfallkonten)"
            if ($nDis -gt 0) { $d += "; $nDis deaktivierte Konten nicht gezaehlt" }
            if ($no -gt [int]$B.allowedWithout) { @{ Status = 'Abweichung'; Count = $no; Detail = $d } } else { @{ Status = 'OK'; Count = $no; Detail = $d } }
        } }
    @{ Id = 'V15'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Berichte verbergen Benutzer-, Gruppen- und Standortnamen'; Facts = @('repset'); Min = $false
        Eval = { param($F, $B)
            if (-not $F.repset.PSObject.Properties['displayConcealedNames']) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld displayConcealedNames nicht gefunden'; Complete = $false } }
            if ($F.repset.displayConcealedNames -eq $true) { @{ Status = 'OK'; Count = 0; Detail = 'Namen in Berichten sind verborgen' } }
            else { @{ Status = 'Abweichung'; Count = 0; Detail = 'Namen in Admin-Berichten sind sichtbar' } }
        } }
    @{ Id = 'A19'; Area = 'Apps'; Sev = 'Hoch'; Title = 'Zugangsdaten von App-Registrierungen laufen ab oder sind abgelaufen'; Facts = @('apps'); Min = $false; ItemsLabel = 'Apps'; ItemsSort = 'LaeuftAb'
        Items = { param($F, $B)
            $now = Get-Date; $soon = $now.AddDays([int]$B.warnDays)
            foreach ($a in @($F.apps)) {
                $ends = @(@($a.passwordCredentials) + @($a.keyCredentials) | Where-Object { $_ -and $_.endDateTime } | ForEach-Object { [datetime]$_.endDateTime })
                if (-not $ends.Count) { continue }
                $last = ($ends | Measure-Object -Maximum).Maximum
                if ($last -lt $now) { $st = 'abgelaufen' } elseif ($last -lt $soon) { $st = 'laeuft bald ab' } else { continue }
                [pscustomobject]@{ App = "$($a.displayName)"; Status = $st; LaeuftAb = $last.ToString('yyyy-MM-dd'); AppId = "$($a.id)" }
            }
        }
        Eval = { param($F, $B)
            $now = Get-Date; $soon = $now.AddDays([int]$B.warnDays)
            $exp = New-Object System.Collections.Generic.List[string]; $near = New-Object System.Collections.Generic.List[string]
            foreach ($a in @($F.apps)) {
                $ends = @(@($a.passwordCredentials) + @($a.keyCredentials) | Where-Object { $_ -and $_.endDateTime } | ForEach-Object { [datetime]$_.endDateTime })
                if (-not $ends.Count) { continue }
                $last = ($ends | Measure-Object -Maximum).Maximum
                if ($last -lt $now) { $exp.Add("$($a.displayName)") } elseif ($last -lt $soon) { $near.Add("$($a.displayName)") }
            }
            $n = $exp.Count + $near.Count
            if ($n -eq 0) { return @{ Status = 'OK'; Count = 0; Detail = "keine App mit abgelaufenen oder bald ablaufenden Zugangsdaten ($(@($F.apps).Count) Apps)" } }
            $names = @(@($near) + @($exp) | Select-Object -First 3) -join ', '
            @{ Status = 'Abweichung'; Count = $n; Detail = "$($near.Count) laufen in $($B.warnDays) Tagen ab, $($exp.Count) bereits abgelaufen (jeweils ohne neuere Zugangsdaten), z.B. $names" }
        } }
    @{ Id = 'E01'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Compliance-Richtlinien vorhanden und zugewiesen'; Facts = @('compl'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B)
            foreach ($c in @($F.compl)) {
                $n = @($c.assignments).Count
                [pscustomobject]@{ Richtlinie = "$($c.displayName)"; Zuweisungen = $n; Plattform = ("$($c.'@odata.type')" -replace '^#microsoft.graph.', ''); Ergebnis = $(if ($n) { 'zugewiesen' } else { 'KEINE Zuweisung' }) }
            }
        }
        Eval = { param($F, $B)
            $n = @($F.compl).Count
            if ($n -eq 0) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'keine Compliance-Richtlinie vorhanden' } }
            $un = @($F.compl | Where-Object { @($_.assignments).Count -eq 0 }).Count
            if ($un) { @{ Status = 'Abweichung'; Count = $un; Detail = "$un von $n Richtlinie(n) ohne Zuweisung" } } else { @{ Status = 'OK'; Count = $n; Detail = "$n Richtlinie(n), alle zugewiesen" } }
        } }
    @{ Id = 'E03'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Anteil nicht konformer Geraete ist niedrig'; Facts = @('devs'); Min = $false; ItemsLabel = 'Geraete'; ItemsSort = 'Geraet'
        Items = { param($F, $B)
            foreach ($d in @($F.devs | Where-Object { "$($_.complianceState)" -eq 'noncompliant' })) {
                [pscustomobject]@{ Geraet = "$($d.deviceName)"; Benutzer = "$($d.userPrincipalName)"; System = "$($d.operatingSystem)" }
            }
        }
        Eval = { param($F, $B)
            $total = @($F.devs).Count
            if ($total -eq 0) { return @{ Status = 'Info'; Count = 0; Detail = 'keine verwalteten Geraete' } }
            $nc = @($F.devs | Where-Object { "$($_.complianceState)" -eq 'noncompliant' }).Count
            $pct = [math]::Round(100.0 * $nc / $total, 1)
            $d = "$nc von $total Geraeten nicht konform ($pct %, Grenze $($B.maxPercent) %)"
            if ($pct -gt [double]$B.maxPercent) { @{ Status = 'Abweichung'; Count = $nc; Detail = $d } } else { @{ Status = 'OK'; Count = $nc; Detail = $d } }
        } }
    @{ Id = 'E04'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Windows-Geraete sind verschluesselt (BitLocker)'; Facts = @('devs'); Min = $false; ItemsLabel = 'Geraete'; ItemsSort = 'Geraet'
        Items = { param($F, $B)
            foreach ($d in @($F.devs | Where-Object { "$($_.operatingSystem)" -eq 'Windows' -and $_.isEncrypted -eq $false })) {
                [pscustomobject]@{ Geraet = "$($d.deviceName)"; Benutzer = "$($d.userPrincipalName)" }
            }
        }
        Eval = { param($F, $B)
            $w = @($F.devs | Where-Object { "$($_.operatingSystem)" -eq 'Windows' })
            if (-not $w.Count) { return @{ Status = 'Info'; Count = 0; Detail = 'keine verwalteten Windows-Geraete' } }
            $un = @($w | Where-Object { $_.isEncrypted -eq $false }).Count
            $pct = [math]::Round(100.0 * ($w.Count - $un) / $w.Count, 1)
            $d = "$($w.Count - $un) von $($w.Count) Windows-Geraeten verschluesselt ($pct %, Soll mindestens $($B.minPercent) %)"
            if ($pct -lt [double]$B.minPercent) { @{ Status = 'Abweichung'; Count = $un; Detail = $d } } else { @{ Status = 'OK'; Count = $un; Detail = $d } }
        } }
    @{ Id = 'E05'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Geraete ohne Compliance-Richtlinie gelten als nicht konform'; Facts = @('dmset'); Min = $false
        Eval = { param($F, $B)
            if ($F.dmset.PSObject.Properties['Manual']) { return @{ Status = 'NichtPruefbar'; Reason = 'Manuell'; Detail = 'Graph liefert diese Einstellung der App nicht (im Betrieb bestaetigt) - bitte im Intune Admin Center selbst pruefen: Endpoint-Sicherheit > Geraetekompatibilitaet > Compliancerichtlinieneinstellungen'; Complete = $false } }
            $st = $F.dmset.settings
            if (-not $st -or -not $st.PSObject.Properties['secureByDefault']) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Einstellung wird nicht geliefert'; Complete = $false } }
            $d = "Geraete ohne Richtlinie gelten als $(if ($st.secureByDefault -eq $true) { 'nicht konform' } else { 'konform (Standard)' }); Gueltigkeit des Compliance-Status: $($st.deviceComplianceCheckinThresholdDays) Tage"
            if ($st.secureByDefault -eq $true) { @{ Status = 'OK'; Count = 0; Detail = $d } } else { @{ Status = 'Abweichung'; Count = 1; Detail = $d } }
        } }
    @{ Id = 'E06'; Area = 'Intune'; Sev = 'Mittel'; Title = 'Windows-Compliance verlangt eine Mindestversion des Betriebssystems'; Facts = @('compl'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'; Export = $true
        Items = { param($F, $B) foreach ($c in @($F.compl | Where-Object { "$($_.'@odata.type')" -eq '#microsoft.graph.windows10CompliancePolicy' })) { [pscustomobject]@{ Richtlinie = "$($c.displayName)"; MindestVersion = "$($c.osMinimumVersion)"; Zuweisungen = @($c.assignments).Count } } }
        Eval = { param($F, $B)
            $w = @($F.compl | Where-Object { "$($_.'@odata.type')" -eq '#microsoft.graph.windows10CompliancePolicy' })
            if (-not $w.Count) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'keine Windows-Compliance-Richtlinie' } }
            $ok = @($w | Where-Object { "$($_.osMinimumVersion)" -and @($_.assignments).Count })
            if ($ok.Count) { return @{ Status = 'OK'; Count = 0; Detail = "Mindestversion $(@($ok | ForEach-Object { "$($_.osMinimumVersion)" } | Sort-Object -Unique) -join ', ') ($($ok.Count) zugewiesene Richtlinie(n))" } }
            @{ Status = 'Abweichung'; Count = 0; Detail = "$($w.Count) Windows-Richtlinie(n), keine zugewiesene mit Mindestversion" }
        } }
    @{ Id = 'E07'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Update-Ring fuer Windows zugewiesen, Qualitaetsupdates nur kurz zurueckgestellt'; Facts = @('devcfg'); Min = $false; ItemsLabel = 'Update-Ringe'; ItemsSort = 'Ring'; Export = $true
        Items = { param($F, $B) foreach ($c in @($F.devcfg | Where-Object { "$($_.'@odata.type')" -eq '#microsoft.graph.windowsUpdateForBusinessConfiguration' })) { [pscustomobject]@{ Ring = "$($c.displayName)"; QualitaetTage = $c.qualityUpdatesDeferralPeriodInDays; FeatureTage = $c.featureUpdatesDeferralPeriodInDays; Zuweisungen = @($c.assignments).Count } } }
        Eval = { param($F, $B)
            $r = @($F.devcfg | Where-Object { "$($_.'@odata.type')" -eq '#microsoft.graph.windowsUpdateForBusinessConfiguration' })
            $on = @($r | Where-Object { @($_.assignments).Count })
            if (-not $on.Count) { return @{ Status = 'Abweichung'; Count = 0; Detail = $(if ($r.Count) { "$($r.Count) Update-Ring(e), keiner zugewiesen" } else { 'kein Update-Ring in Intune' }) } }
            $max = [int]$B.maxQualityDays
            $slow = @($on | Where-Object { [int]$_.qualityUpdatesDeferralPeriodInDays -gt $max })
            $d = "$($on.Count) zugewiesene(r) Ring(e), Qualitaetsupdates zurueckgestellt: $(@($on | ForEach-Object { [int]$_.qualityUpdatesDeferralPeriodInDays } | Sort-Object -Unique) -join ', ') Tag(e) (erlaubt $max)"
            if ($slow.Count) { @{ Status = 'Abweichung'; Count = $slow.Count; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'E08'; Area = 'Intune'; Sev = 'Hoch'; Title = 'BitLocker-Richtlinie (Datentraegerverschluesselung) vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -in 'DiskEncryption', 'Baseline' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'DiskEncryption' 'Verschluesselungs' } }
    @{ Id = 'E09'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Defender-Antivirus-Richtlinie vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -in 'Antivirus', 'Baseline' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'Antivirus' 'Antivirus' } }
    @{ Id = 'E10'; Area = 'Intune'; Sev = 'Mittel'; Title = 'Firewall-Richtlinie vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -in 'Firewall', 'Baseline' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'Firewall' 'Firewall' } }
    @{ Id = 'E11'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Windows LAPS (wechselndes Kennwort fuer das lokale Admin-Konto) vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -eq 'AccountProtection' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'AccountProtection' 'LAPS' -NoBaseline -Where { "$($_.Vorlage) $($_.Name)" -match 'LAPS|Local admin|Lokale.*Admin' } } }
    @{ Id = 'E13'; Area = 'Intune'; Sev = 'Mittel'; Title = 'Regeln zur Verringerung der Angriffsflaeche (ASR) vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -eq 'ASR' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'ASR' 'ASR' -NoBaseline } }
    @{ Id = 'E14'; Area = 'Intune'; Sev = 'Mittel'; Title = 'Defender for Endpoint: Onboarding-Richtlinie (EDR) vorhanden und zugewiesen'; Facts = @('esec'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Name'; Export = $true
        Items = { param($F, $B) @($F.esec | Where-Object { $_ -and $_.Art -eq 'EDR' }) }
        Eval = { param($F, $B) Get-HUSecEsecResult $F.esec 'EDR' 'EDR' -NoBaseline } }
    @{ Id = 'E15'; Area = 'Intune'; Sev = 'Mittel'; Title = 'Defender for Endpoint ist mit Intune verbunden'; Facts = @('mtd'); Min = $false
        Eval = { param($F, $B)
            # Kennung des Defender-for-Endpoint-Connectors in Intune (bekannte feste ID; Microsoft Learn nennt sie nicht ausdruecklich)
            $c = @($F.mtd | Where-Object { "$($_.id)" -eq 'fc780465-2017-40d4-a0c5-307022471b92' }) | Select-Object -First 1
            if (-not $c) { return @{ Status = 'Abweichung'; Count = 1; Detail = 'Connector zu Defender for Endpoint nicht eingerichtet' } }
            $hb = ConvertTo-HUSecUtc $c.lastHeartbeatDateTime
            $d = "Status $($c.partnerState)$(if ($hb) { ", letzter Kontakt $($hb.ToLocalTime().ToString('dd.MM.yyyy HH:mm', [cultureinfo]::InvariantCulture))" })"
            if ("$($c.partnerState)" -in 'enabled', 'available') { @{ Status = 'OK'; Count = 0; Detail = $d } } else { @{ Status = 'Abweichung'; Count = 1; Detail = $d } }
        } }
    @{ Id = 'E16'; Area = 'Intune'; Sev = 'Hoch'; Title = 'Keine offenen Defender-Alarme mit Schweregrad hoch oder mittel'; Facts = @('alerts'); Min = $false; ItemsLabel = 'Alarme'
        Items = { param($F, $B)
            foreach ($a in @($F.alerts | Where-Object { $_ -and "$($_.severity)" -in 'high', 'medium' } | Sort-Object { "$($_.createdDateTime)" } -Descending)) {
                $t = ConvertTo-HUSecUtc $a.createdDateTime
                [pscustomobject]@{ Alarm = "$($a.title)"; Schweregrad = "$($a.severity)"; Status = "$($a.status)"; Erkannt = $(if ($t) { $t.ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' }); Quelle = "$($a.serviceSource)" }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.alerts | Where-Object { $_ })
            $hm = @($all | Where-Object { "$($_.severity)" -in 'high', 'medium' })
            $d = "$($all.Count) offene(r) Alarm(e), davon $(@($hm | Where-Object { "$($_.severity)" -eq 'high' }).Count) hoch und $(@($hm | Where-Object { "$($_.severity)" -eq 'medium' }).Count) mittel"
            if ($hm.Count) { @{ Status = 'Abweichung'; Count = $hm.Count; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'E12'; Area = 'Intune'; Sev = 'Niedrig'; Title = 'Geraete ohne Sync seit langer Zeit (zur Kenntnis)'; Facts = @('devs'); Min = $false; ItemsLabel = 'Geraete'; ItemsSort = 'LetzterSync'
        Items = { param($F, $B)
            $lim = [datetime]::UtcNow.AddDays(-[int]$B.staleDays)
            foreach ($d in @($F.devs | Where-Object { $_ })) {
                $t = ConvertTo-HUSecUtc $d.lastSyncDateTime
                if ($t -and $t -lt $lim) { [pscustomobject]@{ Geraet = "$($d.deviceName)"; Benutzer = "$($d.userPrincipalName)"; System = "$($d.operatingSystem)"; LetzterSync = $t.ToLocalTime().ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) } }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.devs | Where-Object { $_ })
            $lim = [datetime]::UtcNow.AddDays(-[int]$B.staleDays)
            $n = @($all | Where-Object { $t = ConvertTo-HUSecUtc $_.lastSyncDateTime; $t -and $t -lt $lim }).Count
            @{ Status = 'Info'; Count = $n; Detail = "$n von $($all.Count) Geraeten ohne Sync seit mehr als $($B.staleDays) Tagen" }
        } }
    @{ Id = 'K01'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Keine aktiven Konten, die lange nicht angemeldet waren'; Facts = @('usersx', 'k01grp'); Min = $false; ItemsLabel = 'Konten'; ItemsSort = 'LetzteAnmeldung'
        Items = { param($F, $B) Get-HUSecK01 $F $B -Items }
        Eval = { param($F, $B)
            $x = Get-HUSecK01 $F $B
            $scope = if ($F.k01grp.Groups) { "Mitglieder von $($F.k01grp.Groups) Gruppe(n)" } else { 'alle Konten' }
            $d = "$($x.Stale) von $($x.Checked) aktiven Konten ($scope) seit mehr als $($B.staleDays) Tagen nicht erfolgreich angemeldet, davon $($x.Never) nie; neuere Konten nicht gezaehlt"
            if ($x.Stale) { @{ Status = 'Abweichung'; Count = $x.Stale; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'K02'; Area = 'Entra'; Sev = 'Niedrig'; Title = 'Deaktivierte Konten belegen keine Lizenzen'; Facts = @('usersx'); Min = $false; ItemsLabel = 'Konten'; ItemsSort = 'Konto'
        Items = { param($F, $B) foreach ($u in @($F.usersx | Where-Object { $_ -and $_.accountEnabled -eq $false -and @($_.assignedLicenses).Count })) { [pscustomobject]@{ Konto = "$($u.userPrincipalName)"; Name = "$($u.displayName)"; Lizenzen = @($u.assignedLicenses).Count; AusAD = $(if ($u.onPremisesSyncEnabled -eq $true) { 'ja' } else { 'nein' }) } } }
        Eval = { param($F, $B)
            $n = @($F.usersx | Where-Object { $_ -and $_.accountEnabled -eq $false -and @($_.assignedLicenses).Count }).Count
            if ($n) { @{ Status = 'Abweichung'; Count = $n; Detail = "$n deaktivierte(s) Konto/Konten mit Lizenz" } } else { @{ Status = 'OK'; Count = 0; Detail = 'keine deaktivierten Konten mit Lizenz' } }
        } }
    @{ Id = 'K03'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Lizenzen sind nicht aufgebraucht oder ueberbucht'; Facts = @('skus'); Min = $false; ItemsLabel = 'Lizenzen'; ItemsSort = 'Lizenz'; Export = $true
        Items = { param($F, $B)
            foreach ($k in @($F.skus | Where-Object { $_ -and [int]$_.prepaidUnits.enabled -gt 0 })) {
                $e = [int]$k.prepaidUnits.enabled; $c = [int]$k.consumedUnits
                $pz = [math]::Round(100.0 * $c / $e, 1)
                # Spalte Bewertung: "abweichend ..." faerbt die Zeile im Ergebnisfenster dezent ein (global)
                $bw = if ($c -gt $e) { "abweichend: ueberbucht ($($c - $e) zu viel)" } elseif ((100.0 * $c / $e) -ge [double]$B.maxPercent) { "abweichend: ab $([double]$B.maxPercent) %" } else { '' }
                [pscustomobject]@{ Lizenz = "$($k.skuPartNumber)"; Belegt = $c; Vorhanden = $e; Prozent = $pz; Status = "$($k.capabilityStatus)"; Bewertung = $bw }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.skus | Where-Object { $_ -and [int]$_.prepaidUnits.enabled -gt 0 })
            $max = [double]$B.maxPercent
            $over = @($all | Where-Object { [int]$_.consumedUnits -gt [int]$_.prepaidUnits.enabled })
            $near = @($all | Where-Object { [int]$_.consumedUnits -le [int]$_.prepaidUnits.enabled -and (100.0 * [int]$_.consumedUnits / [int]$_.prepaidUnits.enabled) -ge $max })
            $txt = { param($l) @($l | ForEach-Object { "$($_.skuPartNumber) $([int]$_.consumedUnits)/$([int]$_.prepaidUnits.enabled)" }) -join ', ' }
            if ($over.Count -or $near.Count) { return @{ Status = 'Abweichung'; Count = $over.Count + $near.Count; Detail = "$(if ($over.Count) { "ueberbucht: $(& $txt $over)" })$(if ($over.Count -and $near.Count) { '; ' })$(if ($near.Count) { "ab $max %: $(& $txt $near)" })" } }
            @{ Status = 'OK'; Count = 0; Detail = "$($all.Count) Lizenzart(en), keine ueber $max %" }
        } }
    @{ Id = 'K04'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine Haeufung falscher Kennwoerter je Konto (letzte 24 Stunden)'; Facts = @('signfail'); Min = $false; ItemsLabel = 'Konten'; ItemsSort = 'Konto'
        Items = { param($F, $B)
            foreach ($g in @($F.signfail | Where-Object { $_ } | Group-Object { "$($_.userPrincipalName)".ToLowerInvariant() } | Sort-Object Count -Descending)) {
                [pscustomobject]@{ Konto = "$($g.Group[0].userPrincipalName)"; Fehlversuche = $g.Count; Laender = (@($g.Group | ForEach-Object { "$($_.location.countryOrRegion)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', '); Adressen = @($g.Group | ForEach-Object { "$($_.ipAddress)" } | Sort-Object -Unique).Count; Ueber = $(if ($g.Count -ge [int]$B.maxFailed) { 'ja' } else { '' }); Bewertung = $(if ($g.Count -ge [int]$B.maxFailed) { "abweichend: ab $([int]$B.maxFailed) Fehlversuchen" } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.signfail | Where-Object { $_ })
            $grp = @($all | Group-Object { "$($_.userPrincipalName)".ToLowerInvariant() })
            $hit = @($grp | Where-Object { $_.Count -ge [int]$B.maxFailed })
            $d = "$($all.Count) falsche(s) Kennwort/Kennwoerter bei $($grp.Count) Konto/Konten in 24 Stunden; $($hit.Count) Konto/Konten mit mindestens $($B.maxFailed)"
            if ($hit.Count) { @{ Status = 'Abweichung'; Count = $hit.Count; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'K05'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Keine erfolgreichen Anmeldungen aus nicht erlaubten Laendern (letzte 24 Stunden)'; Facts = @('signok'); Min = $false; ItemsLabel = 'Anmeldungen'; ItemsSort = 'Konto'
        Items = { param($F, $B)
            # zusammengefasst: eine Zeile je Konto, Land und Ort
            foreach ($g in @(Get-HUSecK05 $F $B | Group-Object { "$($_.userPrincipalName)|$($_.location.countryOrRegion)|$($_.location.city)".ToLowerInvariant() })) {
                $ts = @($g.Group | ForEach-Object { ConvertTo-HUSecUtc $_.createdDateTime } | Where-Object { $_ } | Sort-Object)
                $f = $g.Group[0]
                [pscustomobject]@{ Konto = "$($f.userPrincipalName)"; Land = "$($f.location.countryOrRegion)"; Ort = "$($f.location.city)"; Anzahl = $g.Count
                    Apps = (@($g.Group | ForEach-Object { "$($_.appDisplayName)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
                    Adressen = (@($g.Group | ForEach-Object { "$($_.ipAddress)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
                    Erste = $(if ($ts.Count) { $ts[0].ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' })
                    Letzte = $(if ($ts.Count) { $ts[-1].ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $ok = @(@($B.countries) | ForEach-Object { "$_".ToUpperInvariant() })
            $all = @($F.signok | Where-Object { $_ })
            $out = @(Get-HUSecK05 $F $B)
            $skip = @(@($B.accounts) | Where-Object { "$_" }).Count
            $acc = @($out | ForEach-Object { "$($_.userPrincipalName)".ToLowerInvariant() } | Sort-Object -Unique).Count
            $d = "$($all.Count) erfolgreiche Anmeldung(en) in 24 Stunden, $($out.Count) aus anderen Laendern als $($ok -join ', ') ($acc Konto/Konten$(if ($out.Count) { ": $(@($out | ForEach-Object { "$($_.location.countryOrRegion)" } | Sort-Object -Unique) -join ', ')" }))$(if ($skip) { "; $skip Konto/Konten ausgenommen (Sollwert)" })"
            if ($out.Count) { @{ Status = 'Abweichung'; Count = $acc; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'K06'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine gefaehrdeten Benutzer (ID Protection, nur mit Entra ID P2)'; Facts = @('riskyu'); Min = $false; ItemsLabel = 'Benutzer'; ItemsSort = 'Benutzer'
        Items = { param($F, $B)
            foreach ($u in @($F.riskyu | Where-Object { $_ })) {
                $t = ConvertTo-HUSecUtc $u.riskLastUpdatedDateTime
                [pscustomobject]@{ Name = "$($u.userDisplayName)"; Benutzer = "$($u.userPrincipalName)"; Risikostufe = "$($u.riskLevel)"; Zustand = "$($u.riskState)"; Aktualisiert = $(if ($t) { $t.ToLocalTime().ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.riskyu | Where-Object { $_ })
            $hm = @($all | Where-Object { "$($_.riskLevel)" -in 'high', 'medium' }).Count
            if ($all.Count) { @{ Status = 'Abweichung'; Count = $all.Count; Detail = "$($all.Count) gefaehrdete(r) Benutzer, davon $hm mit Risiko hoch oder mittel (Risikostufe 'hidden' oder 'none' = ohne P2 nicht sichtbar)" } }
            else { @{ Status = 'OK'; Count = 0; Detail = 'keine gefaehrdeten Benutzer' } }
        } }
    @{ Id = 'K07'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine riskanten Anmeldungen mit angenommenem Kennwort (erfolgreich oder erst danach gestoppt; Anmeldeprotokoll)'; Facts = @('signrisk'); Min = $false; Rolling = $true; RollingCount = $true; CardDetail = $true; ItemsLabel = 'Konten'; ItemsSort = 'Letzte'; ItemsDesc = $true
        Items = { param($F, $B)
            foreach ($k in @(Get-HUSecK07 $F)) {
                $f = $k.First
                [pscustomobject]@{ Konto = "$($f.userPrincipalName)"; Name = "$($f.userDisplayName)"; Anmeldungen = $k.Total; Erfolgreich = $k.Ok; Gestoppt = $k.Stopped; Abgewehrt = $k.Blocked
                    Erkennung = (@($k.Rows | ForEach-Object { @($_.riskEventTypes_v2) } | Where-Object { "$_" } | Sort-Object -Unique) -join ', ')
                    Laender = (@($k.Rows | ForEach-Object { "$($_.location.countryOrRegion)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
                    Apps = (@($k.Rows | ForEach-Object { "$($_.appDisplayName)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
                    Adressen = (@($k.Rows | ForEach-Object { "$($_.ipAddress)" } | Where-Object { $_ } | Sort-Object -Unique) -join ', ')
                    Erste = $(if ($k.Times.Count) { $k.Times[0].ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' })
                    Letzte = $(if ($k.Times.Count) { $k.Times[-1].ToLocalTime().ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) } else { '' })
                    Bewertung = $(if ($k.Ok) { 'abweichend: erfolgreich angemeldet' } elseif ($k.Stopped) { 'abweichend: Kennwort angenommen, erst danach gestoppt' } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $days = Get-HUSecK07Days $B.days
            $acc = @(Get-HUSecK07 $F)
            $hit = @($acc | Where-Object { $_.Counted })
            $n = 0; $ok = 0; $st = 0; foreach ($a in $acc) { $n += $a.Total; $ok += $a.Ok; $st += $a.Stopped }
            $d = "$n riskante Anmeldung(en) bei $($acc.Count) Konto/Konten in $days Tag(en): $ok erfolgreich, $st nach angenommenem Kennwort gestoppt (MFA, bedingter Zugriff ...), $($n - $ok - $st) abgewehrt; $($hit.Count) Konto/Konten zaehlen (Risikostufe ohne Entra ID P2 nicht sichtbar)"
            # Latest: neuestes zaehlendes Ereignis (UTC) - Teams meldet nur Neues seit dem Soll-Stand, eine Ausnahme deckt nur bereits Gesehenes
            $lt = @($hit | ForEach-Object { $_.Latest } | Where-Object { $_ } | Sort-Object)
            $latest = if ($lt.Count) { $lt[-1].ToString('o', [cultureinfo]::InvariantCulture) } else { '' }
            if ($hit.Count) { @{ Status = 'Abweichung'; Count = $hit.Count; Detail = $d; Latest = $latest } } else { @{ Status = 'OK'; Count = 0; Detail = $d; Latest = '' } }
        } }
    @{ Id = 'A25'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Normale Benutzer sind von den Microsoft-Adminportalen ausgesperrt (Conditional Access)'; Facts = @('ca'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B)
            foreach ($pol in @($F.ca | Where-Object { (Test-HUSecCaBlocks $_) -and (@($_.conditions.applications.includeApplications) -contains 'MicrosoftAdminPortals') })) {
                $why = Get-HUSecA25Reason $pol $B
                $zaehlt = (-not $why -and "$($pol.state)" -eq 'enabled')
                if (-not $why -and -not $zaehlt) { $why = "Status $($pol.state)" }
                [pscustomobject]@{ Richtlinie = "$($pol.displayName)"; Status = "$($pol.state)"; AusgenommeneRollen = @($pol.conditions.users.excludeRoles | Where-Object { $_ }).Count
                    AusgenommeneGruppen = @($pol.conditions.users.excludeGroups | Where-Object { $_ }).Count; AusgenommeneBenutzer = @($pol.conditions.users.excludeUsers | Where-Object { $_ }).Count
                    ZaehltFuerRegel = $(if ($zaehlt) { 'Ja' } else { 'Nein' }); Grund = $why
                    Bewertung = $(if (-not $zaehlt -and "$why" -like 'Status *') { "abweichend: zaehlt erst aktiv ($why)" } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $cand = @($F.ca | Where-Object { (Test-HUSecCaBlocks $_) -and (@($_.conditions.applications.includeApplications) -contains 'MicrosoftAdminPortals') })
            $ok = @($cand | Where-Object { "$($_.state)" -eq 'enabled' -and -not (Get-HUSecA25Reason $_ $B) })
            if ($ok.Count) { return @{ Status = 'OK'; Count = $ok.Count; Detail = "$($ok.Count) aktive Blockier-Richtlinie(n) fuer die Adminportale, Ausnahmen nur Admin-Rollen, Admin-Gruppe bzw. Notfallkonten" } }
            $broad = @($cand | Where-Object { "$($_.state)" -eq 'enabled' -and (Get-HUSecA25Reason $_ $B) -like 'zu breite Ausnahme*' })
            if ($broad.Count) { return @{ Status = 'Abweichung'; Count = $broad.Count; Detail = "$(Get-HUSecA25Reason $broad[0] $B) - Admin-Gruppen in den Sollwerten (A25 adminGroups) hinterlegen oder Ausnahme verkleinern" } }
            if (@($cand | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' -and -not (Get-HUSecA25Reason $_ $B) }).Count) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'Adminportale nur im Berichtsmodus blockiert' } }
            @{ Status = 'Abweichung'; Count = 0; Detail = 'keine aktive Richtlinie, die Benutzer von den Adminportalen blockiert (alle Benutzer, Ausnahme nur fuer Admins)' }
        } }
    @{ Id = 'A27'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine veralteten Administrator-Konten (lange nicht angemeldet)'; Facts = @('adminact'); Min = $false; ItemsLabel = 'Konten'; ItemsSignIn = $true
        Items = { param($F, $B)
            foreach ($a in @(Get-HUSecA27 $F.adminact $B) | Where-Object { $_.State -ne 'ok' }) {
                [pscustomobject]@{ Anmeldename = "$($a.User.upn)"; LetzteAnmeldung = $(if ($a.Last) { $a.Last.ToString('yyyy-MM-dd') } else { '' }); Befund = $a.Text; UeberGruppe = "$($a.User.group)"; __Id = "$($a.User.id)" }
            }
        }
        Eval = { param($F, $B)
            $r = @(Get-HUSecA27 $F.adminact $B)
            $max = [int]$B.staleDays
            $bad = @($r | Where-Object { $_.State -ne 'ok' })
            $never = @($bad | Where-Object { $_.State -eq 'never' }).Count; $unk = @($bad | Where-Object { $_.State -eq 'unknown' }).Count
            $sp = @($F.adminact | Where-Object { $_.kind -eq 'sp' }).Count
            $grp = @($r | Where-Object { $_.User.group }).Count
            $extG = @($F.adminact | Where-Object { $_.kind -eq 'extgroup' }); $ext = $extG.Count
            $d2 = "$($r.Count) aktive Admin-Konten (direkt und ueber Gruppen$(if ($grp) { ", $grp ueber Gruppe" }))$(if ($sp) { "; $sp Dienstprinzipal(e) mit Rolle (nicht bewertet)" })"
            # Partner-Gruppen am Ende, damit die Bewertung vorne steht (Zusatzmodule kuerzen nach 300 Zeichen)
            $pt = if ($ext) { ". Nicht bewertet: $ext Gruppe(n) eines Partners mit Rolle ($(Format-HUSecExtGroups $extG))" } else { '' }
            if ($bad.Count) { return @{ Status = 'Abweichung'; Count = $bad.Count; Detail = "$d2, $($bad.Count) ohne erfolgreiche Anmeldung seit mehr als $max Tagen$(if ($never) { " (davon $never nie angemeldet)" })$(if ($unk) { ", $unk unbekannt (nur Fehlversuche bekannt)" })$pt" } }
            @{ Status = 'OK'; Count = 0; Detail = "$d2, alle innerhalb von $max Tagen erfolgreich angemeldet$pt" }
        } }
    @{ Id = 'A28'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Kennwortschutz fuer das lokale AD ist im Tenant eingeschaltet (Modus Erzwingen)'; Facts = @('pwdset'); Min = $false
        Eval = { param($F, $B)
            # Auswahl nach Vorlage (templateId laut Microsoft Learn), Name nur als Rueckfall (Review 037 B12)
            $o = @($F.pwdset | Where-Object { "$($_.templateId)" -eq '5cf42378-d67d-4f36-ba46-e8b86229381d' }) | Select-Object -First 1
            if (-not $o) { $o = @($F.pwdset | Where-Object { "$($_.displayName)" -eq 'Password Rule Settings' }) | Select-Object -First 1 }
            if (-not $o) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'keine eigenen Kennwortregeln gesetzt - es gilt der Microsoft-Standard (nicht Modus Erzwingen)' } }
            $v = @{}; foreach ($x in @($o.values)) { $v["$($x.name)"] = "$($x.value)" }
            $on = ($v['EnableBannedPasswordCheckOnPremises'] -eq 'True')
            $mode = "$($v['BannedPasswordCheckOnPremisesMode'])"
            $custom = @("$($v['BannedPasswordList'])" -split "`t" | Where-Object { $_ }).Count
            $d = "lokales AD: $(if ($on) { 'an' } else { 'aus' }), Modus $(if ($mode) { $mode } else { '-' }), eigene Verbotsliste: $custom Begriff(e). Ob die Agenten auf den Domaenencontrollern laufen, wird nicht geprueft"
            if ($on -and $mode -eq 'Enforce') { @{ Status = 'OK'; Count = 0; Detail = $d } } else { @{ Status = 'Abweichung'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'A29'; Area = 'Entra'; Sev = 'Niedrig'; Title = 'Lizenz fuer Privileged Identity Management (PIM) vorhanden'; Facts = @('skus'); Min = $false
        Eval = { param($F, $B)
            if (Test-HUSecPlan $F.skus @($script:HUSecPlanP2) @('AAD_PREMIUM_P2', 'Entra_Identity_Governance')) { @{ Status = 'Info'; Count = 1; Detail = 'Entra ID P2 bzw. ID Governance vorhanden - PIM (zeitlich begrenzte Admin-Rechte) waere nutzbar' } }
            else { @{ Status = 'NichtPruefbar'; Reason = 'Lizenz'; Detail = 'keine Entra ID P2 bzw. ID Governance - PIM nicht nutzbar. Ersatz mit P1: dauerhafte Admin-Rollen klein halten (A08, A17, A27) und Rollen regelmaessig von Hand pruefen' } }
        } }
    @{ Id = 'A30'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Riskante Anmeldungen von Administratoren sind per Conditional Access abgefangen'; Facts = @('ca', 'skus'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) Test-HUSecCaRiskOk $P } }
        Eval = { param($F, $B)
            if (-not (Test-HUSecPlan $F.skus @($script:HUSecPlanP2) @('AAD_PREMIUM_P2'))) { return @{ Status = 'NichtPruefbar'; Reason = 'Lizenz'; Detail = 'Risikobasierte Richtlinien brauchen Entra ID P2. Ersatz mit P1: Geoblock (A24), MFA fuer alle (V5), Legacy-Auth (A04) und Geraetecode-Flow (V11) blockieren' } }
            $hit = @($F.ca | Where-Object { "$($_.state)" -eq 'enabled' -and (Test-HUSecCaRiskOk $_) }).Count
            if ($hit) { @{ Status = 'OK'; Count = $hit; Detail = "$hit aktive Richtlinie(n): Anmelderisiko mittel/hoch wird blockiert oder verlangt MFA bei jeder Anmeldung" } }
            else { @{ Status = 'Abweichung'; Count = 0; Detail = 'keine aktive Richtlinie, die mittleres/hohes Anmelderisiko von Admins blockiert oder MFA bei jeder Anmeldung verlangt' } }
        } }
    @{ Id = 'A31'; Area = 'Entra'; Sev = 'Niedrig'; Title = 'Partner-Organisationen (Cross-Tenant-Zugriff) sind bekannt'; Facts = @('xtpart'); Min = $false; ItemsLabel = 'Partner'; ItemsSort = 'TenantId'
        Items = { param($F, $B)
            foreach ($p in @($F.xtpart)) {
                # leere Felder = Partner nutzt die Standardeinstellung des Tenants (nichts Eigenes hinterlegt)
                $in = "$($p.b2bCollaborationInbound.usersAndGroups.accessType)"; $out = "$($p.b2bCollaborationOutbound.usersAndGroups.accessType)"; $mfa = $p.inboundTrust.isMfaAccepted
                [pscustomobject]@{ TenantId = "$($p.tenantId)"; B2BEingehend = $(if ($in) { $in } else { 'Standard' }); B2BAusgehend = $(if ($out) { $out } else { 'Standard' }); MfaAkzeptiert = $(if ($null -eq $mfa) { 'Standard' } else { "$mfa" }) }
            }
        }
        Eval = { param($F, $B)
            $n = @($F.xtpart).Count
            @{ Status = 'Info'; Count = $n; Detail = "$n konfigurierte Partner-Organisation(en). Bestehende Verbindungen nur entfernen, wenn keine Zusammenarbeit mehr besteht (z. B. Lizenzpartner)" }
        } }
    @{ Id = 'A33'; Area = 'SharePoint'; Sev = 'Mittel'; Title = 'Externe Freigabe ohne Anmeldung (anonyme Links) ist ausgeschaltet'; Facts = @('spset'); Min = $false
        Eval = { param($F, $B)
            $c = "$($F.spset.sharingCapability)"
            if (-not $c) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld sharingCapability nicht gefunden'; Complete = $false } }
            if ($c -eq 'externalUserAndGuestSharing') { return @{ Status = 'Abweichung'; Count = 1; Detail = 'Freigabe an Jeden per Link ohne Anmeldung ist erlaubt' } }
            if ($c -in 'disabled', 'externalUserSharingOnly', 'existingExternalUserSharingOnly') { return @{ Status = 'OK'; Count = 0; Detail = "Externe Freigabe: $c (keine anonymen Links)" } }
            return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = "unbekannter Wert fuer sharingCapability: $c"; Complete = $false }
        } }
    @{ Id = 'A34'; Area = 'SharePoint'; Sev = 'Mittel'; Title = 'Legacy-Authentifizierung in SharePoint ist ausgeschaltet'; Facts = @('spset'); Min = $false
        Eval = { param($F, $B)
            $v = $F.spset.isLegacyAuthProtocolsEnabled
            if ($null -eq $v -or "$v" -notmatch '^(?i)(true|false)$') { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld isLegacyAuthProtocolsEnabled nicht gefunden'; Complete = $false } }
            if ("$v" -match '^(?i)true$') { return @{ Status = 'Abweichung'; Count = 1; Detail = 'Legacy-Authentifizierung ist fuer SharePoint erlaubt' } }
            @{ Status = 'OK'; Count = 0; Detail = 'Legacy-Authentifizierung ist ausgeschaltet' }
        } }
    @{ Id = 'A35'; Area = 'SharePoint'; Sev = 'Niedrig'; Title = 'Externe Benutzer duerfen Freigaben nicht weitergeben'; Facts = @('spset'); Min = $false
        Eval = { param($F, $B)
            $v = $F.spset.isResharingByExternalUsersEnabled
            if ($null -eq $v -or "$v" -notmatch '^(?i)(true|false)$') { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld isResharingByExternalUsersEnabled nicht gefunden'; Complete = $false } }
            if ("$v" -match '^(?i)true$') { return @{ Status = 'Abweichung'; Count = 1; Detail = 'Externe Benutzer duerfen Freigaben weitergeben' } }
            @{ Status = 'OK'; Count = 0; Detail = 'Weitergabe durch externe Benutzer ist ausgeschaltet' }
        } }
    @{ Id = 'A36'; Area = 'SharePoint'; Sev = 'Niedrig'; Title = 'SharePoint: Domaenen-Einschraenkung und Leerlauf-Abmeldung (zur Kenntnis)'; Facts = @('spset'); Min = $false
        Eval = { param($F, $B)
            $m = "$($F.spset.sharingDomainRestrictionMode)"
            $idle = $F.spset.idleSessionSignOut
            if (-not $m -and -not $idle) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Felder sharingDomainRestrictionMode und idleSessionSignOut nicht gefunden'; Complete = $false } }
            $mt = switch ($m) { 'none' { 'keine Einschraenkung' } 'allowList' { 'nur erlaubte Domaenen' } 'blockList' { 'gesperrte Domaenen' } default { if ($m) { $m } else { 'unbekannt' } } }
            $it = 'unbekannt'
            if ($idle) { $it = if ("$($idle.isEnabled)" -match '^(?i)true$') { "an, Abmeldung nach $([int]([double]$idle.signOutAfterInSeconds / 60)) Min" } else { 'aus' } }
            @{ Status = 'Info'; Count = 0; Detail = "Externe Domaenen: $mt; Leerlauf-Abmeldung: $it" }
        } }
    @{ Id = 'A37'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Admin-Rollen nur fuer reine Cloud-Konten (nicht aus dem lokalen AD synchronisiert)'; Facts = @('adminsync'); Min = $false; ItemsLabel = 'Konten'; ItemsSort = 'Konto'
        Items = { param($F, $B) foreach ($u in @($F.adminsync | Where-Object { $_.synced })) { [pscustomobject]@{ Konto = $u.upn; Rollen = $u.roles } } }
        Eval = { param($F, $B)
            $all = @($F.adminsync)
            $n = @($all | Where-Object { $_.synced }).Count
            if ($n) { return @{ Status = 'Abweichung'; Count = $n; Detail = "$n von $($all.Count) Konten mit Admin-Rolle kommen aus dem lokalen AD" } }
            @{ Status = 'OK'; Count = 0; Detail = "alle $($all.Count) Konten mit Admin-Rolle sind reine Cloud-Konten" }
        } }
    @{ Id = 'A38'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Verzeichnissynchronisierung (Entra Connect) laeuft regelmaessig'; Facts = @('org'); Min = $false
        Eval = { param($F, $B)
            $o = $F.org
            if (-not $o) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Organisation nicht gelesen'; Complete = $false } }
            if ("$($o.onPremisesSyncEnabled)" -notmatch '^(?i)true$') { return @{ Status = 'NichtPruefbar'; Reason = 'NichtAnwendbar'; Detail = 'keine Verzeichnissynchronisierung eingerichtet' } }
            $t = $null; try { if ($o.onPremisesLastSyncDateTime) { $t = ([datetime]$o.onPremisesLastSyncDateTime).ToUniversalTime() } } catch { }
            if (-not $t) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Zeitpunkt des letzten Syncs fehlt'; Complete = $false } }
            $min = [int]([datetime]::UtcNow - $t).TotalMinutes
            $loc = $t.ToLocalTime().ToString('dd.MM.yyyy HH:mm', [cultureinfo]::InvariantCulture)
            if ($min -gt [int]$B.maxSyncAgeMinutes) { return @{ Status = 'Abweichung'; Count = 1; Detail = "letzter Sync vor $([math]::Round($min / 60, 1)) Stunden ($loc), erlaubt $($B.maxSyncAgeMinutes) Minuten" } }
            @{ Status = 'OK'; Count = 0; Detail = "letzter Sync vor $min Minuten ($loc)" }
        } }
    @{ Id = 'A39'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Keine Fehler bei der Verzeichnissynchronisierung (Benutzer und Gruppen)'; Facts = @('syncerr'); Min = $false; ItemsLabel = 'Fehler'; ItemsSort = 'Name'
        Items = { param($F, $B) @($F.syncerr) }
        Eval = { param($F, $B)
            $n = @($F.syncerr | Where-Object { $_ }).Count
            if ($n) { return @{ Status = 'Abweichung'; Count = $n; Detail = "$n Sync-Fehler (meist doppelte UPN oder Mailadresse)" } }
            @{ Status = 'OK'; Count = 0; Detail = 'keine Sync-Fehler' }
        } }
    @{ Id = 'A40'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Schwache Anmeldemethoden (SMS, Sprachanruf) sind ausgeschaltet'; Facts = @('authm'); Min = $false
        Eval = { param($F, $B)
            $cfg = @($F.authm.authenticationMethodConfigurations | Where-Object { $_ })
            if (-not $cfg.Count) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Methodenliste nicht geliefert'; Complete = $false } }
            $on = @($cfg | Where-Object { "$($_.id)" -in 'Sms', 'Voice' -and "$($_.state)" -eq 'enabled' } | ForEach-Object { if ("$($_.id)" -eq 'Sms') { 'SMS' } else { 'Sprachanruf' } })
            $mail = @($cfg | Where-Object { "$($_.id)" -eq 'Email' -and "$($_.state)" -eq 'enabled' }).Count
            $hint = if ($mail) { ' (E-Mail-Code ist an - wird auch fuer Gaeste genutzt, daher nicht gewertet)' } else { '' }
            if ($on.Count) { return @{ Status = 'Abweichung'; Count = $on.Count; Detail = "eingeschaltet: $($on -join ', ')$hint" } }
            @{ Status = 'OK'; Count = 0; Detail = "SMS und Sprachanruf sind aus$hint" }
        } }
    @{ Id = 'A41'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Admin-Zustimmungs-Workflow ist eingeschaltet (Benutzer koennen App-Freigabe anfragen)'; Facts = @('acrp'); Min = $false
        Eval = { param($F, $B)
            $v = $F.acrp.isEnabled
            if ($null -eq $v -or "$v" -notmatch '^(?i)(true|false)$') { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld isEnabled nicht gefunden'; Complete = $false } }
            if ("$v" -match '^(?i)true$') { return @{ Status = 'OK'; Count = 0; Detail = 'Workflow ist eingeschaltet' } }
            @{ Status = 'Abweichung'; Count = 1; Detail = 'Workflow ist ausgeschaltet - Benutzer koennen keine Freigabe anfragen' }
        } }
    @{ Id = 'A42'; Area = 'Apps'; Sev = 'Hoch'; Title = 'Apps mit kritischen Anwendungsrechten auf Microsoft Graph'; Facts = @('graphapps'); Min = $false; ItemsLabel = 'Apps'; ItemsSort = 'App'; Export = $true
        Items = { param($F, $B)
            $crit = @($F.graphapps | Where-Object { $script:HUSecCriticalPerms -contains $_.perm })
            $al = Get-HUSecA42Allowed $crit $B.allowedApps
            foreach ($g in ($crit | Group-Object principalId)) {
                $a = $g.Group[0]; $k = $(if ($al.ContainsKey("$($a.principalId)")) { $al["$($a.principalId)"] } else { '' })
                $z = if ($a.own) { 'Nein - dieses Programm' } elseif ($k -eq 'id') { 'Nein - erlaubt (Sollwert, Objekt-ID)' } elseif ($k -eq 'name') { 'Nein - erlaubt (Sollwert, nur Name)' } elseif ($k -eq 'mehrdeutig') { 'Ja - Name mehrfach vorhanden, bitte Objekt-ID eintragen' } else { 'Ja' }
                [pscustomobject]@{ App = "$($a.app)$(if ($a.own) { ' (dieses Programm)' })"; ObjektId = "$($a.principalId)"; Zaehlt = $z; Bewertung = $(if (-not $a.own -and $k -notin 'id', 'name') { 'abweichend' } else { '' }); Rechte = (@($g.Group | ForEach-Object { $_.perm } | Sort-Object -Unique) -join ', ') }
            }
        }
        Eval = { param($F, $B)
            $crit = @($F.graphapps | Where-Object { $script:HUSecCriticalPerms -contains $_.perm })
            $al = Get-HUSecA42Allowed $crit $B.allowedApps
            $isOk = { param($x) $al.ContainsKey("$($x.principalId)") -and $al["$($x.principalId)"] -in 'id', 'name' }
            $apps = @($crit | Where-Object { -not $_.own -and -not (& $isOk $_) } | Select-Object -ExpandProperty principalId -Unique)
            $nAllow = @($crit | Where-Object { -not $_.own -and (& $isOk $_) } | Select-Object -ExpandProperty principalId -Unique).Count
            $nAmb = @($al.Values | Where-Object { $_ -eq 'mehrdeutig' }).Count
            $ownTxt = if (@($crit | Where-Object { $_.own }).Count) { ' (dieses Programm nicht mitgezaehlt)' } else { '' }
            if ($nAllow) { $ownTxt += " ($nAllow erlaubt laut Sollwert)" }
            if ($nAmb) { $ownTxt += " ($nAmb mit erlaubtem Namen gezaehlt - Name mehrfach vorhanden, Objekt-ID eintragen)" }
            if ($apps.Count) { return @{ Status = 'Abweichung'; Count = $apps.Count; Detail = "$($apps.Count) App(s) mit kritischen Rechten$ownTxt - bitte pruefen, ob noetig" } }
            @{ Status = 'OK'; Count = 0; Detail = "keine weitere App mit kritischen Rechten$ownTxt" }
        } }
    @{ Id = 'A43'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Keine Selbstregistrierung per E-Mail (Self-Service-Anmeldung und Testabos)'; Facts = @('authz'); Min = $false
        Eval = { param($F, $B)
            $a = $F.authz
            if (-not $a -or -not $a.PSObject.Properties['allowEmailVerifiedUsersToJoinOrganization']) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Einstellung wird nicht geliefert'; Complete = $false } }
            $join = ($a.allowEmailVerifiedUsersToJoinOrganization -eq $true); $sub = ($a.allowedToSignUpEmailBasedSubscriptions -eq $true)
            $d = "Beitritt per E-Mail-Bestaetigung: $(if ($join) { 'erlaubt' } else { 'aus' }); Testabos per E-Mail: $(if ($sub) { 'erlaubt' } else { 'aus' })"
            $n = [int]$join + [int]$sub
            if ($n) { @{ Status = 'Abweichung'; Count = $n; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'A44'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Cross-Tenant-Standard: B2B Direct Connect blockiert'; Facts = @('xtdef'); Min = $false
        Eval = { param($F, $B)
            $x = $F.xtdef
            if (-not $x -or -not $x.PSObject.Properties['b2bDirectConnectInbound']) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Standardregeln werden nicht geliefert'; Complete = $false } }
            $acc = { param($o) $t = "$($o.usersAndGroups.accessType)"; if ($t) { $t } else { 'blocked' } }
            $in = & $acc $x.b2bDirectConnectInbound; $out = & $acc $x.b2bDirectConnectOutbound
            $mfa = ($x.inboundTrust -and $x.inboundTrust.isMfaAccepted -eq $true)
            $dev = ($x.inboundTrust -and ($x.inboundTrust.isCompliantDeviceAccepted -eq $true -or $x.inboundTrust.isHybridAzureADJoinedDeviceAccepted -eq $true))
            $d = "Direct Connect eingehend: $in, ausgehend: $out; MFA fremder Tenants vertraut: $(if ($mfa) { 'ja' } else { 'nein' }); Geraete fremder Tenants vertraut: $(if ($dev) { 'ja' } else { 'nein' }) (Vertrauen zur Kenntnis; Partner-Einstellungen siehe A31)"
            $n = @($in, $out | Where-Object { $_ -ne 'blocked' }).Count
            if ($n) { @{ Status = 'Abweichung'; Count = $n; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'A45'; Area = 'Apps'; Sev = 'Hoch'; Title = 'Apps mit kritischen delegierten Rechten fuer alle Benutzer (Admin-Zustimmung)'; Facts = @('grants'); Min = $false; ItemsLabel = 'Zustimmungen'; ItemsSort = 'App'; Export = $true
        Items = { param($F, $B)
            foreach ($g in @($F.grants | Where-Object { $_ })) {
                $crit = @($g.scopes | Where-Object { $script:HUSecCriticalScopes -contains $_ })
                [pscustomobject]@{ App = $g.app; API = $g.api; Kritisch = ($crit -join ', '); Rechte = (@($g.scopes) -join ', ') }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.grants | Where-Object { $_ })
            $bad = @($all | Where-Object { @($_.scopes | Where-Object { $script:HUSecCriticalScopes -contains $_ }).Count })
            $apps = @($bad | ForEach-Object { $_.client } | Sort-Object -Unique)
            $d = "$($all.Count) Zustimmung(en) fuer alle Benutzer; $($apps.Count) App(s) mit kritischen Rechten$(if ($apps.Count) { ': ' + (@($bad | ForEach-Object { $_.app } | Sort-Object -Unique | Select-Object -First 4) -join ', ') + $(if ($apps.Count -gt 4) { ' ...' }) })"
            if ($apps.Count) { @{ Status = 'Abweichung'; Count = $apps.Count; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'A46'; Area = 'SharePoint'; Sev = 'Mittel'; Title = 'SharePoint und OneDrive teilen nach aussen hoechstens mit bestehenden Gaesten'; Facts = @('spset'); Min = $false
        Eval = { param($F, $B)
            $c = "$($F.spset.sharingCapability)"
            if (-not $c) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Freigabe-Einstellung wird nicht geliefert'; Complete = $false } }
            $txt = @{ disabled = 'nur intern'; existingExternalUserSharingOnly = 'nur bestehende Gaeste'; externalUserSharingOnly = 'neue und bestehende Gaeste'; externalUserAndGuestSharing = 'jeder, auch anonyme Links' }
            $d = "Freigabe nach aussen: $(if ($txt.ContainsKey($c)) { $txt[$c] } else { $c })"
            if ($c -in 'disabled', 'existingExternalUserSharingOnly') { @{ Status = 'OK'; Count = 0; Detail = $d } } else { @{ Status = 'Abweichung'; Count = 1; Detail = $d } }
        } }
    @{ Id = 'A32'; Area = 'Entra'; Sev = 'Niedrig'; Title = 'Microsoft Secure Score (Fortschritt der Sicherheitsempfehlungen)'; Facts = @('score'); Min = $false
        Eval = { param($F, $B)
            $s = $F.score
            if (-not $s -or -not $s.PSObject.Properties['currentScore'] -or -not $s.PSObject.Properties['maxScore'] -or [double]$s.maxScore -le 0) {
                return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'kein Secure Score geliefert'; Complete = $false }
            }
            $pc = [math]::Round(100 * [double]$s.currentScore / [double]$s.maxScore, 1)
            @{ Status = 'Info'; Count = [int][math]::Round($pc); Detail = "$([math]::Round([double]$s.currentScore, 1)) von $([math]::Round([double]$s.maxScore, 1)) Punkten ($pc %)" }
        } }
    @{ Id = 'A26'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Keine offenen Gaesteinladungen (nie angenommen)'; Facts = @('guestsx'); Min = $false; ItemsLabel = 'Einladungen'; ItemsSort = 'Eingeladen'
        Items = { param($F, $B)
            $now = [datetime]::UtcNow
            foreach ($g in @($F.guestsx | Where-Object { "$($_.externalUserState)" -eq 'PendingAcceptance' })) {
                $d = ConvertTo-HUSecUtc $(if ($g.PSObject.Properties['externalUserStateChangeDateTime'] -and $g.externalUserStateChangeDateTime) { $g.externalUserStateChangeDateTime } else { $g.createdDateTime })
                [pscustomobject]@{ Anzeigename = "$($g.displayName)"; Mail = "$($g.mail)"; Eingeladen = $(if ($d) { $d.ToString('yyyy-MM-dd') } else { '' }); TageOffen = $(if ($d) { [int]($now - $d).TotalDays } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $all = @($F.guestsx)
            if (-not $all.Count) { return @{ Status = 'OK'; Count = 0; Detail = 'keine Gastkonten' } }
            if (-not @($all | Where-Object { $_.PSObject.Properties['externalUserState'] -and "$($_.externalUserState)" }).Count) {
                return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Einladungsstatus der Gaeste wird nicht geliefert'; Complete = $false }
            }
            $max = [int]$B.maxAgeDays
            $pend = @($all | Where-Object { "$($_.externalUserState)" -eq 'PendingAcceptance' })
            # Alter ab letzter (erneuter) Einladung, sonst ab Anlage (Review 037 B13)
            $old = @($pend | Where-Object { $d = ConvertTo-HUSecUtc $(if ($_.PSObject.Properties['externalUserStateChangeDateTime'] -and $_.externalUserStateChangeDateTime) { $_.externalUserStateChangeDateTime } else { $_.createdDateTime }); $d -and ([datetime]::UtcNow - $d).TotalDays -gt $max }).Count
            if ($old) { @{ Status = 'Abweichung'; Count = $old; Detail = "$($pend.Count) offene Einladung(en), davon $old aelter als $max Tage" } }
            else { @{ Status = 'OK'; Count = 0; Detail = "$($pend.Count) offene Einladung(en), keine aelter als $max Tage" } }
        } }
    @{ Id = 'C02'; Area = 'Teams'; Sev = 'Hoch'; Title = 'Gastkonten im Tenant (externe Mitglieder in Teams und Gruppen)'; Facts = @('guestsx'); Min = $false; ItemsLabel = 'Gaeste'; ItemsSort = 'Anzeigename'
        Items = { param($F, $B)
            foreach ($g in @($F.guestsx)) {
                $d = $null; try { if ($g.createdDateTime) { $d = [datetime]$g.createdDateTime } } catch { }
                [pscustomobject]@{ Anzeigename = "$($g.displayName)"; Mail = "$($g.mail)"; Einladung = "$($g.externalUserState)"; Erstellt = $(if ($d) { $d.ToString('yyyy-MM-dd') } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $n = @($F.guestsx).Count
            @{ Status = 'Info'; Count = $n; Detail = "$n Gastkonto/Gastkonten. In welchen Teams und Gruppen sie Mitglied sind, zeigt C06" }
        } }
    @{ Id = 'C03'; Area = 'Teams'; Sev = 'Mittel'; Title = 'Teams und M365-Gruppen haben einen Besitzer'; Facts = @('m365grp'); Min = $false; ItemsLabel = 'Gruppen'; ItemsSort = 'Gruppe'; Export = $true
        Items = { param($F, $B) foreach ($g in @($F.m365grp | Where-Object { $_ -and -not @($_.owners | Where-Object { $_ }).Count })) { [pscustomobject]@{ Gruppe = "$($g.displayName)"; Art = (Get-HUSecGrpKind $g); Sichtbarkeit = "$($g.visibility)" } } }
        Eval = { param($F, $B)
            $all = @($F.m365grp | Where-Object { $_ })
            if (-not $all.Count) { return @{ Status = 'OK'; Count = 0; Detail = 'keine Teams oder M365-Gruppen' } }
            if (-not @($all | Where-Object { $_.PSObject.Properties['owners'] }).Count) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Besitzer werden nicht geliefert'; Complete = $false } }
            $n = @($all | Where-Object { -not @($_.owners | Where-Object { $_ }).Count }).Count
            $t = @($all | Where-Object { (Get-HUSecGrpKind $_) -eq 'Team' }).Count
            $nt = @($all | Where-Object { -not @($_.owners | Where-Object { $_ }).Count -and (Get-HUSecGrpKind $_) -eq 'Team' }).Count
            if ($n) { @{ Status = 'Abweichung'; Count = $n; Detail = "$n von $($all.Count) Teams/Gruppen ohne Besitzer, davon $nt Teams (Teams insgesamt: $t)" } }
            else { @{ Status = 'OK'; Count = 0; Detail = "alle $($all.Count) Teams/Gruppen haben einen Besitzer ($t Teams)" } }
        } }
    @{ Id = 'C04'; Area = 'Teams'; Sev = 'Niedrig'; Title = 'Teams und M365-Gruppen mit nur einem Besitzer (zur Kenntnis)'; Facts = @('m365grp'); Min = $false; ItemsLabel = 'Gruppen'; ItemsSort = 'Gruppe'
        Items = { param($F, $B) foreach ($g in @($F.m365grp | Where-Object { $_ -and @($_.owners | Where-Object { $_ }).Count -eq 1 })) { [pscustomobject]@{ Gruppe = "$($g.displayName)"; Art = (Get-HUSecGrpKind $g); Besitzer = "$(@($g.owners | Where-Object { $_ })[0].displayName)" } } }
        Eval = { param($F, $B)
            $all = @($F.m365grp | Where-Object { $_ })
            if ($all.Count -and -not @($all | Where-Object { $_.PSObject.Properties['owners'] }).Count) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Besitzer werden nicht geliefert'; Complete = $false } }
            $n = @($all | Where-Object { @($_.owners | Where-Object { $_ }).Count -eq 1 }).Count
            @{ Status = 'Info'; Count = $n; Detail = "$n von $($all.Count) Teams/Gruppen mit nur einem Besitzer" }
        } }
    @{ Id = 'C05'; Area = 'Teams'; Sev = 'Mittel'; Title = 'Keine oeffentlichen Teams und M365-Gruppen'; Facts = @('m365grp'); Min = $false; ItemsLabel = 'Gruppen'; ItemsSort = 'Gruppe'; Export = $true
        Items = { param($F, $B) foreach ($g in @($F.m365grp | Where-Object { $_ -and "$($_.visibility)" -eq 'Public' })) { [pscustomobject]@{ Gruppe = "$($g.displayName)"; Art = (Get-HUSecGrpKind $g); Besitzer = @($g.owners | Where-Object { $_ }).Count } } }
        Eval = { param($F, $B)
            $all = @($F.m365grp | Where-Object { $_ })
            if (-not $all.Count) { return @{ Status = 'OK'; Count = 0; Detail = 'keine Teams oder M365-Gruppen' } }
            $n = @($all | Where-Object { "$($_.visibility)" -eq 'Public' }).Count
            $u = @($all | Where-Object { -not "$($_.visibility)" }).Count
            $d = "$n von $($all.Count) Teams/Gruppen oeffentlich$(if ($u) { ", bei $u fehlt die Angabe (nicht gezaehlt)" })"
            if ($n) { @{ Status = 'Abweichung'; Count = $n; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'C06'; Area = 'Teams'; Sev = 'Hoch'; Title = 'Gaeste in Teams und M365-Gruppen'; Facts = @('grpguest'); Min = $false; ItemsLabel = 'Mitgliedschaften'; ItemsSort = 'Gast'
        Items = { param($F, $B) @($F.grpguest.Items) }
        Eval = { param($F, $B)
            $x = $F.grpguest
            if (-not $x -or -not $x.Guests) { return @{ Status = 'OK'; Count = 0; Detail = 'keine Gastkonten' } }
            $it = @($x.Items)
            $miss = $(if ($x.Failed) { ", $($x.Failed) Gruppe(n) nicht lesbar" } else { '' })
            if ($it.Count) {
                $gs = @($it | ForEach-Object { $_.Mail + '|' + $_.Gast } | Sort-Object -Unique).Count
                $gr = @($it | ForEach-Object { $_.Gruppe } | Sort-Object -Unique).Count
                $r = @{ Status = 'Abweichung'; Count = $it.Count; Detail = "$gs Gast/Gaeste in $gr Teams/Gruppen ($($it.Count) Mitgliedschaften)$miss" }
            }
            else { $r = @{ Status = 'OK'; Count = 0; Detail = "$($x.Guests) Gastkonto/Gastkonten, in keinem der $($x.Groups) Teams/Gruppen Mitglied$miss" } }
            if ($x.Failed) { $r.Complete = $false }
            $r
        } }
    @{ Id = 'C07'; Area = 'Teams'; Sev = 'Mittel'; Title = 'Nicht jeder darf Teams und M365-Gruppen anlegen'; Facts = @('grpset'); Min = $false
        Eval = { param($F, $B)
            $v = $F.grpset.Values
            $on = -not ($v -and $v.ContainsKey('EnableGroupCreation') -and "$($v['EnableGroupCreation'])" -eq 'False')
            if ($on) { return @{ Status = 'Abweichung'; Count = 1; Detail = "alle Benutzer (auch Schueler) duerfen Teams und Gruppen anlegen$(if (-not $F.grpset.Present) { ' (Microsoft-Standard, nie geaendert)' })" } }
            if ($F.grpset.GroupId) { return @{ Status = 'OK'; Count = 0; Detail = "nur Administratoren und Mitglieder der Gruppe $($F.grpset.GroupName)" } }
            @{ Status = 'OK'; Count = 0; Detail = 'nur Administratoren' }
        } }
    @{ Id = 'C08'; Area = 'Teams'; Sev = 'Niedrig'; Title = 'Gaeste duerfen keine Besitzer von Teams und Gruppen sein'; Facts = @('grpset'); Min = $false
        Eval = { param($F, $B)
            $v = $F.grpset.Values; if (-not $v) { $v = @{} }
            $val = { param($k, $def) if ($v.ContainsKey($k) -and "$($v[$k])") { "$($v[$k])" -eq 'True' } else { $def } }
            $own = & $val 'AllowGuestsToBeGroupOwner' $false
            $add = & $val 'AllowToAddGuests' $true
            $acc = & $val 'AllowGuestsToAccessGroups' $true
            $d = "Gaeste als Besitzer: $(if ($own) { 'erlaubt' } else { 'nein' }); Gaeste hinzufuegen: $(if ($add) { 'erlaubt' } else { 'nein' }); Gaeste sehen Gruppeninhalte: $(if ($acc) { 'ja' } else { 'nein' })$(if (-not $F.grpset.Present) { ' (Microsoft-Standard)' })"
            if ($own) { @{ Status = 'Abweichung'; Count = 1; Detail = $d } } else { @{ Status = 'OK'; Count = 0; Detail = $d } }
        } }
    @{ Id = 'V11'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Geraetecode-Flow ist per Richtlinie blockiert'; Facts = @('ca'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) (Test-HUSecCaTargetsAll $P) -and (Test-HUSecCaBlocks $P) -and ("$($P.conditions.authenticationFlows.transferMethods)" -like '*deviceCodeFlow*') } }
        Eval = { param($F, $B)
            $hit = @($F.ca | Where-Object {
                    "$($_.state)" -eq 'enabled' -and (Test-HUSecCaTargetsAll $_) -and (Test-HUSecCaBlocks $_) -and
                    ("$($_.conditions.authenticationFlows.transferMethods)" -like '*deviceCodeFlow*')
                }).Count
            if ($hit) { @{ Status = 'OK'; Count = $hit; Detail = "$hit aktive Richtlinie(n)" } } else { @{ Status = 'Abweichung'; Count = 0; Detail = 'keine aktive Blockier-Richtlinie fuer den Geraetecode-Flow' } }
        } }
    @{ Id = 'A21'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Zugriff ueber das alte MSOL-PowerShell ist blockiert'; Facts = @('authzbl'); Min = $false
        Eval = { param($F, $B)
            if (-not $F.authzbl.PSObject.Properties['blockMsolPowerShell']) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld blockMsolPowerShell nicht gefunden'; Complete = $false } }
            if ([bool]$F.authzbl.blockMsolPowerShell) { @{ Status = 'OK'; Count = 0; Detail = 'MSOL-PowerShell blockiert' } }
            else { @{ Status = 'Abweichung'; Count = 1; Detail = 'MSOL-PowerShell ist erlaubt (Skripte vorher auf Microsoft Graph umstellen)' } }
        } }
    @{ Id = 'A22'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Benutzer duerfen keine Apps, Sicherheitsgruppen oder Tenants anlegen'; Facts = @('authz'); Min = $false
        Eval = { param($F, $B)
            $perm = $F.authz.defaultUserRolePermissions
            if (-not $perm) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = 'Feld defaultUserRolePermissions nicht gefunden'; Complete = $false } }
            $allowed = New-Object System.Collections.Generic.List[string]
            $unknown = New-Object System.Collections.Generic.List[string]
            foreach ($item in @(@{ N = 'allowedToCreateApps'; T = 'Apps registrieren' }, @{ N = 'allowedToCreateSecurityGroups'; T = 'Sicherheitsgruppen anlegen' }, @{ N = 'allowedToCreateTenants'; T = 'Tenants anlegen' })) {
                $prop = $perm.PSObject.Properties[$item.N]
                if (-not $prop -or $null -eq $prop.Value) { $unknown.Add($item.T) } elseif ([bool]$prop.Value) { $allowed.Add($item.T) }
            }
            if ($allowed.Count) { $d = "Benutzer duerfen: $($allowed -join ', ')"; if ($unknown.Count) { $d += " (nicht lesbar: $($unknown -join ', '))" }; return @{ Status = 'Abweichung'; Count = $allowed.Count; Detail = $d } }
            if ($unknown.Count) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = "nicht lesbar: $($unknown -join ', ')"; Complete = $false } }
            @{ Status = 'OK'; Count = 0; Detail = 'alle drei Rechte fuer Benutzer aus' }
        } }
    @{ Id = 'A23'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Gaeste muessen sich regelmaessig neu anmelden (Sitzungsdauer)'; Facts = @('ca'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B) Get-HUSecPolicyItems $F.ca { param($P) (Test-HUSecCaGuests $P) -and ($null -ne (Get-HUSecSifHours $P)) -and (Get-HUSecSifHours $P) -le [int]$B.maxHours } }
        Eval = { param($F, $B)
            # Review 037 B14: Hoechstwert als Sollwert (Standard 24 Stunden; "jedes Mal" = 0), Einheit Tage/Stunden umgerechnet
            $max = [int]$B.maxHours
            $hit = @($F.ca | Where-Object { (Test-HUSecCaGuests $_) -and ($null -ne (Get-HUSecSifHours $_)) })
            $on = @($hit | Where-Object { "$($_.state)" -eq 'enabled' })
            $ok = @($on | Where-Object { (Get-HUSecSifHours $_) -le $max })
            if ($ok.Count) { return @{ Status = 'OK'; Count = $ok.Count; Detail = "$($ok.Count) aktive Richtlinie(n): Gaeste melden sich spaetestens nach $(@($ok | ForEach-Object { Get-HUSecSifHours $_ } | Measure-Object -Minimum).Minimum) Stunden neu an (erlaubt: $max)" } }
            if ($on.Count) { $h = @($on | ForEach-Object { Get-HUSecSifHours $_ } | Measure-Object -Minimum).Minimum; return @{ Status = 'Abweichung'; Count = 0; Detail = "Anmeldehaeufigkeit fuer Gaeste $h Stunden - laenger als erlaubt ($max Stunden, Sollwert A23 maxHours)" } }
            if (@($hit | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' }).Count) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'nur im Berichtsmodus' } }
            @{ Status = 'Abweichung'; Count = 0; Detail = 'keine Richtlinie mit Anmeldehaeufigkeit fuer Gaeste' }
        } }
    @{ Id = 'A24'; Area = 'Entra'; Sev = 'Mittel'; Title = 'Anmeldungen sind per Standort (Geoblock) eingeschraenkt'; Facts = @('ca', 'nloc'); Min = $false; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B)
            $locs = Get-HUSecLocTypes $F.nloc
            foreach ($pol in @($F.ca | Where-Object { $_.conditions.locations -and (@($_.conditions.locations.includeLocations).Count -gt 0) })) {
                $why = Get-HUSecGeoReason $pol $locs
                $zaehlt = (-not $why -and "$($pol.state)" -eq 'enabled')
                if (-not $why -and -not $zaehlt) { $why = "Status $($pol.state)" }
                $inc = @($pol.conditions.locations.includeLocations)
                [pscustomobject]@{ Richtlinie = "$($pol.displayName)"; Status = "$($pol.state)"; Aktion = $(if (Test-HUSecCaBlocks $pol) { 'Blockieren' } else { (@($pol.grantControls.builtInControls) -join ', ') })
                    OrteEingeschlossen = $(if ($inc -contains 'All') { 'Alle' } else { "$($inc.Count) Orte" }); OrteAusgenommen = @($pol.conditions.locations.excludeLocations | Where-Object { $_ }).Count
                    AusgenommeneBenutzer = @($pol.conditions.users.excludeUsers | Where-Object { $_ }).Count; AusgenommeneGruppen = @($pol.conditions.users.excludeGroups | Where-Object { $_ }).Count
                    ZaehltFuerRegel = $(if ($zaehlt) { 'Ja' } else { 'Nein' }); Grund = $why
                    Bewertung = $(if (-not $zaehlt -and "$why" -like 'Status *') { "abweichend: zaehlt erst aktiv ($why)" } else { '' }) }
            }
        }
        Eval = { param($F, $B)
            $locs = Get-HUSecLocTypes $F.nloc
            $hit = @($F.ca | Where-Object { Test-HUSecCaGeoblock $_ $locs })
            $on = @($hit | Where-Object { "$($_.state)" -eq 'enabled' })
            $rep = @($hit | Where-Object { "$($_.state)" -eq 'enabledForReportingButNotEnforced' }).Count
            if ($on.Count) {
                $exG = @($on | ForEach-Object { @($_.conditions.users.excludeGroups | Where-Object { $_ }) }).Count
                $exU = @($on | ForEach-Object { @($_.conditions.users.excludeUsers | Where-Object { $_ }) }).Count
                $hint = if ($exG -or $exU) { " - Ausnahmen pruefen: $exU Benutzer, $exG Gruppe(n) ausgenommen" } else { '' }
                return @{ Status = 'OK'; Count = $on.Count; Detail = "$($on.Count) aktive Geoblock-Richtlinie(n) mit Laender-Standorten (welche Laender, wird nicht bewertet)$hint" }
            }
            if ($rep) { return @{ Status = 'Abweichung'; Count = 0; Detail = 'Geoblock nur im Berichtsmodus' } }
            @{ Status = 'Abweichung'; Count = 0; Detail = 'keine aktive Geoblock-Richtlinie (Blockieren, alle Benutzer, alle Apps, Laender-Standorte)' }
        } }
    @{ Id = 'V1'; Area = 'Entra'; Sev = 'Kritisch'; Title = 'Notfallkonten sind von allen aktiven blockierenden oder einschraenkenden Conditional-Access-Richtlinien ausgenommen'; Facts = @('v1ex'); Min = $true; ItemsLabel = 'Richtlinien'; ItemsSort = 'Richtlinie'
        Items = { param($F, $B)
            $acc = @(Get-HUSecGuidList $B.accounts)
            $common = Get-HUSecV1Common @($F.v1ex)
            foreach ($pol in @($F.v1ex)) {
                $miss = if ($acc.Count) { @($acc | Where-Object { @($pol.users) -notcontains $_ }).Count } else { -1 }
                $erg = if ($pol.badGroups) { 'Gruppe nicht lesbar' } elseif (-not @($pol.users).Count) { 'KEINE wirksame Ausnahme' } elseif ($acc.Count) { $(if ($miss) { "$miss Notfallkonto/-konten fehlen" } else { 'Notfallkonten ausgenommen' }) } elseif (@($common).Count) { 'gemeinsame Ausnahme vorhanden' } else { 'keine gemeinsame Ausnahme' }
                [pscustomobject]@{ Richtlinie = "$($pol.name)"; GiltFuer = $(if ($pol.all) { 'Alle Benutzer' } else { "$($pol.roles) Admin-Rollen" }); AusgenommeneBenutzer = @($pol.users).Count; AusgenommeneGruppen = $pol.groups; AusgenommeneRollen = $pol.exRoles
                    Ergebnis = $erg; __ExU = @($pol.exU); __ExG = @($pol.exG) }
            }
        }
        Eval = { param($F, $B)
            $pols = @($F.v1ex)
            if (-not $pols.Count) { return @{ Status = 'Info'; Count = 0; Detail = 'keine aktive blockierende oder einschraenkende Richtlinie fuer alle Benutzer oder Admin-Rollen' } }
            $bad = @($pols | Where-Object { $_.badGroups }).Count
            if ($bad) { return @{ Status = 'NichtPruefbar'; Reason = 'Technisch'; Detail = "in $bad Richtlinie(n) ist eine ausgenommene Gruppe nicht lesbar"; Complete = $false } }
            $roleHint = if (@($pols | Where-Object { $_.exRoles }).Count) { ' Ausgenommene Rollen zaehlen nicht als Notfallkonto.' } else { '' }
            $acc = @(Get-HUSecGuidList $B.accounts)
            if ($acc.Count) {
                $miss = @($pols | Where-Object { $p = $_; @($acc | Where-Object { @($p.users) -notcontains $_ }).Count })
                if ($miss.Count) { return @{ Status = 'Abweichung'; Count = $miss.Count; Detail = "hinterlegte Notfallkonten ($($acc.Count)) fehlen in $($miss.Count) von $($pols.Count) Richtlinien als Ausnahme.$roleHint" } }
                return @{ Status = 'OK'; Count = 0; Detail = "hinterlegte Notfallkonten ($($acc.Count)) sind in allen $($pols.Count) Richtlinien ausgenommen" }
            }
            $without = @($pols | Where-Object { -not @($_.users).Count }).Count
            if ($without) { return @{ Status = 'Abweichung'; Count = $without; Detail = "$without von $($pols.Count) Richtlinien ohne wirksame Ausnahme (Benutzer oder Gruppe).$roleHint" } }
            $common = @(Get-HUSecV1Common $pols)
            if (-not $common.Count) { return @{ Status = 'Abweichung'; Count = $pols.Count; Detail = "alle $($pols.Count) Richtlinien haben Ausnahmen, aber kein Konto ist in allen ausgenommen - Notfallkonto fehlt mindestens in einer.$roleHint" } }
            if ($common.Count -gt 4) { return @{ Status = 'OK'; Count = 0; Detail = "$($common.Count) Konten sind in allen $($pols.Count) Richtlinien ausgenommen - mehr als ueblich, Ausnahmen pruefen; Notfallkonten in den Sollwerten (V1 accounts) hinterlegen" } }
            @{ Status = 'OK'; Count = 0; Detail = "$($common.Count) Konto/Konten in allen $($pols.Count) Richtlinien ausgenommen - vermutlich die Notfallkonten; bitte in den Sollwerten (V1 accounts) bestaetigen" }
        } }
    # Aenderungsprotokoll (Entra-Ueberwachungsprotokoll, letzte 30 Tage): gezaehlt werden betroffene Ziele, Eintraege dieser App zaehlen nicht
    @{ Id = 'L01'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine neu vergebenen Admin-Rollen (letzte 30 Tage)'; Facts = @('audits'); Min = $false; Rolling = $true; ItemsLabel = 'Ereignisse'; ItemsSort = 'Zeit'; ItemsDesc = $true
        Items = { param($F, $B) Get-HUSecAuditRows $F.audits @('Rolle', 'RolleGruppe') -WithDetail:([bool]$B['__keepDetail']) | Select-Object Zeit, Art, Ereignis, Ziel, Von, Ergebnis, __Detail }
        Eval = { param($F, $B)
            $e = Get-HUSecAuditEval $F.audits @('Rolle', 'RolleGruppe') 'Konto/Konten'
            # Aufnahmen in Gruppen mit Admin-Rolle nicht lesbar: Gefundenes bleibt rot (mit Zeitpunkt fuer Teams), sonst nicht pruefbar statt falsch gruen
            if ($F.audits.PSObject.Properties['RoleGroupError'] -and "$($F.audits.RoleGroupError)") {
                $err = "$($F.audits.RoleGroupError)"
                if ($e.Status -eq 'Abweichung') { $e.Detail = "$($e.Detail); Aufnahmen in Gruppen mit Admin-Rolle nicht lesbar ($err)"; $e.Complete = $false; return $e }
                return @{ Status = 'NichtPruefbar'; Reason = $(if ($err -match 'HTTP 40[13]') { 'Recht' } else { 'Technisch' }); Detail = "Aufnahmen in Gruppen mit Admin-Rolle nicht lesbar ($err$(if ($err -match 'HTTP 40[13]') { ', Recht Group.Read.All' }))"; Complete = $false }
            }
            if ($F.audits.PSObject.Properties['RoleGroups'] -and [int]$F.audits.RoleGroups) { $e.Detail = "$($e.Detail); $([int]$F.audits.RoleGroups) Gruppe(n) mit Admin-Rolle mitgeprueft" }
            $e
        } }
    @{ Id = 'L02'; Area = 'Entra'; Sev = 'Hoch'; Title = 'Keine Aenderung an Domaenen oder Verbund (letzte 30 Tage)'; Facts = @('audits'); Min = $false; Rolling = $true; ItemsLabel = 'Ereignisse'; ItemsSort = 'Zeit'; ItemsDesc = $true
        Items = { param($F, $B) Get-HUSecAuditRows $F.audits @('Domaene') -WithDetail:([bool]$B['__keepDetail']) | Select-Object Zeit, Art, Ereignis, Ziel, Von, Ergebnis, __Detail }
        Eval = { param($F, $B) Get-HUSecAuditEval $F.audits @('Domaene') 'Domaene(n)' } }
    # L03/L04 nur Hinweis (Betreiber 17.11.2026): an fast jeder Schule bekommen laufend Apps Secrets und Rechte - als Abweichung dauerhaft rot
    @{ Id = 'L03'; Area = 'Apps'; Sev = 'Niedrig'; Title = 'Neue Secrets oder Zertifikate an Apps (letzte 30 Tage, nur Hinweis)'; Facts = @('audits'); Min = $false; ItemsLabel = 'Ereignisse'; ItemsSort = 'Zeit'; ItemsDesc = $true
        Items = { param($F, $B) Get-HUSecAuditRows $F.audits @('Zugangsdaten') -WithDetail:([bool]$B['__keepDetail']) | Select-Object Zeit, Art, Ereignis, Ziel, Von, Ergebnis, __Detail }
        Eval = { param($F, $B) Get-HUSecAuditEval $F.audits @('Zugangsdaten') 'App(s)' -Info } }
    @{ Id = 'L04'; Area = 'Apps'; Sev = 'Niedrig'; Title = 'Neu erteilte App-Rechte oder Zustimmungen (letzte 30 Tage, nur Hinweis)'; Facts = @('audits'); Min = $false; ItemsLabel = 'Ereignisse'; ItemsSort = 'Zeit'; ItemsDesc = $true
        Items = { param($F, $B) Get-HUSecAuditRows $F.audits @('AppRechte') -WithDetail:([bool]$B['__keepDetail']) | Select-Object Zeit, Art, Ereignis, Ziel, Von, Ergebnis, __Detail }
        Eval = { param($F, $B) Get-HUSecAuditEval $F.audits @('AppRechte') 'App(s)' -Info } }
    @{ Id = 'L05'; Area = 'Entra'; Sev = 'Niedrig'; Title = 'Bedingter Zugriff geaendert (letzte 30 Tage, nur Hinweis)'; Facts = @('audits'); Min = $false; ItemsLabel = 'Ereignisse'; ItemsSort = 'Zeit'; ItemsDesc = $true
        Items = { param($F, $B) Get-HUSecAuditRows $F.audits @('CA') -WithDetail:([bool]$B['__keepDetail']) | Select-Object Zeit, Art, Ereignis, Ziel, Von, Ergebnis, __Detail }
        Eval = { param($F, $B) Get-HUSecAuditEval $F.audits @('CA') 'Richtlinie(n) oder Ort(e)' -Info } }
    # Handpruefung (Baseline 2.1-2.4 und 3.2): Graph liefert diese Punkte nicht
    @{ Id = 'M01'; Area = 'Handpruefung'; Sev = 'Hoch'; Title = 'Lokales AD: Admin-Konten sind nicht delegierbar'; Facts = @(); Min = $false; Manual = $true; Eval = $script:HUSecManualEval }
    @{ Id = 'M02'; Area = 'Handpruefung'; Sev = 'Mittel'; Title = 'Lokales AD: keine Computer mit Betriebssystem ohne Support'; Facts = @(); Min = $false; Manual = $true; Eval = $script:HUSecManualEval }
    @{ Id = 'M03'; Area = 'Handpruefung'; Sev = 'Hoch'; Title = 'Lokales AD: keine Konten ohne Kennwortpflicht'; Facts = @(); Min = $false; Manual = $true; Eval = $script:HUSecManualEval }
    @{ Id = 'M04'; Area = 'Handpruefung'; Sev = 'Hoch'; Title = 'Lokales AD: LAPS auf Clients und Servern, getrennte Admin-Konten (Tier)'; Facts = @(); Min = $false; Manual = $true; Eval = $script:HUSecManualEval }
    @{ Id = 'M05'; Area = 'Handpruefung'; Sev = 'Niedrig'; Title = 'SharePoint und OneDrive: Freigabelinks laufen ab'; Facts = @(); Min = $false; Manual = $true; Eval = $script:HUSecManualEval }
)

# Kurzerklaerung je Regel (Warum wird das geprueft?) fuer das Detailfenster
$script:HUSecWhy = @{
    L01 = 'Ein neuer Administrator ist der haeufigste Weg, sich dauerhaft Zugang zu sichern. Gezeigt wird jede Rollenvergabe der letzten 30 Tage aus dem Entra-Ueberwachungsprotokoll, auch berechtigte. Pruefen, ob jede Vergabe gewollt war. Die Zelle bleibt rot, solange die Vergabe im Protokoll steht (30 Tage mit Entra ID P1, sonst 7), und wird dann von selbst wieder gruen. Eine Ausnahme gilt nur fuer die Vergaben, die beim letzten Pruefen zu sehen waren; jede spaetere Vergabe macht die Zelle wieder rot. Mitgezaehlt werden Aufnahmen in Gruppen, denen eine Admin-Rolle zugewiesen ist (rollenzuweisbare Gruppen). Nicht erkannt werden berechtigte Mitgliedschaften ueber PIM fuer Gruppen und neue Besitzer von Apps.'
    L02 = 'Eine neue Domaene oder ein geaenderter Verbund (Federation) kann Anmeldungen an einen fremden Dienst umleiten. Solche Aenderungen sind in Schulen selten und sollten immer bekannt sein. Eine Ausnahme gilt nur fuer Aenderungen, die beim letzten Pruefen zu sehen waren; jede spaetere macht die Zelle wieder rot.'
    L03 = 'Nur Hinweis: Ein neues Secret oder Zertifikat an einer App erlaubt Zugriff im Namen dieser App, ohne Benutzer und ohne MFA. Gezaehlt werden betroffene Apps, geloeschte Secrets zaehlen nicht, ausgetauschte schon. Erneuerungen durch HU-MultiTenant selbst stehen in der Liste, zaehlen aber nicht. Pruefen, ob jede Aenderung bekannt ist.'
    L04 = 'Nur Hinweis: Neue App-Rechte und Zustimmungen geben Apps Zugriff auf Daten im Tenant. Jede einzelne Berechtigung erzeugt einen eigenen Eintrag, gezaehlt werden deshalb betroffene Apps. Pruefen, ob jede App bekannt ist; heikle Rechte zeigt A42.'
    L05 = 'Nur Hinweis: Aenderungen an Richtlinien fuer bedingten Zugriff und an benannten Orten der letzten 30 Tage, mit Ausloeser. Hilft beim Nachvollziehen, wer wann etwas geaendert hat.'
    A01 = 'Richtlinien im Berichtsmodus schuetzen nicht. Geprueft wird nur, dass mindestens eine Richtlinie aktiv ist (Sollwert minEnabled, je Tenant aenderbar). Welche Richtlinien aktiv sein sollen, prueft diese Regel nicht.'
    A04 = 'Alte Protokolle (POP, IMAP, SMTP-Basic) umgehen MFA. Eine Richtlinie sollte sie blockieren.'
    A08 = 'Zu viele Global Administratoren vergroessern die Angriffsflaeche, zu wenige gefaehrden die Erreichbarkeit. Soll: 2 bis 4.'
    A14 = 'Gaeste sollen im Verzeichnis moeglichst wenig sehen koennen (eingeschraenkteste Rolle).'
    A15 = 'Wer Gaeste einladen darf, bestimmt, wer externe Konten anlegen kann.'
    A17 = 'Duerfen Benutzer Apps selbst zustimmen, kann eine Phishing-App Zugriff auf Daten bekommen. Ueber Sollwert A17 allowed laesst sich die Portal-Einstellung "verifizierte Herausgeber, schwach eingestufte Berechtigungen" (gering) bzw. "von Microsoft verwaltet" (empfohlen) als ok werten - alles andere dann mit Admin-Freigabe (A41).'
    V5  = 'Ohne MFA-Grundschutz reicht ein gestohlenes Passwort. Entweder Security Defaults, eine MFA-Richtlinie fuer alle Benutzer oder mehrere Richtlinien, die zusammen alle abdecken (z. B. je Gruppe) - diese im Sollwert V5 policies eintragen (Nummer am Namensanfang oder voller Name); dann muessen alle vorhanden und aktiv sein.'
    A02 = 'Administratorkonten sind das beliebteste Angriffsziel. Ohne MFA reicht ein gestohlenes Passwort fuer Vollzugriff.'
    A03 = 'Gast-Konten werden oft schwach geschuetzt. MFA soll auch fuer sie gelten.'
    A09 = 'Ein Administratorkonto ohne MFA-Registrierung ist ein Einfallstor, auch wenn eine MFA-Richtlinie besteht. Notfallkonten sind bewusst ohne MFA.'
    V15 = 'Sichtbare Namen in Admin-Berichten (Nutzung, Anmeldungen) geben Schuelerdaten an alle weiter, die diese Berichte sehen.'
    A19 = 'Laeuft das letzte Secret oder Zertifikat einer App ab, faellt die Funktion aus (z.B. Berichte, Mails, Anmeldung).'
    E01 = 'Ohne zugewiesene Compliance-Richtlinie gilt jedes Geraet als konform (je nach Einstellung).'
    E03 = 'Viele nicht konforme Geraete deuten auf fehlende Updates, Verschluesselung oder Schutz hin. Grenze in baseline.json aenderbar.'
    E04 = 'Unverschluesselte Notebooks gefaehrden Schuelerdaten bei Verlust. Grenze in baseline.json aenderbar.'
    A43 = 'Ist die Selbstregistrierung an, kann sich jede Person mit einer Mailadresse der Schuldomain selbst ein Konto anlegen bzw. Testabos (z. B. Power BI) holen - am Systembetreuer vorbei. Geprueft wird die Autorisierungsrichtlinie (Baseline 1.4).'
    A44 = 'B2B Direct Connect erlaubt Konten fremder Tenants den Zugriff auf geteilte Teams-Kanaele ohne Gastkonto - dann fehlt jede Spur im eigenen Verzeichnis. Standard bei Microsoft ist blockiert. Ob MFA und Geraete fremder Tenants vertraut wird, steht zur Kenntnis dabei (Baseline 1.6).'
    A45 = 'Mit einer Admin-Zustimmung fuer alle Benutzer darf eine App im Namen JEDES Benutzers handeln, z. B. alle Postfaecher oder Dateien lesen, die der jeweilige Benutzer sieht. Gezaehlt werden Apps mit kritischen delegierten Rechten (Mail, Dateien, Verzeichnis schreiben ...); die Liste zeigt alle Zustimmungen. Microsoft-eigene Apps tauchen auch auf. Braucht laut Microsoft das Leserecht Directory.Read.All.'
    A46 = 'Wer nach aussen teilen darf, entscheidet die Gesamteinstellung fuer SharePoint und OneDrive. Empfohlen: hoechstens mit bereits eingeladenen Gaesten. Anonyme Links prueft A33, Domaenen-Einschraenkungen A36.'
    K01 = 'Konten, die niemand mehr nutzt (ausgeschiedene Lehrkraefte, Absolventen), sind ein leichtes Ziel: Kennwort-Angriffe fallen nicht auf. Gezaehlt werden aktive Konten ohne erfolgreiche Anmeldung seit mehr als 180 Tagen (Sollwert K01 staleDays); Konten, die juenger sind, zaehlen nicht. Mit Sollwert K01 groups (Objekt-IDs) nur Mitglieder dieser Gruppen, z. B. Lehrkraefte und Personal. Braucht Entra ID P1 (Anmeldedaten).'
    K02 = 'Deaktivierte Konten mit Lizenz kosten Lizenzen, die anderen fehlen. Bei Konten aus dem lokalen AD die Lizenz ueber die Gruppe bzw. Zuweisung entfernen.'
    K03 = 'Sind Lizenzen aufgebraucht, bekommen neue Schueler oder Lehrkraefte keine Office-Apps oder kein Postfach. Gemeldet wird je Lizenzart ab 95 % Belegung (Sollwert K03 maxPercent) oder wenn mehr belegt als vorhanden ist.'
    K04 = 'Viele falsche Kennwoerter fuer ein Konto in kurzer Zeit deuten auf einen Rateangriff hin (Kennwort-Spray). Gezaehlt werden Anmeldungen mit Fehler 50126 (falscher Benutzername oder falsches Kennwort) der letzten 24 Stunden, ab 20 je Konto (Sollwert K04 maxFailed). Braucht Entra ID P1.'
    K05 = 'Erfolgreiche Anmeldungen aus Laendern, in denen niemand arbeitet, sind oft uebernommene Konten - oder Ausnahmen vom Geoblock (A24). Gezaehlt werden die letzten 24 Stunden; erlaubt sind die Laender im Sollwert K05 countries (Standard AT, DE). Konten mit eigenem VPN lassen sich ueber den Sollwert K05 accounts (Objekt-IDs) ausnehmen; eine Ausnahme wuerde die ganze Regel ausblenden. Die Liste fasst je Konto, Land und Ort zusammen. Bei grossen Tenants kann das Lesen etwas dauern. Braucht Entra ID P1.'
    K06 = 'Gefaehrdete Benutzer laut Entra ID Protection (z. B. Kennwort in einem Datenleck gefunden, Anmeldung von verdaechtiger Adresse). Im Portal sieht man mit P1 eine eingeschraenkte Liste; ueber Graph gibt es die Daten nur mit Entra ID P2 (mit P1 verweigert Graph den Abruf) - ohne P2 steht hier "? Lizenz", dann hilft K07 (riskante Anmeldungen aus dem Anmeldeprotokoll, geht mit P1). Mit P2 braucht es das Recht IdentityRiskyUser.Read.All. Behebung: Kennwort zuruecksetzen lassen, danach im Portal "Risiko verwerfen".'
    K07 = 'Anmeldungen, die Microsoft als riskant einstuft (z. B. anonyme oder als boesartig bekannte Adresse, Kennwort-Spray, unmoegliche Reise), aus dem Anmeldeprotokoll. Das geht anders als K06 auch mit Entra ID P1: Der Risikostatus und die Art der Erkennung sind lesbar, nur Risikostufe und Grund bleiben ohne P2 verborgen. Ein Konto zaehlt, wenn eine riskante Anmeldung erfolgreich war oder das Kennwort angenommen und die Anmeldung erst danach gestoppt wurde (MFA verlangt, bedingter Zugriff, abgelaufenes Kennwort, Rueckfrage "Angemeldet bleiben?") - das Kennwort ist dann vermutlich bekannt. Als kompromittiert bestaetigte Anmeldungen zaehlen mit. Reine Fehlversuche (falsches Kennwort, gesperrtes Konto) stehen nur in der Liste. Geprueft werden die letzten 7 Tage (Sollwert K07 days, 1 bis 30) und nur interaktive Anmeldungen. Die Teams-Meldung nennt nur Neues seit dem Soll-Stand (neuere Anmeldung oder mehr Konten); eine Ausnahme deckt nur, was beim letzten Pruefen zu sehen war. Manche Erkennungen rechnet Microsoft erst nachtraeglich - eine aeltere Anmeldung kann also spaeter dazukommen; eine bestehende Ausnahme deckt sie mit. Behebung: Kennwort zuruecksetzen, Sitzungen widerrufen, MFA pruefen.'
    E05 = 'Standard bei Microsoft: Geraete ohne zugewiesene Compliance-Richtlinie gelten als konform. Mit bedingtem Zugriff "konformes Geraet" kommt so jedes nicht erfasste Geraet durch. Empfohlen: als nicht konform markieren (Intune > Endpoint-Sicherheit > Geraetekompatibilitaet > Einstellungen).'
    E06 = 'Ohne Mindestversion gelten auch alte, nicht mehr unterstuetzte Windows-Staende als konform. Die Zelle nennt die gesetzte Version, damit die Tenants vergleichbar sind.'
    E07 = 'Ohne Update-Ring entscheidet jedes Geraet selbst, wann es Sicherheitsupdates installiert. Qualitaetsupdates (monatliche Sicherheitsupdates) sollen hoechstens 7 Tage zurueckgestellt sein (Sollwert E07 maxQualityDays). Gezaehlt werden Update-Ringe (Windows Update for Business) mit Zuweisung.'
    E08 = 'Ohne Richtlinie entscheidet der Zufall, ob Notebooks verschluesselt sind. Gezaehlt werden Endpoint-Sicherheit > Datentraegerverschluesselung (auch alte Vorlagen) und Konfigurationsprofile Endpoint Protection mit BitLocker. Eine zugewiesene Sicherheits-Baseline zaehlt ersatzweise. Ob die Geraete wirklich verschluesselt sind, zeigt E04.'
    E09 = 'Die Antivirus-Richtlinie legt Echtzeitschutz, Cloud-Schutz und Manipulationsschutz einheitlich fest. Gezaehlt werden Endpoint-Sicherheit > Antivirus (auch alte Vorlagen); eine zugewiesene Sicherheits-Baseline zaehlt ersatzweise. Einstellungen in Geraetebeschraenkungs-Profilen werden nicht erkannt.'
    E10 = 'Eine einheitliche Firewall-Richtlinie verhindert, dass Benutzer oder Programme die Windows-Firewall abschalten. Gezaehlt werden Endpoint-Sicherheit > Firewall und Konfigurationsprofile Endpoint Protection mit eingeschalteter Firewall; eine zugewiesene Sicherheits-Baseline zaehlt ersatzweise.'
    E11 = 'Ohne LAPS haben oft alle Geraete dasselbe lokale Admin-Kennwort - wer es kennt, kommt auf jedes Geraet. Gezaehlt werden Richtlinien unter Endpoint-Sicherheit > Kontoschutz mit LAPS im Namen der Vorlage oder Richtlinie. LAPS ueber eigene Einstellungskatalog-Profile wird nicht erkannt (dann als Ausnahme eintragen).'
    E12 = 'Geraete, die sich lange nicht melden, bekommen keine Updates und Richtlinien mehr - verloren, kaputt oder ausgeschieden. Nur zur Kenntnis; Grenze Sollwert E12 staleDays (30 Tage).'
    E13 = 'ASR-Regeln blockieren typische Angriffswege (Office-Makros starten Programme, Skripte aus Mails, Diebstahl von Anmeldedaten). Gezaehlt werden Richtlinien unter Endpoint-Sicherheit > Verringerung der Angriffsflaeche.'
    E14 = 'Die EDR-Richtlinie meldet die Geraete bei Defender for Endpoint an; erst dann sieht das Defender-Portal Angriffe auf den Geraeten. Braucht eine Defender-for-Endpoint-Lizenz; ohne Lizenz als Ausnahme eintragen.'
    E15 = 'Ohne Verbindung zwischen Intune und Defender for Endpoint fehlen Risikostufe der Geraete und automatisches Onboarding. Geprueft wird der Connector in Intune (Status aktiviert oder verfuegbar).'
    E16 = 'Offene Alarme mit Schweregrad hoch oder mittel aus dem Defender-Portal (Status neu oder in Bearbeitung). Erledigte Alarme dort schliessen, dann verschwinden sie hier.'
    C02 = 'Gaeste in Teams mit Minderjaehrigen sind heikel. Hier nur die Zahl der Gastkonten, damit Aenderungen auffallen; die Mitgliedschaften zeigt C06.'
    C03 = 'Ein Team ohne Besitzer verwaltet niemand: keiner nimmt Mitglieder heraus, prueft Gaeste oder raeumt auf. Besitzer koennen auch ausgeschiedene Lehrkraefte gewesen sein, deren Konto geloescht wurde.'
    C04 = 'Nur zur Kenntnis: faellt der einzige Besitzer aus (Karenz, Abgang), ist das Team verwaist. Microsoft empfiehlt mindestens zwei Besitzer.'
    C05 = 'Einem oeffentlichen Team kann jeder im Tenant beitreten - auch Schueler - und Dateien und Unterhaltungen lesen. Klassen-Teams sind normalerweise privat. Gewollte oeffentliche Teams als Ausnahme eintragen.'
    C06 = 'Externe Personen in Teams mit Minderjaehrigen sehen Unterhaltungen, Dateien und Mitgliederlisten. Die Liste zeigt jeden Gast mit seinen Teams und M365-Gruppen (direkte Mitgliedschaft; Sicherheitsgruppen und Verteiler werden nicht geprueft). Gewollte Gaeste als Ausnahme eintragen.'
    C07 = 'Duerfen alle Benutzer Teams und M365-Gruppen anlegen, entstehen schnell viele Teams von Schuelern ohne Aufsicht. Empfohlen: Anlegen nur fuer eine Gruppe (z.B. Lehrkraefte) erlauben - Einstellung EnableGroupCreation und GroupCreationAllowedGroupId (Microsoft Learn, Gruppeneinstellungen). Sicherheitsgruppen prueft A22.'
    C08 = 'Ein Gast als Besitzer kann Mitglieder und weitere Gaeste aufnehmen. Standard bei Microsoft ist aus. Ob Gaeste ueberhaupt hinzugefuegt werden duerfen, steht zur Kenntnis dabei.'
    A25 = 'Ohne diese Sperre koennen normale Benutzer (auch Schueler) die Adminportale oeffnen und viele Verzeichnisdaten lesen. Gesucht wird eine aktive Richtlinie fuer alle Benutzer mit Blockieren und Ziel Microsoft-Adminportale. Ausgenommen sein duerfen nur Admin-Rollen, als Admin-Gruppe hinterlegte Gruppen (Sollwert A25 adminGroups) und hoechstens 4 einzelne Konten (Notfallkonten); jede andere Gruppe gilt als zu breite Ausnahme (Baseline 1.14). Hinweis laut Microsoft: die Sperre betrifft auch die Microsoft-365-Selbstinstallationsseite (Office-Installation durch Benutzer) und nicht Graph oder PowerShell.'
    A27 = 'Konten mit Admin-Rolle, die niemand mehr nutzt, sind ein leichtes Ziel. Gezaehlt werden aktive Konten mit Rolle (direkt oder ueber eine rollenzuweisbare Gruppe) ohne ERFOLGREICHE Anmeldung seit mehr als 90 Tagen (Sollwert staleDays; Baseline 1.10). Fehlversuche zaehlen nicht als Aktivitaet. Hinterlegte Notfallkonten (V1) sind ausgenommen. PIM-berechtigte Rollen (P2) und Dienstprinzipale werden nicht bewertet.'
    A28 = 'Entra Kennwortschutz verbietet bekannte schwache Kennwoerter auch im lokalen AD. Geprueft wird nur die Einstellung im Tenant (an, Modus Erzwingen); ob der Agent auf den Domaenencontrollern laeuft, sieht die App nicht (Baseline 1.1).'
    A29 = 'PIM vergibt Admin-Rechte nur zeitlich begrenzt und mit Genehmigung. Die Regel zeigt nur, ob die Lizenz vorhanden ist (Entra ID P2 oder ID Governance, erkannt ueber die Plan-ID; Baseline 1.3). Ersatz mit P1: dauerhafte Admin-Rollen klein halten und Rollen regelmaessig von Hand pruefen.'
    A30 = 'Wird ein Admin-Konto bei riskanter Anmeldung nicht abgefangen, bleibt ein gestohlenes Kennwort nutzbar. OK ist eine aktive Richtlinie fuer alle Benutzer oder Admin-Rollen bei Anmelderisiko mittel oder hoch, die blockiert oder MFA bei jeder Anmeldung verlangt (Microsoft-Vorlage). Braucht Entra ID P2 (Baseline 1.9); mit P1 helfen Geoblock, MFA fuer alle und das Blockieren von Legacy-Auth und Geraetecode-Flow.'
    A31 = 'Partner-Organisationen duerfen je nach Einstellung auf den Tenant zugreifen. Die Liste zeigt die konfigurierten Partner mit ihrer Tenant-ID (Baseline 1.6). Nicht ohne Not entfernen.'
    A33 = 'Anonyme Links ohne Anmeldung lassen sich weiterleiten, der Zugriff ist dann nicht mehr nachvollziehbar. Ob Links ein Ablaufdatum haben, liefert Graph nicht und wird nicht geprueft (Baseline 3.2).'
    A34 = 'SharePoint-Zugriff mit alten Protokollen umgeht MFA und bedingten Zugriff. Ausschalten, sobald keine alte Anwendung mehr darauf zugreift.'
    A35 = 'Externe Benutzer, die Freigaben weitergeben, vergroessern den Kreis der Zugriffsberechtigten ohne dein Zutun.'
    A36 = 'Nur zur Kenntnis: ob externe Freigaben auf bestimmte Domaenen beschraenkt sind und ob inaktive Sitzungen abgemeldet werden. Keine Abweichung, kein Sollwert.'
    A37 = 'Ein Admin-Konto aus dem lokalen AD faellt mit dem lokalen AD: wer dort ein Kennwort zuruecksetzt oder einen Domaenencontroller uebernimmt, hat auch den Tenant. Microsoft empfiehlt reine Cloud-Konten fuer Admin-Rollen. Gezaehlt werden Konten mit Rolle direkt oder ueber eine rollenzuweisbare Gruppe; PIM-berechtigte Rollen (P2) werden nicht aufgeloest.'
    A38 = 'Steht die Synchronisierung, bleiben ausgeschiedene Konten in der Cloud aktiv und neue fehlen. Bei Sync alle 30 Minuten (Standard) ist ein Abstand ueber 3 Stunden ein Ausfall. Sollwert: letzter Sync hoechstens 180 Minuten her.'
    A39 = 'Sync-Fehler entstehen meist durch doppelte UPN oder Mailadressen; das Objekt wird dann nicht oder nur teilweise synchronisiert. Die Liste zeigt Objekt, Eigenschaft und Wert.'
    A40 = 'SMS und Sprachanruf lassen sich per SIM-Tausch oder Weiterleitung abfangen. Microsoft empfiehlt Authenticator-App, Passkey oder FIDO2. Der E-Mail-Code wird nicht gewertet, weil Gaeste ihn zur Anmeldung brauchen koennen.'
    A41 = 'Duerfen Benutzer Apps nicht selbst zustimmen (A17), sollen sie wenigstens eine Freigabe anfragen koennen - sonst weichen sie auf Umwege aus.'
    A42 = 'Diese Rechte erlauben einer App ohne angemeldeten Benutzer, Rollen zu vergeben, das Verzeichnis oder Richtlinien zu aendern oder alle Postfaecher und Dateien zu lesen bzw. zu aendern. Geprueft werden nur Anwendungsrechte auf Microsoft Graph (nicht Exchange- oder SharePoint-eigene Schnittstellen und keine delegierten Zustimmungen fuer alle Benutzer). Die App dieses Programms wird angezeigt, aber nicht mitgezaehlt. Gewollte Apps (z. B. die Sync-App der Schulverwaltung) im Sollwert A42 allowedApps eintragen - sie stehen dann in der Liste, zaehlen aber nicht.'
    A32 = 'Der Secure Score von Microsoft zeigt in Prozent, wie viele Sicherheitsempfehlungen umgesetzt sind. Verlauf ueber den Katalog-Verlauf vergleichbar (Baseline 3.1).'
    A26 = 'Gaeste, die ihre Einladung nie angenommen haben, sind totes Gewicht und koennen spaeter von Dritten uebernommen werden (Mailadresse faellt weg oder wird neu vergeben). Laut Baseline 1.12 entfernen. Sollwert: Einladungen aelter als 30 Tage, gezaehlt ab der letzten (erneut gesendeten) Einladung.'
    A21 = 'Das alte MSOL-PowerShell wird nicht mehr unterstuetzt und umgeht moderne Schutzfunktionen. Blockieren, sobald keine Skripte es mehr nutzen.'
    A22 = 'Wenn jeder Benutzer Apps, Sicherheitsgruppen oder neue Tenants anlegen darf, entstehen unkontrollierte Zugriffe und Wildwuchs.'
    A23 = 'Gaeste bleiben sonst lange angemeldet. Eine Anmeldehaeufigkeit zwingt sie, sich regelmaessig neu zu authentifizieren. Gezaehlt wird eine aktive Richtlinie fuer Gaeste (oder alle Benutzer) mit Anmeldehaeufigkeit hoechstens 24 Stunden bzw. jedes Mal (Sollwert A23 maxHours; Baseline 1.8).'
    A24 = 'Anmeldungen aus Laendern, in denen niemand arbeitet, sind fast immer Angriffe. Gezaehlt wird eine aktive Richtlinie: Blockieren, alle Benutzer, alle Apps, keine Spezialbedingung (Geraetecode-Flow, Client-Apps, Plattform, Risiko, Benutzeraktion) und Laender-Standorte - als Sperrliste (Laender eingeschlossen) oder Erlaubnisliste (alle Orte ausser erlaubte Laender bzw. vertrauenswuerdige Orte). Reine IP-Bereiche zaehlen nicht. Welche Laender gesperrt sind, wird nicht bewertet; Ausnahmen werden genannt (Microsoft Learn, Block access by location).'
    V1  = 'Notfallkonten muessen von jeder Richtlinie ausgenommen sein, die aussperren kann, sonst sperrt eine fehlerhafte Richtlinie alle aus. Geprueft werden aktive Richtlinien fuer alle Benutzer oder Admin-Rollen, die blockieren oder etwas verlangen (MFA, Geraet, Nutzungsbedingungen ...); reine Sitzungs- und Berichtsrichtlinien brauchen keine Ausnahme (Microsoft Learn, Notfallzugriffskonten). Ausgenommene Gruppen werden aufgeloest (auch verschachtelt). Mit hinterlegten Notfallkonten (Sollwert V1 accounts, Objekt-IDs) muss jedes in jeder Richtlinie ausgenommen sein; ohne Sollwert muss mindestens ein Konto in allen Richtlinien ausgenommen sein. Rollen als Ausnahme zaehlen nicht. Ob das Konto selbst einen Passkey/FIDO2-Schluessel hat, wird nicht gelesen.'
    V11 = 'Der Geraetecode-Flow wird fuer Phishing missbraucht und selten gebraucht. Er sollte per Richtlinie blockiert sein.'
    M01 = 'Ein delegierbares Admin-Konto kann ein Server mit Delegierung im Namen des Admins weiterverwenden - ein gekaperter Server wird so zum Domaenen-Admin. Bei Domaenen-, Organisations- und Schema-Admins sowie Dienstkonten mit hohen Rechten "Konto ist vertraulich und kann nicht delegiert werden" setzen oder sie in die Gruppe "Protected Users" aufnehmen (Baseline 2.1). Liegt im lokalen AD, Graph liefert das nicht - von Hand pruefen und hier bestaetigen, gilt 12 Monate.'
    M02 = 'Computer mit Windows ohne Sicherheitsupdates (z. B. Windows 10 ausser LTSC, Server 2012 R2) sind leichte Ziele im Netz. Im lokalen AD die Computerkonten nach Betriebssystem pruefen, alte Geraete ersetzen oder deaktivieren (Baseline 2.2). Von Hand pruefen und hier bestaetigen, gilt 12 Monate.'
    M03 = 'Konten mit dem Kennzeichen "Kennwort nicht erforderlich" (PASSWD_NOTREQD) koennen ein leeres Kennwort haben. Im lokalen AD suchen und das Kennzeichen entfernen; Vertrauensstellungs-Konten haben es absichtlich (Baseline 2.3). Von Hand pruefen und hier bestaetigen, gilt 12 Monate.'
    M04 = 'Gleiche lokale Admin-Kennwoerter erlauben die Ausbreitung von Rechner zu Rechner. Windows LAPS auf Clients und Servern im lokalen AD (cloudverwaltete Geraete prueft E11) und getrennte Konten fuer Domaenen-, Server- und Client-Verwaltung (Tier-Konzept) (Baseline 2.4). Von Hand pruefen und hier bestaetigen, gilt 12 Monate.'
    M05 = 'Links fuer "Jeder" sollen nach einer festen Zahl von Tagen ablaufen, sonst bleiben geteilte Dateien fuer immer offen. Graph liefert diese Einstellung nicht (sharepointSettings hat kein Feld dafuer) - im SharePoint Admin Center unter Richtlinien > Freigabe pruefen (Baseline 3.2). Ob anonyme Links ueberhaupt erlaubt sind, prueft A33. Bestaetigung gilt 12 Monate.'
}
function Get-HUSecWhy([string]$RuleId) { if ($script:HUSecWhy.ContainsKey($RuleId)) { return $script:HUSecWhy[$RuleId] } return '' }

function Get-HUSecRules { return @($script:HUSecRules | ForEach-Object { [pscustomobject]$_ }) }

# ============================================================================
# Lauf
# ============================================================================
function Invoke-HUSecCatalog {
    <#
    .SYNOPSIS
        Wertet die Regeln fuer einen Tenant aus. Gibt je Regel ein Ergebnis zurueck (nie eine leere Liste = OK).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [string[]]$RuleIds = @(), $Context = $null, [datetime]$Now = (Get-Date))
    $ctx = if ($Context) { $Context } else { New-HUSecContext -TenantKey $TenantKey -Settings $Settings }
    $rules = @(Get-HUSecRules | Where-Object { -not $RuleIds.Count -or $RuleIds -contains $_.Id })
    $bl = Get-HUSecBaseline -TenantKey $TenantKey -Rules (Get-HUSecRules)
    $exc = @(Get-HUSecExceptions)
    $man = $null
    $out = New-Object System.Collections.Generic.List[object]
    $off = @(@($bl.Values['Katalog'].disabled) | ForEach-Object { "$_".ToUpperInvariant() } | Where-Object { $_ })
    foreach ($r in $rules) {
        # abgeschaltet (Sollwert Katalog disabled oder enabled = false): gar nicht lesen, Zelle "aus"; Mindeststandard bleibt immer an
        $rb = $bl.Values[$r.Id]
        if (-not $r.Min -and ($off -contains "$($r.Id)" -or ($rb -and $rb.ContainsKey('enabled') -and $rb.enabled -eq $false))) {
            $out.Add((New-HUSecResult -Rule $r -Tenant $TenantKey -Status 'Info' -Reason 'Aus' -Detail 'in den Sollwerten abgeschaltet')); continue
        }
        $facts = @{}
        $fail = $null
        foreach ($k in $r.Facts) {
            $fact = Get-HUSecFact -Ctx $ctx -Key $k
            if (-not $fact.Ok) { $fail = $fact; break }
            $facts[$k] = $fact.Data
        }
        if ($fail) { $out.Add((New-HUSecResult -Rule $r -Tenant $TenantKey -Status 'NichtPruefbar' -Reason $fail.Reason -Detail $fail.Detail -Complete $false)); continue }
        $b = if ($bl.Values.ContainsKey($r.Id)) { @{} + $bl.Values[$r.Id] } else { @{} }
        if ($bl.Values.ContainsKey('V1')) { $b['__breakGlass'] = $bl.Values['V1'].accounts }   # Notfallkonten fuer A25/A27
        if ($r.PSObject.Properties['Manual'] -and $r.Manual) {
            if ($null -eq $man) { $man = @(Get-HUSecManual) }
            $b['__manual'] = @($man | Where-Object { $_.ruleId -eq $r.Id -and $_.tenant -eq $TenantKey })[0]; $b['__now'] = $Now
        }
        try {
            $e = & $r.Eval $facts $b
            $cnt = if ($e.ContainsKey('Count')) { $e.Count } else { $null }
            $cmp = if ($e.ContainsKey('Complete')) { [bool]$e.Complete } else { $true }
            $rs = if ($e.ContainsKey('Reason')) { "$($e.Reason)" } else { '' }
            $res = New-HUSecResult -Rule $r -Tenant $TenantKey -Status $e.Status -Reason $rs -Count $cnt -Detail "$($e.Detail)" -Complete $cmp
            # nur bei Regeln mit gleitendem Zeitraum: Zeitpunkt des neuesten Ereignisses (Soll-Vergleich, wird nicht gespeichert)
            if ($e.ContainsKey('Latest')) { $res | Add-Member -NotePropertyName Latest -NotePropertyValue "$($e.Latest)" -Force }
            if ($res.Status -eq 'Abweichung') {
                $x = Find-HUSecException $res $exc $Now
                if ($x) { $res.Status = 'Ausnahme'; $res.ExceptionId = "$($x.id)" }
            }
            $out.Add($res)
        }
        catch { $out.Add((New-HUSecResult -Rule $r -Tenant $TenantKey -Status 'Fehler' -Reason 'Technisch' -Detail 'Fehler bei der Auswertung der Regel' -Complete $false)) }
    }
    foreach ($m in $bl.Errors) { $out.Add([pscustomobject]@{ RuleId = '-'; Area = 'Katalog'; Title = 'Sollwerte'; Sev = 'Hoch'; Tenant = $TenantKey; Status = 'Fehler'; Reason = 'Technisch'; Count = $null; Detail = $m; Complete = $false; ExceptionId = '' }) }
    return $out.ToArray()
}

# ============================================================================
# Betroffene Objekte auf Anforderung (nur Anzeige, wird nicht gespeichert und nicht in den Verlauf geschrieben)
# ============================================================================
# Detailliste darf gespeichert werden: nur Listen ohne Personendaten (z. B. App-Namen und Rechte), am Regel-Schluessel Export = $true
function Test-HUSecItemsExport([string]$RuleId) {
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    return [bool]($rule -and $rule.PSObject.Properties['Export'] -and $rule.Export)
}

function Get-HUSecItemsLabel([string]$RuleId) {
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    if ($rule -and $rule.PSObject.Properties['ItemsLabel']) { return "$($rule.ItemsLabel)" }
    return 'Konten'
}

function Get-HUSecItems {
    [CmdletBinding()]
    # -KeepDetail: verstecktes Feld __Detail (Detailfenster) behalten - nur fuer die Oberflaeche; Remote FB und Zusatzmodule bekommen es nie
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, [Parameter(Mandatory)][string]$RuleId, $Context = $null, [switch]$KeepDetail)
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    if (-not $rule -or -not $rule.PSObject.Properties['Items']) { return @() }
    $ctx = if ($Context) { $Context } else { New-HUSecContext -TenantKey $TenantKey -Settings $Settings }
    $facts = @{}
    foreach ($k in $rule.Facts) {
        $fact = Get-HUSecFact -Ctx $ctx -Key $k
        if (-not $fact.Ok) { throw "Daten nicht lesbar ($($fact.Reason)): $($fact.Detail)" }
        $facts[$k] = $fact.Data
    }
    $bl = Get-HUSecBaseline -TenantKey $TenantKey -Rules (Get-HUSecRules)
    $b = if ($bl.Values.ContainsKey($RuleId)) { @{} + $bl.Values[$RuleId] } else { @{} }
    if ($bl.Values.ContainsKey('V1')) { $b['__breakGlass'] = $bl.Values['V1'].accounts }
    $b['__keepDetail'] = [bool]$KeepDetail
    $items = @(& $rule.Items $facts $b)
    if ($rule.PSObject.Properties['ItemsSignIn'] -and $rule.ItemsSignIn) {
        # Rollen je Konto (nur direkte, aktive Zuweisungen; keine Gruppen-/PIM-eligible-Rollen)
        $roleMap = @{}; $roleErr = $false
        try {
            $defs = @{}
            foreach ($d in @(Invoke-HUSecFetch -TenantKey $TenantKey -Settings $Settings -Endpoint "/roleManagement/directory/roleDefinitions?`$select=id,displayName" -All)) { $defs["$($d.id)"] = "$($d.displayName)" }
            foreach ($a in @(Invoke-HUSecFetch -TenantKey $TenantKey -Settings $Settings -Endpoint "/roleManagement/directory/roleAssignments?`$select=principalId,roleDefinitionId" -All)) {
                $nm = if ($defs.ContainsKey("$($a.roleDefinitionId)")) { $defs["$($a.roleDefinitionId)"] } else { "$($a.roleDefinitionId)" }
                if (-not $roleMap.ContainsKey("$($a.principalId)")) { $roleMap["$($a.principalId)"] = New-Object System.Collections.Generic.List[string] }
                if (-not $roleMap["$($a.principalId)"].Contains($nm)) { $roleMap["$($a.principalId)"].Add($nm) }
            }
        } catch { $roleErr = $true }
        foreach ($i in $items) {
            $rl = if ($roleErr) { '(nicht lesbar)' } elseif ($roleMap.ContainsKey("$($i.__Id)")) { (($roleMap["$($i.__Id)"] | Sort-Object) -join ', ') } else { '(Gruppe/PIM)' }
            $i | Add-Member -NotePropertyName Rollen -NotePropertyValue $rl -Force
        }
        $n = 0
        foreach ($i in $items) {
            $last = ''; $act = ''
            if ($n -lt 60 -and "$($i.__Id)") {
                try {
                    $u = Invoke-HUSecFetch -TenantKey $TenantKey -Settings $Settings -Endpoint "/users/$($i.__Id)?`$select=signInActivity,accountEnabled"
                    $act = if ($u.PSObject.Properties['accountEnabled'] -and $null -ne $u.accountEnabled) { if ($u.accountEnabled) { 'Ja' } else { 'Nein' } } else { '' }
                    $s = $u.signInActivity
                    $v = if ($s -and $s.PSObject.Properties['lastSuccessfulSignInDateTime'] -and $s.lastSuccessfulSignInDateTime) { $s.lastSuccessfulSignInDateTime } elseif ($s) { $s.lastSignInDateTime } else { $null }
                    $last = if ($v) { ([datetime]$v).ToString('yyyy-MM-dd') } else { 'nie' }
                } catch { $last = '(nicht lesbar)' }
            }
            $i | Add-Member -NotePropertyName Aktiv -NotePropertyValue $act -Force
            $i | Add-Member -NotePropertyName LetzteAnmeldung -NotePropertyValue $last -Force
            $n++
        }
    }
    # Namen der ausgenommenen Benutzer/Gruppen (nur Anzeige, nicht gespeichert; je Objekt eine Abfrage, hoechstens 40)
    if (@($items | Where-Object { $_.PSObject.Properties['__ExU'] }).Count) {
        # Namen der Ausnahmen gesammelt aufloesen (je 15 IDs ein Abruf, Review 037 B16); nicht gefunden = geloescht oder nicht lesbar
        $g = [guid]::Empty
        $uIds = @($items | ForEach-Object { @($_.__ExU) } | Where-Object { [guid]::TryParse("$_", [ref]$g) } | ForEach-Object { "$_".ToLowerInvariant() } | Sort-Object -Unique)
        $gIds = @($items | ForEach-Object { @($_.__ExG) } | Where-Object { [guid]::TryParse("$_", [ref]$g) } | ForEach-Object { "$_".ToLowerInvariant() } | Sort-Object -Unique)
        $names = @{}; $failed = $false
        foreach ($set in @(@{ Ids = $uIds; Ep = '/users'; Sel = 'id,userPrincipalName'; Fmt = { param($o) "$($o.userPrincipalName)" } }, @{ Ids = $gIds; Ep = '/groups'; Sel = 'id,displayName'; Fmt = { param($o) "Gruppe $($o.displayName)" } })) {
            $ids = @($set.Ids | Select-Object -First 500)
            for ($i = 0; $i -lt $ids.Count; $i += 15) {
                $chunk = @($ids[$i..([math]::Min($i + 14, $ids.Count - 1))])
                $f = ($chunk | ForEach-Object { "'$_'" }) -join ','
                try { foreach ($o in @(Invoke-HUSecFetch -TenantKey $TenantKey -Settings $Settings -Endpoint "$($set.Ep)?`$filter=id%20in%20($f)&`$select=$($set.Sel)" -All)) { $names["$($o.id)".ToLowerInvariant()] = (& $set.Fmt $o) } }
                catch { $failed = $true }
            }
        }
        $miss = if ($failed) { '(nicht lesbar)' } else { '(geloescht oder nicht gefunden)' }
        foreach ($it in $items) {
            $n = @(@($it.__ExU) + @($it.__ExG) | Where-Object { $_ } | ForEach-Object { $k = "$_".ToLowerInvariant(); if ($names.ContainsKey($k)) { $names[$k] } else { $miss } })
            $it | Add-Member -NotePropertyName Ausnahmen -NotePropertyValue $(if ($n.Count) { ($n -join ', ') } else { '-' }) -Force
        }
    }
    $sortKey = if ($rule.PSObject.Properties['ItemsSort']) { "$($rule.ItemsSort)" } else { 'Anmeldename' }
    $desc = [bool]($rule.PSObject.Properties['ItemsDesc'] -and $rule.ItemsDesc)
    $drop = @('__Id', '__ExU', '__ExG'); if (-not $KeepDetail) { $drop += '__Detail' }
    return @($items | Sort-Object $sortKey -Descending:$desc | Select-Object -Property * -ExcludeProperty $drop)
}

# ============================================================================
# Matrix (Regeln x Tenants)
# ============================================================================
$script:HUSecSevRank = @{ 'Kritisch' = 0; 'Hoch' = 1; 'Mittel' = 2; 'Niedrig' = 3 }

function Get-HUSecMatrix {
    # -MarkNotRun: Regeln ohne Ergebnis bekommen eine Zelle mit eigenem Status NichtGeprueft (Teil-Lauf), sonst bleibt die Zelle leer.
    # Die Platzhalter zaehlen weder als Abweichung noch fuer "Nur Unterschiede"; sie stehen nie in den Ergebnissen (Soll, Verlauf, Ausnahmen).
    param([object[]]$Results = @(), [string[]]$Keys = @(), [switch]$MarkNotRun)
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($r in (Get-HUSecRules)) {
        $cells = @{}
        foreach ($k in $Keys) {
            $cells[$k] = @($Results | Where-Object { $_.RuleId -eq $r.Id -and $_.Tenant -eq $k }) | Select-Object -First 1
            if ($MarkNotRun -and -not $cells[$k]) { $cells[$k] = New-HUSecNotRunCell -Rule $r -Tenant $k }
        }
        $got = @($Keys | Where-Object { $cells[$_] -and "$($cells[$_].Status)" -ne 'NichtGeprueft' })
        $sig = @($got | ForEach-Object { "$($cells[$_].Status)/$($cells[$_].Reason)" } | Sort-Object -Unique)
        $dev = [bool](@($got | Where-Object { $cells[$_].Status -in 'Abweichung', 'Fehler' }).Count)
        $rows.Add([pscustomobject]@{ RuleId = $r.Id; Area = $r.Area; Title = $r.Title; Sev = $r.Sev; Cells = $cells; Dev = $dev; Diff = ($sig.Count -gt 1) })
    }
    return @($rows | Sort-Object @{ Expression = { $script:HUSecSevRank["$($_.Sev)"] } }, RuleId)
}

# "x von y geprueft" je Tenant (Abweichung/OK/Ausnahme zaehlen als geprueft; Handpruefungen zaehlen nicht mit)
function Get-HUSecCoverage {
    param([object[]]$Results = @(), [Parameter(Mandatory)][string]$Key)
    $hand = @(Get-HUSecManualIds)
    $mine = @($Results | Where-Object { $_.Tenant -eq $Key -and $_.RuleId -ne '-' -and $hand -notcontains "$($_.RuleId)" })
    $ok = @($mine | Where-Object { $_.Status -in 'OK', 'Abweichung', 'Ausnahme' }).Count
    return [pscustomobject]@{ Checked = $ok; Total = $mine.Count }
}

# Ampel je Tenant: Rot = ab 10 nicht erfuellte Regeln (Abweichung oder Fehler), Gelb = 1 bis 9 oder keine, aber mindestens eine Regel
# wegen Recht oder Technik nicht sicher geprueft (NotCheckableTech, IncompleteOk), Gruen = keine, Grau = nichts geprueft
function Get-HUSecLight {
    # -Partial (Teil-Lauf): Regeln ohne Ergebnis in dieser Sitzung (-Ids begrenzt sie auf diese Regeln, sonst alle) sind "nicht geprueft" (NotRun).
    # Solange welche fehlen, ist die Ampel nie gruen: aus Gruen wird Gelb; ist gar nichts geprueft, bleibt es Grau. Rot und Gelb aus echten Befunden
    # bleiben. Ohne den Schalter (vollstaendiger Lauf, Fernbedienung) unveraendert.
    param([object[]]$Results = @(), [Parameter(Mandatory)][string]$Key, [switch]$Partial, [string[]]$Ids = $null)
    $sevOf = @{}; foreach ($r in (Get-HUSecRules)) { $sevOf[$r.Id] = "$($r.Sev)" }
    $hand = @(Get-HUSecManualIds)
    $mine = @($Results | Where-Object { $_.Tenant -eq $Key -and $_.RuleId -ne '-' -and $hand -notcontains "$($_.RuleId)" })
    $checked = @($mine | Where-Object { $_.Status -in 'OK', 'Abweichung', 'Ausnahme' })
    $ok = @($checked | Where-Object { $_.Status -in 'OK', 'Ausnahme' }).Count
    $dev = @($mine | Where-Object { $_.Status -in 'Abweichung', 'Fehler' })
    $by = @{ Kritisch = 0; Hoch = 0; Mittel = 0; Niedrig = 0 }
    foreach ($d in $dev) { $sv = "$($sevOf[$d.RuleId])"; if ($by.ContainsKey($sv)) { $by[$sv]++ } }
    $unchecked = @($mine | Where-Object { $_.Status -eq 'NichtPruefbar' }).Count
    # Nicht sicher geprueft: nicht pruefbar wegen Recht oder Technik, oder erfuellt, aber nicht vollstaendig gelesen (Complete = false).
    # Das macht die Ampel gelb statt gruen. Lizenz, "nicht anwendbar" und Handpruefung (Manuell) zaehlen nicht, damit Gruen erreichbar bleibt.
    $techNp = @($mine | Where-Object { $_.Status -eq 'NichtPruefbar' -and "$($_.Reason)" -in 'Recht', 'Technisch' }).Count
    $partOk = @($checked | Where-Object { $_.Status -in 'OK', 'Ausnahme' -and $_.PSObject.Properties['Complete'] -and $_.Complete -eq $false }).Count
    $color = if (-not $mine.Count -or (-not $checked.Count -and -not $dev.Count)) { 'Grau' }
    elseif ($dev.Count -ge 10) { 'Rot' } elseif ($dev.Count -gt 0) { 'Gelb' } elseif ($techNp -gt 0 -or $partOk -gt 0) { 'Gelb' } else { 'Gruen' }
    $notRun = 0
    if ($Partial) {
        $nrArgs = @{ Results = $Results; Key = $Key }
        if ($null -ne $Ids) { $nrArgs['Ids'] = $Ids }
        $notRun = @(Get-HUSecNotRunIds @nrArgs).Count
        if ($color -eq 'Gruen' -and $notRun -gt 0) { $color = 'Gelb' }
    }
    return [pscustomobject]@{ Color = $color; Ok = $ok; Checked = $checked.Count; Deviations = $dev.Count; BySev = $by; NotCheckable = $unchecked; NotRun = $notRun; NotCheckableTech = $techNp; IncompleteOk = $partOk }
}

# Grundschutz der Ansicht "Einfach": Sollwert Katalog.basic (Ebene alle Tenants), sonst Standard; unbekannte Nummern fallen weg
function Get-HUSecBasicIds {
    $known = @{}; foreach ($r in (Get-HUSecRules)) { $known["$($r.Id)"] = $true }
    $ids = @($script:HUSecDefaults['Katalog'].basic)
    try {
        $v = (Get-HUSecBaseline -TenantKey '' -Rules (Get-HUSecRules)).Values['Katalog'].basic
        if ($null -ne $v -and @($v).Count) { $ids = @($v) }
    } catch { }
    return @(@($ids) | ForEach-Object { "$_".Trim().ToUpperInvariant() } | Where-Object { $_ -and $known.ContainsKey($_) } | Select-Object -Unique)
}

# Fortschritt je Tenant fuer "Einfach": gleiche Zaehlung wie Get-HUSecLight, nur ueber die Grundschutz-Regeln.
# Farbe: Rot = eine kritische Regel offen, Gelb = sonst etwas offen, eine kritische Regel nicht pruefbar oder eine Regel wegen Recht/Technik nicht sicher geprueft, Gruen = alles Gepruefte erfuellt, Grau = nichts geprueft.
# Total = gepruefte + nicht pruefbare + Fehler (abgeschaltete und Handpruefungen zaehlen nicht).
function Get-HUSecBasicLight {
    # -Partial (Teil-Lauf): Grundschutz-Regeln ohne Ergebnis in dieser Sitzung zaehlen wie "nicht pruefbar": nie erfuellt, in Total enthalten,
    # eine kritische davon macht den Balken gelb (NotRun, CriticalNotRun). Ohne den Schalter unveraendert.
    param([object[]]$Results = @(), [Parameter(Mandatory)][string]$Key, [string[]]$Ids = @(), [switch]$Partial)
    $set = if ($Ids.Count) { $Ids } else { @(Get-HUSecBasicIds) }
    $l = Get-HUSecLight -Results @($Results | Where-Object { $set -contains "$($_.RuleId)" }) -Key $Key
    $errors = $l.Deviations - ($l.Checked - $l.Ok); if ($errors -lt 0) { $errors = 0 }
    # Nicht pruefbare kritische Regel: nie gruen, sonst saehe ein Tenant ohne Pruefung von MFA oder Notfallkonten gut aus (Pruefung 2.6.17)
    $crit = @{}; foreach ($r in (Get-HUSecRules)) { if ("$($r.Sev)" -eq 'Kritisch') { $crit["$($r.Id)"] = $true } }
    $critUnchecked = @($Results | Where-Object { $_.Tenant -eq $Key -and $set -contains "$($_.RuleId)" -and $_.Status -eq 'NichtPruefbar' -and $crit.ContainsKey("$($_.RuleId)") }).Count
    $notRun = @(); if ($Partial) { $notRun = @(Get-HUSecNotRunIds -Results $Results -Key $Key -Ids $set) }
    $critNotRun = @($notRun | Where-Object { $crit.ContainsKey("$_") }).Count
    # wie Get-HUSecLight: wegen Recht oder Technik nicht sicher geprueft (auch unvollstaendig gelesenes OK) = nie gruen
    $color = if ($l.Color -eq 'Grau') { 'Grau' } elseif ($l.BySev.Kritisch -gt 0) { 'Rot' } elseif ($l.Deviations -gt 0 -or $critUnchecked -gt 0 -or $critNotRun -gt 0 -or $l.NotCheckableTech -gt 0 -or $l.IncompleteOk -gt 0) { 'Gelb' } else { 'Gruen' }
    return [pscustomobject]@{ Color = $color; Ok = $l.Ok; Checked = $l.Checked; Deviations = $l.Deviations; BySev = $l.BySev; NotCheckable = $l.NotCheckable; Total = ($l.Checked + $l.NotCheckable + $errors + $notRun.Count); CriticalNotCheckable = $critUnchecked; NotRun = $notRun.Count; CriticalNotRun = $critNotRun; NotCheckableTech = $l.NotCheckableTech; IncompleteOk = $l.IncompleteOk }
}

# ============================================================================
# Pruefumfang (Auswahl in Analyse > Sicherheit) und Teil-Laeufe
# Alles hier ist reine Logik ohne Fenster: Umfang aufloesen, Ergebnisse zusammenfuehren, "nicht geprueft", Sperre von "Soll speichern".
# Die taegliche Teams-Pruefung (HU.TeamsJobs) prueft alles, solange an der Meldung keine Regeln gewaehlt sind (Resolve-HUSecRuleSelection), die Fernbedienung nach ihrer eigenen Auswahl am Handy (-RuleIds, wenn weniger gewaehlt ist); beide unabhaengig vom Umfang der Oberflaeche.
# ============================================================================
# Ein weiterer Umfang ist EINE Zeile: Id, Text, Tip (Tooltip) und entweder Include (nur diese Regeln) oder Exclude (alle ausser diesen).
# Beides leer = keine Einschraenkung. Die Regelnummern muessen im Katalog stehen (Test in HU.SecScope.Tests.ps1).
$script:HUSecScopes = @(
    @{ Id = 'all'; Text = 'Alles'; Tip = "Alle Regeln pr$([char]0xFC)fen. Dauert am l$([char]0xE4)ngsten, weil K07 (riskante Anmeldungen) das Anmeldeprotokoll liest."; Include = @(); Exclude = @() }
    @{ Id = 'noRisk'; Text = 'Ohne riskante Anmeldungen'; Tip = "Alle Regeln au$([char]0xDF)er K07 (riskante Anmeldungen aus dem Anmeldeprotokoll): deutlich schneller. K07 zeigt danach den $([char]0xE4)lteren Stand dieser Sitzung oder `"nicht gepr$([char]0xFC)ft`"."; Include = @(); Exclude = @('K07') }
    @{ Id = 'onlyRisk'; Text = 'Nur riskante Anmeldungen'; Tip = "Nur K07 (riskante Anmeldungen aus dem Anmeldeprotokoll) pr$([char]0xFC)fen. Alle anderen Regeln behalten den $([char]0xE4)lteren Stand dieser Sitzung oder zeigen `"nicht gepr$([char]0xFC)ft`"."; Include = @('K07'); Exclude = @() }
)

# Liste fuer die Oberflaeche: Id, Text, Tip, Full ($true = keine Einschraenkung, vollstaendiger Lauf)
function Get-HUSecScopes {
    return @($script:HUSecScopes | ForEach-Object {
            [pscustomobject]@{ Id = "$($_.Id)"; Text = "$($_.Text)"; Tip = "$($_.Tip)"; Full = (-not @($_.Include).Count -and -not @($_.Exclude).Count) }
        })
}

# Regelnummern eines Umfangs fuer Invoke-HUSecCatalog -RuleIds. Leer ($null) = keine Einschraenkung (alle Regeln).
# Unbekannte oder leere Kennung = all. Include wird nie gefiltert: eine falsche Nummer macht den Umfang nicht still zu "alles".
function Resolve-HUSecScope {
    [CmdletBinding()]
    param([string]$Id = 'all')
    $s = @($script:HUSecScopes | Where-Object { "$($_.Id)" -eq "$Id" })[0]
    # Keine Einschraenkung: nichts ausgeben (auch kein $null), damit @(Resolve-HUSecScope ...) leer ist
    if (-not $s) { return }
    $inc = @($s.Include | Where-Object { $_ }); $exc = @($s.Exclude | Where-Object { $_ })
    if ($inc.Count) { return [string[]]$inc }
    if ($exc.Count) { return [string[]]@(Get-HUSecRules | ForEach-Object { "$($_.Id)" } | Where-Object { $exc -notcontains $_ }) }
}

# Plan eines Laufs: Id (unbekannt = all), Text, RuleIds (leer bei Full), Full, SaveHistory (nur nach vollstaendigem Lauf ein Eintrag im Verlauf)
function Get-HUSecRunPlan {
    [CmdletBinding()]
    param([string]$ScopeId = 'all')
    $list = @(Get-HUSecScopes)
    $s = @($list | Where-Object { $_.Id -eq "$ScopeId" })[0]
    if (-not $s) { $s = @($list | Where-Object { $_.Id -eq 'all' })[0] }
    $ids = @(Resolve-HUSecScope -Id $s.Id)
    $full = ($ids.Count -eq 0)
    return [pscustomobject]@{ Id = $s.Id; Text = $s.Text; RuleIds = [string[]]$ids; Full = $full; SaveHistory = $full }
}

# Regelauswahl fuer Aufrufer ohne Oberflaeche (Teams-Meldungen, spaeter Fernbedienung oder Zusatzmodule): EINE Stelle, die
# einen gespeicherten Wert in Regelnummern aufloest. Wert = Liste oder Text mit Komma, Strichpunkt oder Leerzeichen.
# Erlaubt sind Regelnummern (K07) und Kennungen eines Umfangs (onlyRisk, noRisk, all) - ein neuer Umfang gilt damit sofort auch hier.
# Rueckgabe:
#   Set     $false = nichts gewaehlt (Feld fehlt oder leer): keine Einschraenkung, wie bisher
#   Full    $true  = es wird alles geprueft (nichts gewaehlt oder Umfang "all")
#   Ids     Regelnummern in der Schreibweise des Katalogs (leer bei Full)
#   Tokens  die gueltigen Eintraege, so wie sie gespeichert werden (Umfang bleibt Umfang und folgt spaeteren Aenderungen)
#   Explicit die einzeln mit Nummer genannten Regeln (ohne die, die nur ueber einen Umfang hereinkommen). Wer eine Regel einzeln
#           bestellt, bekommt gesagt, wenn sie nicht geprueft oder verglichen werden konnte; ein Umfang verhaelt sich wie "alles".
#   Unknown Eintraege, die weder Regel noch Umfang sind (z. B. eine spaeter entfernte Regel)
#   Valid   $false = etwas gewaehlt, aber nichts Gueltiges uebrig. Aufrufer brechen dann ab und pruefen NICHT still alles.
# Angenommen werden nur Text und Listen von Text (eine Ebene). Jeder andere Typ (Objekt, Tabelle - z. B. aus einer von Hand
# bearbeiteten Datei) gilt als gesetzt und unbekannt: "$_" auf einem Objekt ist unter Windows PowerShell 5.1 leer, die Auswahl
# wuerde sonst still zu "alles". Zahlen und Wahrheitswerte werden zu Text und sind damit unbekannte Eintraege.
function Resolve-HUSecRuleSelection {
    [CmdletBinding()]
    param($Value = $null)
    $raw = New-Object System.Collections.Generic.List[string]
    $bad = New-Object System.Collections.Generic.List[string]
    foreach ($e in @($Value)) {
        foreach ($x in $(if ($e -is [array]) { $e } else { , $e })) {
            if ($null -eq $x) { continue }
            if ($x -is [string] -or $x -is [System.ValueType]) { foreach ($p in ("$x" -split '[,;\s]+')) { if ("$p".Trim()) { $raw.Add("$p".Trim()) } } }
            else { $n = "($($x.GetType().Name))"; if (-not $bad.Contains($n)) { $bad.Add($n) } }
        }
    }
    $res = [pscustomobject]@{ Set = [bool]($raw.Count + $bad.Count); Full = $true; Ids = [string[]]@(); Tokens = [string[]]@(); Explicit = [string[]]@(); Unknown = [string[]]@(); Valid = $true; Text = '' }
    if (-not $res.Set) { return $res }
    $ruleIds = @(Get-HUSecRules | ForEach-Object { "$($_.Id)" })
    $scopes = @(Get-HUSecScopes)
    $ids = New-Object System.Collections.Generic.List[string]
    $tok = New-Object System.Collections.Generic.List[string]
    $unk = New-Object System.Collections.Generic.List[string]
    $exp = New-Object System.Collections.Generic.List[string]
    $full = $false
    foreach ($t in $raw) {
        $rid = @($ruleIds | Where-Object { $_ -eq $t })[0]   # -eq: Gross-/Kleinschreibung egal, Ergebnis in Katalog-Schreibweise
        if ($rid) { if (-not $ids.Contains($rid)) { $ids.Add($rid) }; if (-not $tok.Contains($rid)) { $tok.Add($rid) }; if (-not $exp.Contains($rid)) { $exp.Add($rid) }; continue }
        $sc = @($scopes | Where-Object { $_.Id -eq $t })[0]
        if ($sc) {
            if (-not $tok.Contains("$($sc.Id)")) { $tok.Add("$($sc.Id)") }
            if ($sc.Full) { $full = $true } else { foreach ($x in @(Resolve-HUSecScope -Id $sc.Id)) { if (-not $ids.Contains("$x")) { $ids.Add("$x") } } }
            continue
        }
        if (-not @($unk | Where-Object { $_ -eq $t }).Count) { $unk.Add($t) }   # -eq: x99 und X99 nur einmal nennen
    }
    foreach ($n in $bad) { $unk.Add($n) }
    $res.Tokens = [string[]]$tok.ToArray()
    $res.Unknown = [string[]]$unk.ToArray()
    $res.Explicit = [string[]]@($ruleIds | Where-Object { $exp.Contains($_) })
    $res.Full = $full
    # Reihenfolge wie im Katalog, damit Karten und Protokoll immer gleich aussehen
    if (-not $full) { $res.Ids = [string[]]@($ruleIds | Where-Object { $ids.Contains($_) }) }
    $res.Valid = ($full -or $res.Ids.Count -gt 0)
    $res.Text = if ($full) { 'alle Regeln' } else { $res.Ids -join ', ' }
    return $res
}

function Get-HUSecNotRunText { return "nicht gepr$([char]0xFC)ft" }

# Ergebnisse eines Tenants zusammenfuehren. Vollstaendiger Lauf (RuleIds leer): nur die neuen Zeilen, wie bisher. Teil-Lauf: die bisherigen
# Zeilen bleiben, nur die neu geprueften Regeln werden ersetzt (auch die Sollwert-Fehlerzeilen "-"). Kam diesmal nichts zurueck (Lauf
# fehlgeschlagen), bleibt der bisherige Stand unveraendert. Neue Zeilen tragen RunAt = Beginn des Laufs (fuer "Stand" und Tooltip).
function Merge-HUSecTenantRows {
    [CmdletBinding()]
    param([object[]]$Previous = @(), [object[]]$New = @(), [string[]]$RuleIds = @(), [datetime]$Stamp = (Get-Date))
    $fresh = @($New | Where-Object { $_ } | ForEach-Object { $_ | Add-Member -NotePropertyName RunAt -NotePropertyValue $Stamp -Force -PassThru })
    if (-not $RuleIds.Count) { return $fresh }
    $old = @($Previous | Where-Object { $_ })
    if (-not $fresh.Count) { return $old }
    $keep = @($old | Where-Object { "$($_.RuleId)" -ne '-' -and $RuleIds -notcontains "$($_.RuleId)" })
    return @($keep + $fresh)
}

# Mehrere Tenants: Ergebnis ist nur fuer $Keys vorhanden (abgewaehlte Tenants fallen weg). $Previous und $New: Tenant-Schluessel -> Zeilen.
# Ohne $New (Start eines Laufs): vollstaendiger Lauf = leer, Teil-Lauf = bisheriger Stand der angehakten Tenants.
# Neue Tenants ohne bisherigen Stand haben nur den Teil-Lauf.
function Merge-HUSecRunData {
    [CmdletBinding()]
    param([hashtable]$Previous = @{}, [string[]]$Keys = @(), [hashtable]$New = @{}, [string[]]$RuleIds = @(), [datetime]$Stamp = (Get-Date))
    $out = @{}
    foreach ($k in $Keys) {
        $prev = if ($Previous.ContainsKey($k)) { @($Previous[$k]) } else { $null }
        if ($New.ContainsKey($k)) { $out[$k] = @(Merge-HUSecTenantRows -Previous @($prev) -New @($New[$k]) -RuleIds $RuleIds -Stamp $Stamp) }
        elseif ($RuleIds.Count -and $null -ne $prev) { $out[$k] = $prev }
    }
    return $out
}

# Alle Zeilen der angegebenen Tenants als flache Liste (Ergebnisse der Sitzung)
function Get-HUSecResultList {
    [CmdletBinding()]
    param([hashtable]$Data = @{}, [string[]]$Keys = @())
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($k in $Keys) { if ($Data.ContainsKey($k)) { foreach ($r in @($Data[$k])) { if ($r) { $all.Add($r) } } } }
    return $all.ToArray()
}

# Regeln ohne Ergebnis fuer einen Tenant (Handpruefungen zaehlen nicht, wie in Get-HUSecLight). -Ids begrenzt auf diese Regeln.
function Get-HUSecNotRunIds {
    [CmdletBinding()]
    param([object[]]$Results = @(), [Parameter(Mandatory)][string]$Key, [string[]]$Ids = $null)
    $hand = @(Get-HUSecManualIds)
    $have = @{}
    foreach ($r in @($Results)) { if ($r -and "$($r.Tenant)" -eq $Key) { $have["$($r.RuleId)"] = $true } }
    $set = if ($null -ne $Ids) { @($Ids) } else { @(Get-HUSecRules | ForEach-Object { "$($_.Id)" }) }
    return @($set | Where-Object { $_ -and -not $have.ContainsKey("$_") -and $hand -notcontains "$_" })
}

# Platzhalter-Zelle der Matrix fuer eine Regel, die in dieser Sitzung nicht geprueft wurde (eigener Status, nie gruen, nie erfuellt)
function New-HUSecNotRunCell($Rule, [string]$Tenant) {
    [pscustomobject]@{
        RuleId = "$($Rule.Id)"; Area = "$($Rule.Area)"; Title = "$($Rule.Title)"; Sev = "$($Rule.Sev)"; Tenant = $Tenant
        Status = 'NichtGeprueft'; Reason = ''; Count = $null; Detail = "in dieser Sitzung $(Get-HUSecNotRunText)"; Complete = $true; ExceptionId = ''
    }
}

# Stand einer Zelle bei gemischtem Lauf: '' = frisch (aus dem letzten Lauf), sonst "nicht geprueft" oder "Stand von HH:mm (aelterer Lauf)"
function Get-HUSecCellStand {
    [CmdletBinding()]
    param($Cell, $LastStamp = $null)
    if (-not $Cell) { return '' }
    if ("$($Cell.Status)" -eq 'NichtGeprueft') { return (Get-HUSecNotRunText) }
    if (-not $Cell.PSObject.Properties['RunAt'] -or -not $Cell.RunAt -or -not $LastStamp) { return '' }
    $at = [datetime]$Cell.RunAt; $last = [datetime]$LastStamp
    if ($at -ge $last) { return '' }
    $fmt = if ($at.Date -eq $last.Date) { 'HH:mm' } else { 'dd.MM. HH:mm' }
    return "Stand von $($at.ToString($fmt)) ($([char]0xE4)lterer Lauf)"
}

# Ergebnisse des letzten Laufs (RunAt nicht aelter als der Beginn des Laufs). Fuer "wirkungslos" bei Ausnahmen: nur das letzte Pruefen zaehlt,
# ein aelterer Stand (auch "nicht pruefbar") darf eine Ausnahme nicht als wirkungslos zeigen.
function Get-HUSecLastRunResults {
    [CmdletBinding()]
    param([object[]]$Results = @(), $Stamp = $null)
    if (-not $Stamp) { return @($Results) }
    $s = [datetime]$Stamp
    return @($Results | Where-Object { $_ -and (-not $_.PSObject.Properties['RunAt'] -or -not $_.RunAt -or [datetime]$_.RunAt -ge $s) })
}

# Sperre von "Soll speichern": Text mit dem Grund oder '' (frei). Gesperrt, solange der Stand nicht aus einem vollstaendigen Lauf stammt.
function Get-HUSecRefLock {
    [CmdletBinding()]
    param([bool]$Ran = $false, [bool]$Full = $true, [string]$ScopeText = '')
    if (-not $Ran -or $Full) { return '' }
    return "Gesperrt: Der Stand der Matrix stammt nicht aus einem vollst$([char]0xE4)ndigen Lauf (zuletzt gepr$([char]0xFC)ft: $ScopeText). Ein Soll mit L$([char]0xFC)cken w$([char]0xFC)rde ausgelassene Regeln als unver$([char]0xE4)ndert festschreiben. Zum Freischalten einmal mit dem Umfang `"Alles`" pr$([char]0xFC)fen."
}

# Hinweiszeile zum letzten Umfang ('' bei vollstaendigem Lauf, dort bleibt alles wie bisher)
function Get-HUSecRunNote {
    [CmdletBinding()]
    param([bool]$Full = $true, [string]$ScopeText = '', $Stamp = $null)
    if ($Full) { return '' }
    $at = if ($Stamp) { " ($(([datetime]$Stamp).ToString('HH:mm')))" } else { '' }
    return "Umfang der letzten Pr$([char]0xFC)fung: $ScopeText$at. Ausgelassene Regeln zeigen den $([char]0xE4)lteren Stand dieser Sitzung (kursiv, Tooltip mit Uhrzeit) oder `"$(Get-HUSecNotRunText)`"; Verlauf und Soll gibt es nur nach einem vollst$([char]0xE4)ndigen Lauf. "
}

# Gesamtliste "Aenderungen (30 Tage)" eines Tenants: alle heiklen Eintraege mit Tenant-Spalte. Nur Anzeige, nie speichern oder protokollieren (Namen).
function Get-HUSecChanges {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TenantKey, [Parameter(Mandatory)]$Settings, $Context = $null)
    $ctx = if ($Context) { $Context } else { New-HUSecContext -TenantKey $TenantKey -Settings $Settings }
    $f = Get-HUSecFact -Ctx $ctx -Key 'audits'
    if (-not $f.Ok) { throw "Ueberwachungsprotokoll nicht lesbar ($($f.Reason)): $($f.Detail)" }
    $out = @(Get-HUSecAuditRows $f.Data -WithDetail | ForEach-Object { [pscustomobject]@{ Zeit = $_.Zeit; Tenant = $TenantKey; Art = $_.Art; Ereignis = $_.Ereignis; Ziel = $_.Ziel; Von = $_.Von; Ergebnis = $_.Ergebnis; __Detail = $_.__Detail } })
    # Aufnahmen in Gruppen mit Admin-Rolle nicht lesbar: als Hinweiszeile zeigen, damit die Luecke in der Liste auffaellt
    if ($f.Data.PSObject.Properties['RoleGroupError'] -and "$($f.Data.RoleGroupError)") {
        $out += [pscustomobject]@{ Zeit = ''; Tenant = $TenantKey; Art = 'Hinweis'; Ereignis = "Aufnahmen in Gruppen mit Admin-Rolle nicht lesbar ($($f.Data.RoleGroupError)), Liste unvollstaendig"; Ziel = ''; Von = ''; Ergebnis = ''; __Detail = @() }
    }
    return $out
}

# ============================================================================
# Verlauf (nur Status und Zahlen)
# ============================================================================
function Save-HUSecSnapshot {
    param([Parameter(Mandatory)][object[]]$Results, [int]$KeepMonths = 24, [datetime]$Now = (Get-Date))
    $dir = Join-Path (Get-HUSecPath) 'verlauf'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $rows = @($Results | Sort-Object Tenant, RuleId | ForEach-Object {
            [pscustomobject]@{ ruleId = $_.RuleId; tenant = $_.Tenant; status = $_.Status; reason = $_.Reason; count = $_.Count; exceptionId = $_.ExceptionId }
        })
    $snap = [pscustomobject]@{ version = 1; time = $Now.ToUniversalTime().ToString('o'); rows = $rows }
    $f = Join-Path $dir ("{0}.json" -f $Now.ToUniversalTime().ToString('yyyyMMdd-HHmmss'))
    Write-HUSecJson $f $snap
    $limit = $Now.AddMonths(-$KeepMonths)
    foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -ErrorAction SilentlyContinue)) {
        if ($old.LastWriteTime -lt $limit) { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue }
    }
    return $f
}

# ============================================================================
# Soll-Stand (gespeicherter Stand, gegen den der taegliche Lauf vergleicht - nur Status und Zahlen)
# ============================================================================
function Save-HUSecReference {
    param([Parameter(Mandatory)][object[]]$Results, [datetime]$Now = (Get-Date))
    # latest (nur Regeln mit gleitendem Zeitraum): neuestes Ereignis zum Zeitpunkt des Pruefens - der Soll-Zeitpunkt ist der Klick auf
    # "Soll speichern", ein Ereignis dazwischen wuerde sonst nie gemeldet. Zusaetzliches Feld, alte Soll-Dateien bleiben gueltig.
    $rows = @($Results | Where-Object { $_.RuleId -and $_.RuleId -ne '-' } | Sort-Object Tenant, RuleId | ForEach-Object {
            $row = [pscustomobject]@{ ruleId = $_.RuleId; tenant = $_.Tenant; status = $_.Status; reason = $_.Reason; count = $_.Count }
            if ($_.PSObject.Properties['Latest']) { $row | Add-Member -NotePropertyName latest -NotePropertyValue "$($_.Latest)" }
            $row
        })
    # Review 038 B7: ist der neue Stand schlechter als der bisherige Soll, wird das vermerkt (Hinweis beim Speichern und einmal in Teams)
    $old = $null; try { $old = Get-HUSecReference } catch { }
    $worse = 0
    if ($old) { $worse = @((Compare-HUSecReference -Results $Results -Reference $old).Changes | Where-Object { $_.Worse }).Count }
    $snap = [pscustomobject]@{ version = 1; time = $Now.ToUniversalTime().ToString('o'); rows = $rows; worse = $worse; prevTime = $(if ($old) { "$($old.time)" } else { '' }); worseShown = $false }
    $f = Join-Path (Get-HUSecPath) 'soll.json'
    Write-HUSecJson $f $snap
    Remove-Item -LiteralPath (Join-Path (Get-HUSecPath) 'soll-verloren.json') -Force -ErrorAction SilentlyContinue   # neuer Soll-Stand: Zaehler neu
    return $f
}

# Vorschau vor dem Speichern: wie viele Regeln waeren im neuen Soll schlechter als im bisherigen (Liste der Aenderungen)
function Get-HUSecReferenceWorse {
    param([Parameter(Mandatory)][object[]]$Results)
    $old = $null; try { $old = Get-HUSecReference } catch { }
    if (-not $old) { return @() }
    return @((Compare-HUSecReference -Results $Results -Reference $old).Changes | Where-Object { $_.Worse })
}

# Hinweis "Soll schlechter" wurde in Teams gemeldet
function Set-HUSecReferenceWorseShown {
    $f = Join-Path (Get-HUSecPath) 'soll.json'
    $j = $null; try { $j = Read-HUSecJson $f } catch { }
    if (-not $j) { return }
    $j | Add-Member -NotePropertyName worseShown -NotePropertyValue $true -Force
    Write-HUSecJson $f $j
}

function Get-HUSecReference {
    # $null = kein Soll-Stand gespeichert
    $j = $null
    try { $j = Read-HUSecJson (Join-Path (Get-HUSecPath) 'soll.json') } catch { return $null }
    if (-not $j -or -not $j.rows) { return $null }
    return $j
}

# Vergleich Ist gegen Soll. Nur Regeln, die in beiden Staenden pruefbar sind (OK/Abweichung/Ausnahme), zaehlen als Aenderung;
# NichtPruefbar/Fehler/Info sind keine Aenderung (sonst Meldungen bei jedem Abruffehler). Gezaehlt werden nur Regeln, die im Soll pruefbar waren und jetzt nicht (Unchecked); dauerhaft nicht pruefbare zaehlen nicht.
# ============================================================================
# Behebung je Regel ("So behebst du es"): nur die mitgelieferte Docs/Behebung.json. Sie kommt mit dem Release und ist
# damit ueber Pruefsummen und Signatur des Updates abgesichert (Review 040 B1: kein Nachladen aus main, weil die Schritte
# PowerShell-Befehle enthalten). Trotzdem streng geprueft: nur Text, Learn-Links nur auf Doku-Bereiche von
# learn.microsoft.com, Portal nur als fester Schluessel. Ungueltige Eintraege fallen weg.
# ============================================================================
$script:HUSecFixPortals = [ordered]@{
    entra    = @{ Name = 'Entra admin center'; Url = 'https://entra.microsoft.com' }
    intune   = @{ Name = 'Intune admin center'; Url = 'https://intune.microsoft.com' }
    defender = @{ Name = 'Microsoft Defender portal'; Url = 'https://security.microsoft.com' }
    m365     = @{ Name = 'Microsoft 365 admin center'; Url = 'https://admin.cloud.microsoft' }
    teams    = @{ Name = 'Teams admin center'; Url = 'https://admin.teams.microsoft.com' }
    purview  = @{ Name = 'Microsoft Purview portal'; Url = 'https://purview.microsoft.com' }
}
$script:HUSecFixData = $null
$script:HUSecFixMaxAgeDays = 180

# Learn-Links nur auf Doku-Bereiche (keine Foren/Q&A wie /answers/), immer mit Sprachteil (Review 040 B3)
$script:HUSecFixLearnRx = '^https://learn\.microsoft\.com/[a-z]{2}-[a-z]{2}/(entra|intune|microsoft-365|sharepoint|defender-[a-z-]+|purview|microsoftteams|graph|powershell|troubleshoot|microsoft-copilot-studio|windows-server|windows|deployedge)/[A-Za-z0-9/_\-.#?=%&]*$'

function ConvertTo-HUSecFixText([string]$Text, [int]$Max) {
    # Steuer- und Formatzeichen entfernen (u. a. Bidi- und Null-Breite-Zeichen; Review 040 B4), Laenge begrenzen
    $t = ([regex]::Replace("$Text", '[\p{Cc}\p{Cf}]', ' ')).Trim()
    $t = [regex]::Replace($t, ' {2,}', ' ')
    if ($t.Length -gt $Max) { return $null }
    return $t
}

function Test-HUSecFixDate([string]$Value, [datetime]$Now) {
    # echtes Datum yyyy-MM-dd, hoechstens morgen (Review 040 B2)
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($Value, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$d)) { return $false }
    return ($d -le $Now.Date.AddDays(1) -and $d.Year -ge 2020)
}

function ConvertTo-HUSecFixSet($J, [datetime]$Now = (Get-Date)) {
    # Pruefen und bereinigen; $null = Datei unbrauchbar
    if (-not $J -or -not $J.PSObject.Properties['rules'] -or -not $J.rules) { return $null }
    $stand = "$($J.stand)"
    if (-not (Test-HUSecFixDate $stand $Now)) { return $null }
    $rules = @{}
    foreach ($p in $J.rules.PSObject.Properties) {
        $id = "$($p.Name)"; $v = $p.Value
        if ($id -cnotmatch '^[A-Z]\d{1,3}$' -or -not $v) { continue }
        $steps = @(@($v.steps) | ForEach-Object { ConvertTo-HUSecFixText "$_" 600 } | Where-Object { $_ } | Select-Object -First 12)
        $path = ConvertTo-HUSecFixText "$($v.path)" 300; if ($null -eq $path) { $path = '' }
        if (-not $steps.Count -and -not $path) { continue }
        $learn = @(@($v.learn) | Where-Object { $_ -and "$($_.url)" -cmatch $script:HUSecFixLearnRx -and "$($_.url)".Length -le 400 } |
            Select-Object -First 4 | ForEach-Object { $tt = ConvertTo-HUSecFixText "$($_.title)" 150; [pscustomobject]@{ Title = $(if ($tt) { $tt } else { 'Microsoft Learn' }); Url = "$($_.url)" } })
        $portal = "$($v.portal)"; if (-not $script:HUSecFixPortals.Contains($portal)) { $portal = '' }
        $checked = "$($v.checked)"; if (-not (Test-HUSecFixDate $checked $Now)) { $checked = '' }
        $note = ConvertTo-HUSecFixText "$($v.note)" 600; if ($null -eq $note) { $note = '' }
        # Titel nur fuer Anleitungen ohne Katalogregel (z. B. Hxx = Hinweise aus Mustern)
        $title = ConvertTo-HUSecFixText "$($v.title)" 150; if ($null -eq $title) { $title = '' }
        $rules[$id] = [pscustomobject]@{ Path = $path; Steps = $steps; Learn = $learn; Portal = $portal; Checked = $checked; Note = $note; Title = $title }
    }
    $hint = ConvertTo-HUSecFixText "$($J.hinweis)" 600; if ($null -eq $hint) { $hint = '' }
    return [pscustomobject]@{ Stand = $stand; Hint = $hint; Rules = $rules }
}

function Get-HUSecFixData {
    # nur die mitgelieferte Datei (kommt signiert mit dem Release); fruehere heruntergeladene Fassung im Profil wird entfernt
    param([string]$LocalPath, [switch]$Reload)
    if ($script:HUSecFixData -and -not $Reload) { return $script:HUSecFixData }
    try { $old = Join-Path (Get-HUSecPath) 'behebung.json'; if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue } } catch { }
    $set = $null
    if ($LocalPath -and (Test-Path -LiteralPath $LocalPath)) { try { $set = ConvertTo-HUSecFixSet (Read-HUSecJson $LocalPath) } catch { $set = $null } }
    $script:HUSecFixData = $set
    return $set
}

function Get-HUSecFix {
    # Anleitung einer Regel fuer Anzeige (PC und Handy). Ohne Eintrag: Has = $false und ein Link auf die Learn-Suche.
    param([Parameter(Mandatory)][string]$RuleId, [string]$LocalPath, [datetime]$Now = (Get-Date))
    $rule = @(Get-HUSecRules | Where-Object { $_.Id -eq $RuleId })[0]
    $set = Get-HUSecFixData -LocalPath $LocalPath
    $e = if ($set) { $set.Rules[$RuleId] } else { $null }
    $title = if ($rule) { "$($rule.Title)" } elseif ($e -and $e.Title) { "$($e.Title)" } else { $RuleId }
    $search = 'https://learn.microsoft.com/en-us/search/?terms=' + [uri]::EscapeDataString(($title -replace '\(.*?\)', '').Trim())
    if (-not $e) { return [pscustomobject]@{ RuleId = $RuleId; Title = $title; Has = $false; SearchUrl = $search; Path = ''; Steps = @(); Learn = @(); PortalName = ''; PortalUrl = ''; Checked = ''; Old = $false; Hint = ''; Note = ''; Stand = $(if ($set) { $set.Stand } else { '' }) } }
    $old = $true
    if ($e.Checked) { try { $old = ($Now - [datetime]::ParseExact($e.Checked, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)).TotalDays -gt $script:HUSecFixMaxAgeDays } catch { $old = $true } }
    $po = if ($e.Portal) { $script:HUSecFixPortals[$e.Portal] } else { $null }
    return [pscustomobject]@{
        RuleId = $RuleId; Title = $title; Has = $true; SearchUrl = $search; Path = $e.Path; Steps = @($e.Steps); Learn = @($e.Learn)
        PortalName = $(if ($po) { $po.Name } else { '' }); PortalUrl = $(if ($po) { $po.Url } else { '' }); Checked = $e.Checked; Old = $old; Hint = $set.Hint; Note = $e.Note; Stand = $set.Stand
    }
}

function Get-HUSecQuiet {
    # Sollwerte Katalog.statusOnly / Katalog.silent eines Tenants (Grossbuchstaben)
    param([string]$TenantKey)
    $k = (Get-HUSecBaseline -TenantKey $TenantKey -Rules (Get-HUSecRules)).Values['Katalog']
    return @{ so = @(@($k.statusOnly) | ForEach-Object { "$_".Trim().ToUpperInvariant() } | Where-Object { $_ }); si = @(@($k.silent) | ForEach-Object { "$_".Trim().ToUpperInvariant() } | Where-Object { $_ }) }
}

# Fuer Aufrufer mit Regelauswahl (Teams-Meldung "Sicherheits-Aenderung" mit Options.rules): welche Ergebnisse vergleicht
# Compare-HUSecReference NICHT, und warum? Der Vergleich ueberspringt diese Faelle still. Wer bestimmte Regeln bestellt hat,
# muss das erfahren, sonst hiesse "keine Aenderung" in Wahrheit "nie verglichen". Reine Funktion, schreibt nichts.
# Rueckgabe je Fall: Tenant, RuleId (leer bei fehlerhaften Sollwerten), Why.
# Gruende in der Reihenfolge des Vergleichs: fehlt im Soll, stumm, Status heute, Status im Soll. So steht "Soll neu speichern" immer dann da, wenn es hilft.
# -RuleIds: nur diese Regeln melden (die einzeln bestellten). Regeln, die nie vergleichbar sind (reine Hinweise, Handpruefung),
#           kaemen sonst ueber einen Umfang bei jedem Lauf wieder, ohne dass sich das beheben liesse.
function Get-HUSecNotCompared {
    param([AllowEmptyCollection()][object[]]$Results = @(), [Parameter(Mandatory)]$Reference, [string[]]$Keys = @(), [string[]]$RuleIds = @())
    $ruleOf = @{}; foreach ($r in (Get-HUSecRules)) { $ruleOf[$r.Id] = $r }
    $ref = @{}; foreach ($x in @($Reference.rows)) { $ref["$($x.tenant)|$($x.ruleId)"] = $x }
    $checkable = 'OK', 'Abweichung', 'Ausnahme'
    $quiet = @{}
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($Results | Where-Object { $_ -and "$($_.RuleId)" })) {
        if ($Keys.Count -and $Keys -notcontains $r.Tenant) { continue }
        $why = ''
        if ("$($r.RuleId)" -eq '-') { $out.Add([pscustomobject]@{ Tenant = "$($r.Tenant)"; RuleId = ''; Why = 'Sollwerte fehlerhaft' }); continue }
        if ($RuleIds.Count -and $RuleIds -notcontains "$($r.RuleId)") { continue }
        if (-not $quiet.ContainsKey("$($r.Tenant)")) { $quiet["$($r.Tenant)"] = Get-HUSecQuiet "$($r.Tenant)" }
        $rule = $ruleOf["$($r.RuleId)"]
        $o = $ref["$($r.Tenant)|$($r.RuleId)"]
        if (-not $o) { $why = 'im Soll-Stand nicht enthalten (Soll neu speichern)' }
        elseif ($quiet["$($r.Tenant)"].si -contains "$($r.RuleId)" -and -not ($rule -and $rule.Min)) { $why = 'in den Sollwerten stumm (Katalog silent)' }
        elseif ("$($r.Status)" -eq 'Info') { $why = 'abgeschaltet oder nur Hinweis' }
        elseif ("$($r.Status)" -notin $checkable) { $why = 'heute nicht pruefbar' }
        elseif ("$($o.status)" -notin $checkable) { $why = 'im Soll-Stand nicht pruefbar oder abgeschaltet (Soll neu speichern)' }
        if ($why) { $out.Add([pscustomobject]@{ Tenant = "$($r.Tenant)"; RuleId = "$($r.RuleId)"; Why = $why }) }
    }
    return @($out.ToArray())
}

function Compare-HUSecReference {
    param([Parameter(Mandatory)][object[]]$Results, [Parameter(Mandatory)]$Reference, [string[]]$Keys = @())
    $ruleOf = @{}; foreach ($r in (Get-HUSecRules)) { $ruleOf[$r.Id] = $r }
    $ref = @{}; foreach ($x in @($Reference.rows)) { $ref["$($x.tenant)|$($x.ruleId)"] = $x }
    $checkable = 'OK', 'Abweichung', 'Ausnahme'
    $changes = New-Object System.Collections.Generic.List[object]
    # Sollwerte je Tenant: Regeln nur mit Statuswechsel bzw. gar nicht melden (Mindeststandard immer)
    $quiet = @{}
    $q = { param($t) if (-not $quiet.ContainsKey($t)) { $quiet[$t] = Get-HUSecQuiet $t }; $quiet[$t] }
    $unchecked = 0; $hidCount = 0; $silentRules = @{}
    $refTime = ConvertTo-HUSecUtc $Reference.time
    foreach ($r in @($Results | Where-Object { $_.RuleId -and $_.RuleId -ne '-' })) {
        if ($Keys.Count -and $Keys -notcontains $r.Tenant) { continue }
        $o = $ref["$($r.Tenant)|$($r.RuleId)"]
        if (-not $o) { continue }
        $qt = & $q "$($r.Tenant)"
        if ($qt.si -contains "$($r.RuleId)" -and -not $ruleOf[$r.RuleId].Min) { $silentRules["$($r.RuleId)"] = 1; continue }
        if ($r.Status -notin $checkable -or $o.status -notin $checkable) { if ($o.status -in $checkable -and $r.Status -notin $checkable -and $r.Status -ne 'Info') { $unchecked++ }; continue }
        $rule = $ruleOf[$r.RuleId]
        # Gleitender Zeitraum (Rolling, derzeit L01, L02 und K07): die Zahl taugt nicht (alte Ereignisse fallen heraus, neue kommen dazu). Gemeldet wird,
        # wenn das neueste gezaehlte Ereignis nach dem Soll-Zeitpunkt liegt - als Verschlechterung, bis der Soll neu gespeichert ist.
        if ($rule -and $rule.PSObject.Properties['Rolling'] -and $rule.Rolling) {
            $lt = if ($r.PSObject.Properties['Latest']) { ConvertTo-HUSecUtc $r.Latest } else { $null }
            # Schwelle: neuestes Ereignis beim Soll (leer = es gab keins, jedes ist neu); aeltere Soll-Dateien ohne Feld: Soll-Zeitpunkt
            $hasThr = [bool]$o.PSObject.Properties['latest']
            $thr = if ($hasThr) { ConvertTo-HUSecUtc $o.latest } else { $refTime }
            if ($r.Status -eq 'Abweichung' -and $lt -and (($hasThr -and -not $thr) -or ($thr -and $lt -gt $thr))) {
                $changes.Add([pscustomobject]@{
                        Tenant = "$($r.Tenant)"; RuleId = "$($r.RuleId)"; Title = "$($r.Title)"; Sev = "$($r.Sev)"; Kind = 'Neu'; Worse = $true
                        Was = "$($o.status)"; Is = "$($r.Status)"; WasCount = $o.count; IsCount = $r.Count
                    })
            }
            # RollingCount (K07): Microsoft stuft manche Anmeldungen erst nachtraeglich als riskant ein; ihr Zeitpunkt liegt dann vor dem
            # Soll-Stand. Deshalb zusaetzlich melden, wenn die Zahl der zaehlenden Konten ueber dem Soll liegt.
            elseif ($r.Status -eq 'Abweichung' -and "$($o.status)" -eq 'Abweichung' -and $rule.PSObject.Properties['RollingCount'] -and $rule.RollingCount -and [int]"0$($r.Count)" -gt [int]"0$($o.count)") {
                $changes.Add([pscustomobject]@{
                        Tenant = "$($r.Tenant)"; RuleId = "$($r.RuleId)"; Title = "$($r.Title)"; Sev = "$($r.Sev)"; Kind = 'Anzahl'; Worse = $true
                        Was = "$($o.status)"; Is = "$($r.Status)"; WasCount = $o.count; IsCount = $r.Count
                    })
            }
            continue
        }
        $kind = $null
        if ("$($o.status)" -ne "$($r.Status)") { $kind = 'Status' }
        elseif ($r.Status -eq 'Abweichung' -and "$($o.count)" -ne "$($r.Count)") { if ($qt.so -contains "$($r.RuleId)" -and -not $ruleOf[$r.RuleId].Min) { $hidCount++ } else { $kind = 'Anzahl' } }
        if (-not $kind) { continue }
        $worse = ($r.Status -eq 'Abweichung' -and $o.status -ne 'Abweichung') -or ($kind -eq 'Anzahl' -and [int]"0$($r.Count)" -gt [int]"0$($o.count)")
        $changes.Add([pscustomobject]@{
                Tenant = "$($r.Tenant)"; RuleId = "$($r.RuleId)"; Title = "$($r.Title)"; Sev = "$($r.Sev)"; Kind = $kind; Worse = $worse
                Was = "$($o.status)"; Is = "$($r.Status)"; WasCount = $o.count; IsCount = $r.Count
            })
    }
    return [pscustomobject]@{ Changes = @($changes.ToArray() | Sort-Object @{ Expression = { -[int]$_.Worse } }, @{ Expression = { $script:HUSecSevRank["$($_.Sev)"] } }, Tenant, RuleId); Unchecked = $unchecked; Since = "$($Reference.time)"; HiddenCount = $hidCount; Silent = @($silentRules.Keys | Sort-Object) }
}

# "Pruefung verloren": eine Regel, die im Soll pruefbar war und an N Laeufen in Folge nicht pruefbar ist (Recht entzogen, Dienst weg),
# wird einmal gemeldet - sonst verschwindet ein Verstoss lautlos. Zaehler nur lokal (Regel-Id, Tenant, Anzahl), kein Objektbezug.
function Update-HUSecLost {
    param([Parameter(Mandatory)][object[]]$Results, [Parameter(Mandatory)]$Reference, [string[]]$Keys = @(), [int]$After = 3, [switch]$NoWrite)
    $checkable = 'OK', 'Abweichung', 'Ausnahme'
    $file = Join-Path (Get-HUSecPath) 'soll-verloren.json'
    $state = @{}
    try { $j = Read-HUSecJson $file; if ($j) { foreach ($x in @($j.rows)) { $state["$($x.key)"] = @{ runs = [int]$x.runs; reported = [bool]$x.reported } } } } catch { }
    $ref = @{}; foreach ($x in @($Reference.rows)) { $ref["$($x.tenant)|$($x.ruleId)"] = $x }
    $ruleOf = @{}; foreach ($r in (Get-HUSecRules)) { $ruleOf[$r.Id] = $r }
    $quiet = @{}
    $lost = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($Results | Where-Object { $_.RuleId -and $_.RuleId -ne '-' })) {
        if ($Keys.Count -and $Keys -notcontains $r.Tenant) { continue }
        $key = "$($r.Tenant)|$($r.RuleId)"
        $o = $ref[$key]
        if (-not $o -or $r.Status -eq 'Info') { continue }
        if (-not $quiet.ContainsKey("$($r.Tenant)")) { $quiet["$($r.Tenant)"] = Get-HUSecQuiet "$($r.Tenant)" }
        if ($quiet["$($r.Tenant)"].si -contains "$($r.RuleId)" -and -not $ruleOf[$r.RuleId].Min) { continue }
        $s = if ($state.ContainsKey($key)) { $state[$key] } else { @{ runs = 0; reported = $false } }
        if ($o.status -in $checkable -and $r.Status -notin $checkable) {
            $s.runs++
            if ($s.runs -ge $After -and -not $s.reported) {
                $s.reported = $true
                $lost.Add([pscustomobject]@{ Tenant = "$($r.Tenant)"; RuleId = "$($r.RuleId)"; Title = "$($r.Title)"; Sev = "$($r.Sev)"; Runs = $s.runs; Reason = "$($r.Reason)" })
            }
        }
        else { $s.runs = 0; $s.reported = $false }
        $state[$key] = $s
    }
    if (-not $NoWrite) {
        $rows = @($state.Keys | Sort-Object | Where-Object { $state[$_].runs -gt 0 } | ForEach-Object { [pscustomobject]@{ key = $_; runs = $state[$_].runs; reported = $state[$_].reported } })
        Write-HUSecJson $file ([pscustomobject]@{ version = 1; rows = $rows })
    }
    return @($lost.ToArray())
}

Export-ModuleMember -Function @(
    'Get-HUSecRules', 'Invoke-HUSecCatalog', 'New-HUSecContext', 'Get-HUSecFact', 'Invoke-HUSecFetch',
    'Get-HUSecExceptions', 'Add-HUSecException', 'Get-HUSecManual', 'Set-HUSecManual', 'Remove-HUSecManual', 'Get-HUSecManualResult', 'Get-HUSecManualIds', 'Test-HUSecManualRule', 'Remove-HUSecException', 'Test-HUSecExceptionInput', 'Find-HUSecException', 'Test-HUSecExceptionOutdated', 'Get-HUSecExceptionState', 'Get-HUSecFix', 'Get-HUSecFixData',
    'Get-HUSecBaseline', 'Save-HUSecSnapshot', 'Save-HUSecReference', 'Get-HUSecReference', 'Compare-HUSecReference', 'Update-HUSecLost', 'Get-HUSecReferenceWorse', 'Set-HUSecReferenceWorseShown', 'Get-HUSecBaselineEdit', 'Save-HUSecBaselineEdit', 'Get-HUSecPath', 'Get-HUSecMatrix', 'Get-HUSecCoverage', 'Get-HUSecLight', 'Get-HUSecWhy', 'Get-HUSecItems', 'Get-HUSecItemsLabel', 'Test-HUSecItemsExport',
    'Get-HUSecScopes', 'Resolve-HUSecScope', 'Resolve-HUSecRuleSelection', 'Get-HUSecNotCompared', 'Get-HUSecRunPlan', 'Get-HUSecNotRunText', 'Merge-HUSecTenantRows', 'Merge-HUSecRunData', 'Get-HUSecResultList', 'Get-HUSecNotRunIds', 'Get-HUSecCellStand', 'Get-HUSecLastRunResults', 'Get-HUSecRefLock', 'Get-HUSecRunNote',
    'Get-HUSecBasicIds', 'Get-HUSecBasicLight', 'Get-HUSecChanges', 'Get-HUSecAuditKind', 'ConvertTo-HUSecAuditRow', 'Get-HUSecAuditRows', 'Get-HUSecAuditEval', 'ConvertTo-HUSecAuditDetail', 'ConvertFrom-HUSecAuditValue'
)
