# AkkuTemp 🌡️🔋

Zeigt die **echte Akkutemperatur deines iPhones vom Sensor** an – in der App, als **Widget** (Homescreen & Sperrbildschirm) und als **Live-Aktivität in der Dynamic Island direkt neben der Uhr**. Dazu Ladezyklen & Akkuzustand per Analysedatei-Import.

Gebaut und signiert wird **komplett in der Cloud (GitHub Actions)** – du brauchst **keinen Mac**. Installiert wird per Link in Safari.

---

## Was die App kann

| Funktion | Details |
|---|---|
| 🌡️ Akkutemperatur live | Median der Akku-Messchip-Sensoren („gas gauge battery“), Aktualisierung alle 2 s |
| ⚡ Weitere Sensoren | Ladechip-Temperatur, heißester Sensor, alle Rohwerte (°C, V, A) |
| 🏝️ Dynamic Island | Live-Aktivität: Temperatur neben der Uhr + auf dem Sperrbildschirm |
| 🔒 Sperrbildschirm-Widgets | Zeile über der Uhr (inline), rund (Gauge), rechteckig |
| 🏠 Homescreen-Widgets | Klein (Temperatur) und mittel (Temperatur, Ladechip, Zyklen, Kapazität) |
| 🌙 Hintergrund-Modus | Optional: hält Live-Aktivität & Widget auch bei geschlossener App aktuell |
| 📈 Verlauf | 1 Std / 24 Std / 7 Tage mit Min/Ø/Max |
| 🔁 Ladezyklen & Kapazität | Import der täglichen iOS-Analysedatei (Teilen › AkkuTemp) |
| 🗣️ Kurzbefehle & Siri | Aktion „Akkutemperatur abrufen“ |

> ⚠️ Die App nutzt eine **nicht öffentliche iOS-Schnittstelle** (`IOHIDEventSystemClient`). Sie ist deshalb **nur für die private Nutzung** (Ad-hoc-Verteilung auf deine registrierten Geräte) gedacht und **nicht App-Store-/TestFlight-tauglich**.

---

## Einrichtung (einmalig, ca. 20 Minuten)

Du brauchst: dein **bezahltes Apple-Entwicklerkonto**, ein **GitHub-Konto** (kostenlos) und dein iPhone.

### Schritt 1 – Team-ID notieren
1. Öffne <https://developer.apple.com/account> und melde dich an.
2. Unter **Mitgliedschaftsdetails / Membership details** steht die **Team-ID** (10 Zeichen, z. B. `AB12CD34EF`).

### Schritt 2 – App-Store-Connect-API-Schlüssel erstellen
1. Öffne <https://appstoreconnect.apple.com/access/integrations/api>
   (App Store Connect › **Benutzer und Zugriff** › **Integrationen** › **App Store Connect API**).
2. Beim ersten Mal: **„Zugriff anfordern“** klicken und bestätigen.
3. Reiter **Team-Schlüssel** › **„+“** › Name `AkkuTemp CI`, Zugriff **Admin** › **Generieren**.
4. Notiere:
   - **Schlüssel-ID / Key ID** (in der Liste, z. B. `2X9R4HXF34`)
   - **Aussteller-ID / Issuer ID** (oben über der Liste, eine lange UUID)
5. **API-Schlüssel laden** (`AuthKey_XXXX.p8`) – das geht **nur einmal**! Datei gut aufbewahren.

### Schritt 3 – UDID deines iPhones herausfinden
Eine der Möglichkeiten:
- **Windows:** iPhone per Kabel anschließen › App **„Apple-Geräte“** (Microsoft Store) bzw. iTunes öffnen › Gerät wählen › auf die Zeile mit der **Seriennummer klicken**, bis die **UDID** erscheint › Rechtsklick/Kopieren.
- **Ohne PC:** in Safari auf dem iPhone z. B. <https://udid.tech> öffnen und dem Ablauf folgen (installiert kurz ein Profil, das die UDID ausliest – danach wieder löschen).

### Schritt 4 – GitHub-Repository anlegen & Dateien hochladen
1. Auf <https://github.com/new>: Name **`AkkuTemp`**, Sichtbarkeit **Public**, *nichts* ankreuzen › **Create repository**.
   > Warum öffentlich? Dann sind die Mac-Build-Minuten von GitHub **kostenlos** und die Installationsseite (GitHub Pages) funktioniert gratis. Deine Schlüssel liegen trotzdem sicher in den verschlüsselten „Secrets“. Die App selbst lässt sich nur auf deinen registrierten Geräten installieren.
2. Auf der leeren Repository-Seite: **„uploading an existing file“** anklicken.
3. Den entpackten Ordner `AkkuTemp` öffnen, **alle Inhalte markieren** (inkl. Ordner `.github`) und ins Browserfenster ziehen › **Commit changes**.
   > Das Hochladen startet automatisch einen ersten Build. Der schlägt fehl, solange die Secrets (Schritt 6) noch fehlen – das ist normal, einfach ignorieren.
4. Prüfe, dass der Ordner **`.github/workflows/build.yml`** im Repository auftaucht. Falls nicht (manche Systeme verstecken Ordner mit Punkt): **Add file › Create new file**, als Namen `.github/workflows/build.yml` eingeben, den Inhalt der Datei hineinkopieren › Commit.

### Schritt 5 – GitHub Pages einschalten
Repository › **Settings** › **Pages** › bei **Source** „**GitHub Actions**“ auswählen. (Mehr ist nicht nötig.)

### Schritt 6 – Secrets eintragen
Repository › **Settings** › **Secrets and variables** › **Actions** › **New repository secret** – diese 6 Einträge anlegen:

| Name | Inhalt |
|---|---|
| `TEAM_ID` | deine Team-ID aus Schritt 1 |
| `ASC_KEY_ID` | Schlüssel-ID aus Schritt 2 |
| `ASC_ISSUER_ID` | Aussteller-ID aus Schritt 2 |
| `ASC_KEY_P8` | den **kompletten Text** der `.p8`-Datei (mit Editor öffnen, alles kopieren – inkl. `-----BEGIN PRIVATE KEY-----` und `-----END PRIVATE KEY-----`) |
| `DEVICE_UDIDS` | UDID deines iPhones (mehrere Geräte mit Komma trennen) |
| `MATCH_PASSWORD` | ein **selbst ausgedachtes, langes Passwort** (verschlüsselt dein Signierzertifikat; nirgends sonst nötig, aber nicht ändern) |

### Schritt 7 – App bauen
1. Reiter **Actions** › ggf. „I understand my workflows, go ahead and enable them“ bestätigen.
2. Links **„App bauen & installieren“** › rechts **Run workflow** › **Run workflow**.
3. Warten (ca. 10–15 Minuten). Grüner Haken = fertig. ✅
   Bei einem roten ❌: auf den Lauf klicken, den fehlgeschlagenen Schritt öffnen und die Fehlermeldung kopieren.

### Schritt 8 – Auf dem iPhone installieren
1. Öffne in **Safari auf dem iPhone**: `https://DEIN-GITHUB-NAME.github.io/AkkuTemp/`
   (der Link steht auch in der Zusammenfassung des Workflow-Laufs).
2. **„Auf iPhone installieren“** › **Installieren**.
3. Falls iOS „Entwicklermodus erforderlich“ meldet: **Einstellungen › Datenschutz & Sicherheit › Entwicklermodus › Ein**, Neustart, bestätigen.

Fertig! 🎉 Die App ist ca. **1 Jahr** gültig. Für ein Update einfach den Workflow erneut starten (oder Dateien ändern) und die Seite nochmal öffnen.

---

## Benutzung

### Temperatur neben der Uhr (Dynamic Island)
App öffnen › Schalter **„Live-Aktivität (Dynamic Island)“** einschalten. Auf iPhones mit Dynamic Island (ab 14 Pro) steht die Temperatur nun links/rechts neben der Kamera-Insel, also direkt neben der Uhr; auf allen iPhones zusätzlich auf dem Sperrbildschirm.
- Damit sie sich auch bei **geschlossener App** aktualisiert: **„Hintergrund-Modus“** einschalten.
- iOS beendet Live-Aktivitäten nach **max. 8 Stunden**. Mit **„Beim Öffnen automatisch starten“** genügt danach ein kurzes Öffnen der App.

### Widgets
- **Sperrbildschirm, Zeile über der Uhr:** Sperrbildschirm lange drücken › **Anpassen** › **Sperrbildschirm** › auf das **Datum über der Uhr** tippen › **AkkuTemp** wählen.
- **Sperrbildschirm unter der Uhr:** dort ebenfalls „Widgets hinzufügen“ › AkkuTemp (rund oder rechteckig).
- **Homescreen:** lange drücken › **„+“** / **Bearbeiten › Widget hinzufügen** › AkkuTemp.

iOS lädt Widgets ca. alle 15 Minuten neu. Häufiger (bis jede Minute bei Änderungen) passiert es, während die App offen ist oder der Hintergrund-Modus läuft.

### Ladezyklen & Akkuzustand
1. **Einstellungen › Datenschutz & Sicherheit › Analyse & Verbesserungen** › „**iPhone-Analyse teilen**“ einschalten (danach ggf. einen Tag warten).
2. **Analysedaten** öffnen › neueste Datei **`Analytics-JJJJ-MM-TT-….ips.ca.synced`** antippen.
3. Oben rechts **Teilen** › **AkkuTemp**. (Alternativ „In Dateien sichern“ und in der App über „Analysedatei importieren“ laden.)

### Kurzbefehle / Siri
In der Kurzbefehle-App gibt es die Aktion **„Akkutemperatur abrufen“** (gibt den Wert in °C zurück und aktualisiert Widget + Live-Aktivität). Beispiel: Automation „Wenn Ladegerät verbunden wird › Akkutemperatur abrufen“. Siri: *„Akkutemperatur in AkkuTemp“*.

---

## Weitere Geräte hinzufügen
UDID im Secret `DEVICE_UDIDS` ergänzen (Komma-getrennt) › Workflow erneut starten. Die Profile werden automatisch neu erzeugt.

## Technik (für Neugierige)
- **Sensoren:** `IOHIDEventSystemClient` (privat, per `dlopen` geladen), Temperatur-Services auf Usage-Page `0xff00` / Usage `5`. Akkutemperatur = Median der „gas gauge battery“-Sensoren (SMC-Keys `TG0B/C/H/V`).
- **App ↔ Widget:** gemeinsame Keychain-Zugriffsgruppe (`TEAMID.<bundle-id>.shared`) – dafür ist keine App Group im Portal nötig.
- **Build:** XcodeGen erzeugt das Xcode-Projekt, fastlane registriert das Gerät, legt App-IDs an, erzeugt Zertifikat/Profile (`match`, verschlüsselt im Branch `certificates`) und baut die Ad-hoc-IPA. GitHub Pages hostet die OTA-Installationsseite.
- **Grenzen:** Ladezyklen/Kapazität sind live nicht auslesbar (gefiltert); welche Sensoren vorhanden sind, hängt vom Modell ab. Die iPhone-Akkutemperatur ist keine Umgebungstemperatur.

Code-Basis für das Sensor-Auslesen: siehe [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
