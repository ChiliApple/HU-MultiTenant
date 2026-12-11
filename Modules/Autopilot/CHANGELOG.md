# Changelog – Zusatzmodul Autopilot

## v0.5.9 – 11.12.2026 (mit HU-MultiTenant 2.6.28 Test)

### 🧹 Ausscheiden und Zurückziehen
- **Kein Fehler mehr, wenn das Löschen schon läuft:** Wurde der Autopilot-Eintrag vorher schon gelöscht, z. B. im Intune-Portal, und ist er noch in der Liste, meldete Microsoft "Löschen läuft bereits" (400, ZtdDeviceDeletionInProgess). Die App zeigte dann "Fehler" und schickte keinen Wipe.
  - Jetzt gilt der Eintrag als entfernt. Die App wartet wie gewohnt, bis er weg ist, und schickt danach den Wipe bzw. das Zurückziehen.
- **"Status prüfen" sieht auch nach dem Autopilot-Eintrag:** Steht ein Vorgang bei Autopilot auf "Fehler" oder "noch da", prüft die App, ob der Eintrag inzwischen weg ist. Dann steht dort "entfernt", das Protokoll bekommt den Schritt "Autopilot-Eintrag: nicht mehr vorhanden" und wird neu geschrieben.
  - Der alte Fehlerhinweis verschwindet nur, wenn Wipe bzw. Zurückziehen trotzdem angekommen ist. Sonst bleibt er stehen, mit "Erneut versuchen" als Weg.

## v0.5.8 – 30.11.2026 (mit HU-MultiTenant 2.6.27 Test)

### 🧩 Aufnehmen
- **Gruppenprüfung genauer:** Eine Gruppe gilt jetzt als "fängt diesen Tag", wenn ihre Regel eine reine Oder-Verknüpfung ist und den Tag in `device.devicePhysicalIds -any (_ -eq "[OrderID]:Tag")` enthält, z. B. `... -or (device.extensionAttribute1 -eq "2025")`.
  - Damit verschwinden bei solchen Gruppen das Orange, das Angebot "Gruppe anlegen" und die falsche Warnung beim Import. Rückfrage und Nachverfolgung kennen Gruppe und Profil.
  - Geprüft wird mit einer festen Grammatik: Nur was ganz aus bekannten, unschädlichen Teilen besteht, gilt als sicher. `and`, `not` und `all` (mit oder ohne Bindestrich), unbekannte Wörter und Zeichen ergeben "nicht eindeutig".
  - Die als sicher eingestuften Schreibweisen sind gegen die Prüffunktion von Entra gegengeprüft.
  - Behebt auch die Grenzen aus 0.5.7: Regeln mit `not` am Anfang, `-all` oder `and` ohne Bindestrich gelten nicht mehr als sicher.

## v0.5.7 – 30.11.2026 (mit HU-MultiTenant 2.6.26 Test)

### 🎛️ Tenant-Auswahl
- **Überall Haken, wie im Rest der App:** Das Dropdown für Aufnehmen, Ausscheiden und Hash-Archiv ist weg, der Kopf wechselt nicht mehr je Reiter.
  - Übersicht und Tags & Gruppen lesen einen oder mehrere angehakte Tenants.
  - Aufnehmen, Ausscheiden und Hash-Archiv arbeiten mit genau einem angehakten Tenant. Sind keiner oder mehrere angehakt, zeigen sie statt des Inhalts einen Hinweis. Die App nimmt nie einfach den ersten von mehreren.
  - Ändert man die Haken, werden alle Reiter neu aufgebaut, damit keine Markierung aus einem anderen Tenant stehen bleibt.
- **Kein Speichern im falschen Tenant:** Wechselt man den Tenant, während "Hashes abholen" oder das Laden in Aufnehmen noch läuft, landen die Ergebnisse jetzt sicher beim Tenant, für den sie geholt wurden. Das automatische Neuladen nach "Rechte erteilen" läuft nur, wenn noch derselbe Tenant angehakt ist.

### 👪 Pakete für Eltern
- **Ordner je Gerät zum Versenden:** Je Gerät ein Ordner `Nachname_Vorname_Seriennummer`, sortiert wie die Schulliste. Darin:
  - `Mail an Eltern.eml`: fertiger Mail-Entwurf, das ZIP hängt schon dran. Doppelklick öffnet ihn im klassischen Outlook als neue Mail, dann Empfänger und Signatur einsetzen und senden.
  - das ZIP mit Protokoll, Import-CSV und Hinweis für die Eltern.
  - Vor- und Nachname kommen aus Entra, weil die Benutzernamen je Schule verschieden aufgebaut sind. Ist das Konto schon gelöscht, wird der Name aus dem Benutzernamen abgeleitet.
  - Das ZIP heißt `<Seriennummer>_<Nachname>_Ausscheiden.zip`, ohne bekannten Benutzer nur `<Seriennummer>_Ausscheiden.zip`. Der Ordner heißt dann `ohne-Benutzer_<Seriennummer>`.
- **Sammel-ZIP für den Kustoden:** `Kustode_<Schule>_<Datum>_<Uhrzeit>.zip` mit allen Geräteordnern und der Übersicht eines Laufs.
- **Zielordner je Tenant:** Neuer Knopf "Ziel: ...". Er wählt den Ablageort, z. B. einen freigegebenen Ordner für den Kustoden. Ohne Auswahl bleibt alles im App-Datenordner, Rechtsklick stellt das wieder her.
- **Mailvorlage änderbar:** Rechtsklick auf "Pakete für Eltern ..." öffnet die Mailvorlage des Tenants im Editor.
  - Platzhalter wie `{Seriennummer}`, `{Geraet}`, `{Vorname}`, `{Zustand}`, `{Hash-Absatz}` und `{BitLocker-Absatz}` setzt die App ein.
  - Absätze, die nicht zutreffen, fallen weg. Unbekannte Platzhalter meldet die Ausgabe.
- **Texte mit Umlauten und ausgefüllten Werten:** Protokoll, Hinweis für die Eltern, Übergabe-Bestätigung und Mail mit Umlauten. Leere Angaben (z. B. ohne Gerätename) fallen weg, Datum im Format TT.MM.JJJJ.
- **Text passt zum Gerät:** Ohne Hash im Archiv verweisen Hinweis und Mail nicht mehr auf eine Import-CSV, die gar nicht im Paket liegt.
  - Der Satz zum Zustand (wird zurückgesetzt, ist zurückgesetzt, Daten bleiben) steht nur, wenn der Vorgang ihn belegt.
  - Bei einem unfertigen Vorgang bleibt der Text neutral und die Ausgabe nennt die Seriennummer.
- **BitLocker-Schlüssel im Paket:** Ist der Wiederherstellungsschlüssel lesbar, steht er im Hinweis für die Eltern im ZIP. Das hilft, wenn ein Gerät mit offenem Wipe bei der Familie steht und beim Start den Schlüssel verlangt.
  - Gelesen wird beim Erstellen der Pakete im Hintergrund.
  - Der Schlüssel steht nie im Mailtext, im Protokoll, in der Übersicht oder in der Ausgabe. Die Übersicht hat eine Spalte BitLocker (ja/nein).
  - Fehlt das Recht, entstehen die Pakete ohne Schlüssel und die Ausgabe nennt das fehlende Recht.
- **Ordner als Link und Knopf Pakete-Ordner:** Die Ausgabe zeigt den neuen Ordner zum Anklicken. Der Knopf öffnet den neuesten Paketordner des gewählten Tenants, auch nach einem Neustart.

### 🧩 Aufnehmen
- **Rückfrage beim Import ehrlicher:** Ohne sichere Gruppe sagt sie nur, was feststeht. Ohne jeden Treffer gibt es kein Profil, bei Gruppen mit nicht eindeutiger Regel (z. B. mit `-or`) ist es offen. Bisher hieß es immer "die Geräte bekommen KEIN Autopilot-Profil".
- **Zwei sichere Gruppen:** Es zählt die mit Autopilot-Profil, ein reiner Ausschluss zählt dabei nicht als Profil.
- **Angelegte Gruppe löschen ...** gibt es nur für die von der App angelegte Gruppe des gewählten Tags mit unveränderter Regel.
- **Anzeige:** "fängt diesen Tag" statt "Regel -eq", "Regel nicht eindeutig - bitte prüfen" statt "zusammengesetzte Regel".

### 💾 Sicherung
- **Pakete für Eltern nicht in der App-Sicherung:** Sie enthalten BitLocker-Schlüssel im Klartext. Protokolle, Hash-Archiv und Mailvorlage werden weiter gesichert.

### ⚠️ Nach dem Update
- **Recht BitlockerKey.Read.All:** Für den Schlüssel in den Paketen braucht die App-Registrierung dieses Recht (oben "Rechte erteilen ..."). Ohne das Recht entstehen die Pakete wie bisher, nur ohne Schlüssel.

### 🚧 Grenzen
- **Gruppenprüfung beim Aufnehmen wie bisher:** Gruppen mit `-or` gelten weiter als nicht eindeutig, auch wenn sie den Tag sicher fangen. Umgekehrt gelten seltene Regeln mit `not` oder `-not` am Anfang, mit `-all` oder mit `and` ohne Bindestrich innerhalb von `-any` noch als sicher, solche Regeln bitte selbst prüfen. Die genauere Prüfung folgt in einer nächsten Version.
- **Schlüssel nach dem Zurücksetzen:** Nach einem erledigten Wipe gilt der alte Schlüssel nicht mehr. Der Hinweis für die Eltern sagt das.
- **Signatur:** Outlook fügt sie beim Öffnen des Entwurfs nicht selbst ein ("Einfügen, Signatur"). Geprüft nur im klassischen Outlook.
- **Eigener Zielordner:** Dort gelten weder die Löschfrage nach 6 Monaten noch die App-Sicherung.

## v0.5.6 – 23.11.2026 (mit HU-MultiTenant 2.6.21)

### 🕒 Übersicht
- **Zeitfilter „nur letzte“:** Neuer Haken in der Übersicht mit Zeitraum 4 h, 24 h, 48 h oder heute (seit Mitternacht). Zeigt nur Geräte, die in diesem Zeitraum dazugekommen sind.
  - Zeitbasis wählbar: „nach Einrichtung“ nimmt die Spalte „Eingerichtet am“ (Intune), „nach Autopilot-Import“ die Zeit der Profil-Zuweisung. Microsoft liefert keine eigene Importzeit, die Profil-Zuweisung folgt meist wenige Minuten nach dem Import.
  - Geräte ohne die gewählte Zeit sind ausgeblendet: ohne Intune bei „nach Einrichtung“, ohne Profil bei „nach Autopilot-Import“.
  - Der Filter wirkt zusammen mit den anderen Filtern und gilt auch für „Tabelle / Export“. Der Haken ist nach jedem Start aus.
- **Summe in eigener Zeile:** Die Zeile mit den Zahlen (Geräte, Bereit, ohne Intune, angezeigt) steht jetzt unter den Filtern statt daneben, damit sie auch bei schmalem Fenster lesbar bleibt.
- **Detailfenster:** Neue Zeile „Profil zugewiesen am (Autopilot)“.

## v0.5.5 – 18.11.2026 (mit HU-MultiTenant 2.6.20 Test)

### 🎨 Darstellung
- **Helles Farbschema:** Protokoll, Hinweise zu Tag, Gruppe und Profil sowie die Auswahlfelder sind jetzt auch im hellen Schema gut lesbar. Im dunklen Schema ändert sich nichts.

## v0.5.4 – 30.10.2026 (mit HU-MultiTenant 2.6.6)

### 🐞 Behoben
- **„Laden“** meldete „Bitte mindestens einen Tenant markieren“, obwohl Tenants markiert waren.
- **Rechteprüfung** ohne eigene Liste prüfte keine Rechte (betraf die Hinweise auf fehlende Leserechte).

## v0.5.3 – 27.10.2026 (mit HU-MultiTenant 2.6.0 Stable)

### 🛡️ Sicherheit
- **Rückfragen mit Warnung:** „Als ausgeschieden kennzeichnen“, „Dynamische Gruppe anlegen“ und „Fehlende Leserechte erteilen“ fragen als Warnung – Enter bedeutet „Nein“.

## v0.5.2 – 27.10.2026 (mit HU-MultiTenant 2.5.7 Test)

### 💾 Hash-Archiv
- **Dateiname mit Seriennummer:** „Hashes speichern …“ schlägt `Autopilot-Hash_<Seriennummer>_<Datum>.csv` vor, bei mehreren Geräten `Autopilot-Hash_<Tenant>_<Anzahl>-Geraete_<Datum>.csv`.

## v0.5.1 – 26.10.2026 (mit HU-MultiTenant 2.5.5 Stable)

### 🏷️ Anzeige
- Hinweis „Testversion“ im Kopf des Reiters entfernt.


### 🐛 Behoben (Prüfung 26.10.)
- **Zurückziehen:** Lässt sich der Autopilot-Eintrag nicht entfernen, wird **nicht** zurückgezogen – sonst ginge das Gerät beim nächsten Zurücksetzen wieder ins Schul-Setup. „Erneut versuchen“ hilft weiter.
- **Ausscheiden und Zurückziehen** sperren sich gegenseitig (vorher konnte ein zweiter Durchgang das Ergebnis des ersten überschreiben).
- **Wipe, Zurückziehen und Import** werden genau einmal gesendet (keine automatische Wiederholung). Antwortet Microsoft mit einem Serverfehler, steht „unbekannt – in Intune prüfen“.
- **Intune-Eintrag weg** heißt jetzt „vermutlich ausgeführt“; hat Intune die Ausführung nicht gemeldet, steht „nicht bestätigt“ im Protokoll.
- **Status prüfen** und **Intune-Eintrag löschen** kommen sich nicht mehr in die Quere.

### ✨ Verbessert
- **Gruppen-Erkennung:** Regeln mit Listen (`-in [...]`) werden erkannt, eine reine Liste gilt wie `-eq`; `-ne`/`-notIn` und nicht auswertbare Regeln mit Group Tag werden als „bitte prüfen“ gezeigt statt weggelassen.
- **Aufnehmen → Laden** räumt liegengebliebene, schon verarbeitete Import-Einträge auf (noch laufende bleiben).
- Hinweis nach dem Zurückziehen: Übergabe drucken und danach den Browser-Tab schließen.

### 🔐 Datenschutz
- **Aufbewahrung 6 Monate:** Beim Start fragt die App, ob Ordner mit Ausscheidungsprotokollen und Eltern-Paketen, die älter als 6 Monate sind, gelöscht werden sollen – nie automatisch. Abgeschlossene Vorgänge in der Nachverfolgung, die älter sind, werden dabei mit entfernt. Das Hash-Archiv bleibt.

## v0.5.0 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu – Ausscheiden
- **Liste reinziehen:** Abgängerliste (CSV, Excel oder Text, eine Spalte reicht) mit Seriennummern oder UPNs auf die Tabelle ziehen oder **„Liste …“** – die passenden Geräte werden markiert, Einträge ohne Treffer stehen im Protokoll.
- **Zurückziehen …** für Geräte, die bei der Familie bleiben: BitLocker-Wiederherstellungsschlüssel lesen (ohne Schlüssel kein Zurückziehen – „Erneut versuchen“ fragt dann „auch ohne Schlüssel?“) → Autopilot-Eintrag entfernen → Zurückziehen. Die Daten bleiben auf dem Gerät. Deutlicher Hinweis: Das Gerät bleibt im Schul-Entra angemeldet, Anmeldung nur mit dem Schulkonto.
- **Übergabe-Bestätigung** mit BitLocker-Schlüssel und Unterschriftsfeldern öffnet sich nach dem Zurückziehen im Browser **zum Drucken** – sie wird nicht gespeichert (nach 10 Minuten bzw. beim nächsten Start gelöscht), der Schlüssel steht in keinem Protokoll.
- **Pakete für Eltern …:** je markiertem Vorgang ein ZIP `<Seriennummer>_<Nachname>_Ausscheiden.zip` mit Ausscheidungsprotokoll, Import-CSV für die neue Schule und einem Hinweis für die Eltern, dazu `Uebersicht.csv` (Spalte für die Mailadresse der Eltern) und `Mailtext.txt` – ohne BitLocker-Schlüssel.
- **Nachverfolgung:** Spalte „Art“ (Ausscheiden / Zurückziehen).

### 🔐 Rechte
- **Zurückziehen:** zusätzlich BitlockerKey.Read.All (jeder Abruf steht im Entra-Überwachungsprotokoll) und DeviceManagementManagedDevices.PrivilegedOperations.All (Retire).

## v0.4.0 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu – Ausscheiden
- **Reiter „Ausscheiden“** (ein Tenant, oben „Laden“): Suche über Seriennummer, Gerätename, Benutzer (UPN) und Group Tag, Geräte markieren, **„Ausscheiden …“**.
- **Vorab-Prüfung je Gerät:** nicht in Intune, privates Gerät (wird nicht ausgeschieden – Zurückziehen folgt), letzte Synchronisierung älter als 30 Tage, Wipe/Retire schon offen, kein Hash im Archiv, kein Primärbenutzer.
- **Reihenfolge laut Konzept:** Benutzer im Autopilot-Eintrag aufheben → Autopilot-Eintrag entfernen → in der Autopilot-Liste nachlesen, bis er weg ist (höchstens 15 Minuten) → erst dann **Wipe** (Benutzer- und Registrierungsdaten werden nicht behalten). Ist der Eintrag dann noch da, gibt es **keinen Wipe** – mit **„Erneut versuchen …“** in der Nachverfolgung wird später neu geprüft und dann der Wipe gesendet.
- **Bestätigung** mit eingetipptem Tenant-Namen (ab 6 Geräten auch die Anzahl), höchstens 25 Geräte je Durchgang.
- **Nachverfolgung** unten: Autopilot, Wipe-Status (wartet auf Gerät / läuft / erledigt / fehlgeschlagen), Intune – automatisch alle 2 Minuten (2 Stunden lang), sonst „Status prüfen“. Die Vorgänge bleiben nach einem Neustart erhalten (verschlüsselt wie das Hash-Archiv).
- **Sync nachschieben:** Ist der Wipe 3 Minuten nach dem Senden noch nicht angekommen, schickt die App einmal automatisch einen Sync hinterher (zweites Signal an das Gerät); dazu der Knopf **„Sync senden“**. Bei ausgeschalteten Geräten hilft das nicht – sie holen den Wipe beim nächsten Einschalten ab.
- **Intune-Eintrag löschen …** erst nach erledigtem Wipe; das Entra-Geräteobjekt bleibt.
- **Protokoll je Gerät** (HTML zum Drucken) mit allen Schritten und dem Hardware-Hash, dazu eine **Import-CSV für die neue Schule** – „Protokolle …“ öffnet den Ordner. Im Hash-Archiv werden die Geräte als ausgeschieden gekennzeichnet.

### 🐛 Behoben (Test 26.10.)
- **Autopilot-Eintrag „hartnäckig“:** Der Einzelabruf per ID liefert einen gelöschten Eintrag noch lange (Test: nach 8 Minuten noch da, in der Liste schon weg). Geprüft wird jetzt über die Liste.

### 🔐 Rechte
- **Ausscheiden:** DeviceManagementServiceConfig.ReadWrite.All (Benutzer aufheben, Autopilot-Eintrag entfernen), DeviceManagementManagedDevices.PrivilegedOperations.All (Wipe, Sync), DeviceManagementManagedDevices.ReadWrite.All (Intune-Eintrag löschen). Fehlen sie, zeigt der Reiter ein Banner mit „Rechte erteilen …“.

## v0.3.0 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu – Aufnehmen
- **Reiter „Aufnehmen“:** Geräte kommen direkt aus dem Hash-Archiv des Tenants. Schon registrierte sind ausgeblendet (einblendbar, grau), Geräte aus dem Autopilot eines anderen Tenants rot markiert. „Alle neuen markieren“.
- **Laden** (im Reiter Aufnehmen) liest Group Tags (mit Anzahl, Groß/klein gilt als gleich), dynamische Gruppen mit Group-Tag-Regel und die zugewiesenen Autopilot-Profile – ändert nichts.
- **1. Group Tag:** vorhandenen wählen oder neu eintippen – zur Auswahl stehen die Tags der Geräte **und** die Tags aus den Regeln dynamischer Gruppen (z. B. ein neuer Jahrgang, der noch keine Geräte hat); erlaubt sind nur Buchstaben, Ziffern, `-` und `_`.
- **2. Gruppe:** zeigt, welche dynamische Gruppe den Tag trifft – sicher (`-eq`), „trifft mehrere Tags“ (`-startsWith`/`-contains`) oder „zusammengesetzte Regel – bitte prüfen“. Ohne sichere Gruppe: **Gruppe anlegen …** (Sicherheitsgruppe, Regel immer `-eq`, Verarbeitung ein) und **Angelegte Gruppe löschen …** als Rückgängig (nur Gruppen mit „angelegt von HU-MultiTenant“).
- **3. Profil:** Profil der Gruppe; Warnung, wenn die Geräte keines bekommen.
- **4. Vorschau & Import:** Bestätigung mit eingetipptem Tenant-Namen (ab 6 Geräten auch die Anzahl), höchstens 500 Geräte je Durchgang. Danach werden **alle** Import-Einträge entfernt und der Autopilot-Sync einmal ausgelöst (läuft er schon oder lief er vor weniger als 10 Minuten, wird das nur gemeldet).
- **Nachverfolgung:** „Status prüfen“ bzw. automatisch alle 2 Minuten (höchstens 2 Stunden): in Autopilot, in der Gruppe, Profil – mit **Dauer bis Gruppe** und **Dauer bis Profil** getrennt. Grün = bereit für die Ausgabe.
- **Tag ändern** (Übersicht, markierte Geräte eines Tenants): neuer Tag eintippen oder wählen, Anzeige von Gruppe und Profil des neuen Tags, Warnung bei schon eingerichteten Geräten (Gruppenwechsel wirkt sofort), Bestätigung mit Tenant-Namen. Geändert wird **nur der Group Tag** – Benutzer und Anzeigename bleiben. Danach Nachverfolgung (Gruppe, Profil) und **„Tag-Änderung rückgängig …“** (vorheriger Tag).
- **Fehlertexte beim Import** nach Microsoft (806 schon registriert, 808 in anderem Tenant → Vorbesitzer bzw. Lieferant muss freigeben, doppelt, Hash ungültig).
- **Rechte nur für den Ablauf:** fehlen sie, zeigt der Reiter ein Banner mit „Rechte erteilen …“.

- **Ausgeschieden kennzeichnen** (Hash-Archiv): „Ausgeschieden …“ setzt für die markierten Geräte ein Datum (neue Spalte), „Ausgeschieden aufheben“ nimmt es zurück. Der Hash bleibt im Archiv. Beim Aufnehmen werden ausgeschiedene Geräte nicht angeboten (einblendbar, grau, nie importiert). Die Kennzeichnung entfernt nichts aus Autopilot.

### ✨ Verbessert
- **Eine Tenant-Auswahl je Reiter:** Übersicht und Tags & Gruppen zeigen oben die Checkboxen (mehrere Tenants), Hash-Archiv, Aufnehmen und Ausscheiden an derselben Stelle ein Dropdown (ein Tenant, gilt für alle drei Reiter und wird gemerkt). Die eigenen Dropdowns in den Reitern sind weg.
- **Ein „Laden“-Knopf** für alles: Übersicht/Tags lesen die markierten Tenants, Hash-Archiv die Geräte des gewählten Tenants (für „Hash anfordern“), Aufnehmen Tags, Gruppen, Profile und Rechte.
- **Orange Knöpfe** (ändernde Aktionen) gedämpfter, nicht mehr so grell.
- **Tabelle / Export** der Übersicht enthält jetzt auch den **Benutzer (UPN)** (ohne Hash).
- **Hash-Archiv:** Knöpfe heißen jetzt **„Hash anfordern …“** (über die Wartung am Gerät) und **„Hashes abholen“**.
- **Markierte Zeilen** bleiben auch ohne Fokus dunkelblau (vorher hellgrau, z. B. während ein Dialog offen war).

### 🔐 Rechte
- **Aufnehmen:** DeviceManagementServiceConfig.ReadWrite.All (Import, Sync), Group.Read.All (Gruppen/Regeln), Group.Create (Gruppe anlegen), Device.Read.All (Gruppenmitgliedschaft der Geräte).
- **Angelegte Gruppe löschen:** laut Microsoft nur mit Group.ReadWrite.All – ob es mit Group.Create für die eigene Gruppe geht, ist Testpunkt T9. Ohne Recht meldet die App das und die Gruppe wird im Entra-Portal gelöscht.

## v0.2.0 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu – Hash-Archiv
- **Reiter „Hash-Archiv“** je Tenant, **verschlüsselt** (DPAPI, nur dieser Windows-Benutzer) im Datenordner für Zusatzmodule.
- **Dateien reinziehen** oder „Dateien hinzufügen …“: CSV (Komma oder Semikolon) und Excel, auch ganze Ordner. Erkannt werden Lieferanten-Dateien und Get-WindowsAutopilotInfo. Zeilen ohne Seriennummer oder mit ungültigem Hash werden übersprungen und gemeldet. Benutzer aus der Datei werden **nicht** gespeichert.
- **Hash per Wartung einsammeln:**
  - **„Hash anfordern …“** führt das Paket **HU-AP-Hash** auf den markierten Geräten aus (bzw. auf allen Autopilot-Geräten ohne Hash). Das Paket wird bei Bedarf angelegt – **ohne Zuweisung**. Bestätigung mit eingetipptem Tenant-Namen, ab 6 Geräten zusätzlich die Anzahl.
  - **„Hashes abholen“** liest die Ergebnisse, entpackt und prüft sie (Prüfsumme) und übernimmt gültige Hashes ins Archiv.
  - Am Gerät: Hash wird einmal gelesen, unter ProgramData gemerkt (nur SYSTEM/Administratoren) und komprimiert ausgegeben (eine Zeile, ca. 1.300 Zeichen). Kein Secret am Gerät.
- **Spalte „Benutzer (UPN)“** auch im Hash-Archiv (aus der Übersicht, nur Anzeige – nicht im Archiv gespeichert).
- **Falscher Tenant erkannt:** Stehen Geräte aus einer Datei laut Autopilot in einem anderen Tenant, fragt die App (die Seriennummern aller Tenants holt sie dafür selbst, die Übersicht muss nicht geladen sein) und legt sie auf Wunsch gleich dort ins Archiv. Geräte, die in keinem Autopilot stehen, gehen mit, wenn die Mehrheit ihrer Datei zu diesem Tenant gehört.
- **Abgleich** mit der Übersicht: Autopilot-Geräte ohne Hash werden mit angezeigt (orange) und gezählt.
- **„In Autopilot“ sofort befüllt:** ja/nein steht auch ohne geladene Übersicht da (die App holt die Seriennummern im Hintergrund, höchstens alle 10 Minuten neu). Die Summenzeile zählt Geräte mit Hash, die nicht (mehr) in Autopilot stehen.
- **Filter „nur nicht in Autopilot“:** zeigt nur Geräte mit Hash, die in Autopilot fehlen (z. B. Abgänger) – zum gezielten Markieren und Entfernen.
- **Export CSV** (Microsoft-Format) der markierten Geräte – mit Warnung, die Datei ist unverschlüsselt. **Entfernen** einzelner Geräte.
- **Sortierung:** neueste oben (zuletzt eingelesen, sonst zuletzt in Intune eingerichtet); Spalte „Eingerichtet am“; Spaltenklick sortiert und dreht um.
- Mehrere Hashes je Gerät bleiben erhalten (der Hash ist bei jedem Lesen am Gerät anders), der neueste gilt.

### 🐛 Behoben
- **Protokoll:** Meldestufe „SUCCESS“ gibt es im Programm nicht – jetzt „OK“ (Fehlermeldung beim Abholen, Hash wurde trotzdem übernommen).
- **Tenant-Prüfung beim Einlesen:** Fehler 500 von Intune bei einem Tenant (Abfrage mit `$select`) – jetzt dieselbe Abfrage wie die Übersicht.
- **Speichern des Archivs:** „Der Pfad hat ein ungültiges Format“ beim zweiten Speichern behoben.

### 🔐 Rechte
- **Lesen:** zusätzlich DeviceManagementScripts.Read.All.
- **Wartung starten:** DeviceManagementScripts.ReadWrite.All, DeviceManagementManagedDevices.PrivilegedOperations.All.

## v0.1.3 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu
- **Spalte „Benutzer (UPN)“:** Primärbenutzer laut Intune, sonst der in Autopilot zugewiesene – auch im Detailfenster und im Filter. Der Inventar-Export bleibt ohne Benutzer.

### 🐛 Behoben
- **Spaltenbreiten:** werden nach jedem Laden, Filtern und Sortieren neu berechnet (vorher wuchsen sie nur); jede Spalte hat eine Höchstbreite.

## v0.1.2 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu
- **Spalte „Eingerichtet am“:** Datum der Einrichtung in Intune (Autopilot selbst liefert kein Registrierungsdatum), auch im Detailfenster und Export.
- **Sortierung:** zuletzt eingerichtete Geräte oben; Klick auf eine Spalte sortiert, nochmals Klick dreht um. Die gewählte Sortierung bleibt beim Neuladen erhalten.

## v0.1.1 – 26.10.2026 (Testversion, nur lokal)

### 🐛 Behoben
- **Status:** Profilstatus „zugewiesen (Sync unbekannt)“ ist bei Intune der Normalfall und gilt jetzt als **Bereit** (vorher Warnung bei fast allen Geräten). Warnung nur noch bei „nicht synchron“.

## v0.1.0 – 26.10.2026 (Testversion, nur lokal)

### 🆕 Neu
- **Reiter Autopilot** mit Tenant-Auswahl, Rechte-Hinweis und Ausgabefeld.
- **Übersicht (nur lesen):** alle Autopilot-Geräte der markierten Tenants mit Status (Bereit, Warnung, Fehlt, Fehler), Seriennummer, Hersteller, Modell, Group Tag, Profilstatus, Registrierung, Abgleich mit Intune (Gerätename, letzter Sync) und Hinweis.
  - **Filter:** Text, „nur nicht bereit“, „nur ohne Intune“.
  - **Doppelklick:** Detailfenster mit allen Werten (größenveränderbar, Größe wird gemerkt).
  - **Tabelle / Export:** Inventar ohne Benutzer und ohne Hash.
- **Tags & Gruppen:** Anzahl Geräte je Group Tag (bereit, ohne Profil, in Intune).
- Platzhalter für Aufnehmen, Ausscheiden und Hash-Archiv.

### 🔐 Rechte
- **Lesen:** DeviceManagementServiceConfig.Read.All, DeviceManagementManagedDevices.Read.All.
