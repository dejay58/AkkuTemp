#!/usr/bin/env bash
# Erzeugt die Installationsseite (GitHub Pages) mit OTA-Installationslink für das iPhone.
set -euo pipefail

OWNER_LOWER=$(echo "$GITHUB_REPOSITORY_OWNER" | tr '[:upper:]' '[:lower:]')
REPO_NAME="${GITHUB_REPOSITORY#*/}"
if [ "$(echo "$REPO_NAME" | tr '[:upper:]' '[:lower:]')" = "${OWNER_LOWER}.github.io" ]; then
  BASE_URL="https://${OWNER_LOWER}.github.io"
else
  BASE_URL="https://${OWNER_LOWER}.github.io/${REPO_NAME}"
fi

VERSION=$(grep -m1 "MARKETING_VERSION" project.yml | sed -E 's/.*"([^"]+)".*/\1/')
[ -n "$VERSION" ] || VERSION="1.0"
NOTES=$(git log -1 --pretty=%s 2>/dev/null || echo "")
BUILD="${BUILD_NUMBER:-1}"
DATE=$(TZ=Europe/Vienna date "+%d.%m.%Y %H:%M")

mkdir -p site
cp build/AkkuTemp.ipa site/AkkuTemp.ipa
cp AkkuTemp/Assets.xcassets/AppIcon.appiconset/AppIcon.png site/icon.png
sips -z 57 57 site/icon.png --out site/icon57.png >/dev/null 2>&1 || cp site/icon.png site/icon57.png
touch site/.nojekyll

# Versionsinfo für die Update-Prüfung in der App
python3 - "$VERSION" "$BUILD" "$DATE" "$NOTES" > site/version.json <<'PY'
import json, sys
v, b, d, n = sys.argv[1:5]
print(json.dumps({"version": v, "build": int(b), "date": d, "notes": n}, ensure_ascii=False))
PY

cat > site/manifest.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key><string>software-package</string>
          <key>url</key><string>${BASE_URL}/AkkuTemp.ipa?b=${BUILD}</string>
        </dict>
        <dict>
          <key>kind</key><string>display-image</string>
          <key>url</key><string>${BASE_URL}/icon57.png</string>
        </dict>
        <dict>
          <key>kind</key><string>full-size-image</string>
          <key>url</key><string>${BASE_URL}/icon.png</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key><string>${APP_ID}</string>
        <key>bundle-version</key><string>${BUILD}</string>
        <key>kind</key><string>software</string>
        <key>title</key><string>AkkuTemp</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
EOF

# Manifest-URL URL-kodiert übergeben (sonst ignoriert iOS den Link teilweise)
MANIFEST_ENC=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1], safe=''))" "${BASE_URL}/manifest.plist")
INSTALL_URL="itms-services://?action=download-manifest&amp;url=${MANIFEST_ENC}"

cat > site/index.html <<EOF
<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>AkkuTemp installieren</title>
<link rel="apple-touch-icon" href="icon.png">
<style>
  body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;background:linear-gradient(160deg,#151a45,#2d2160);color:#fff;min-height:100vh;display:flex;align-items:center;justify-content:center}
  .card{max-width:420px;margin:24px;padding:28px;background:rgba(255,255,255,.08);border-radius:28px;text-align:center;box-shadow:0 10px 40px rgba(0,0,0,.35)}
  img{width:120px;height:120px;border-radius:27px;box-shadow:0 6px 20px rgba(0,0,0,.4)}
  h1{margin:16px 0 4px;font-size:28px}
  .meta{opacity:.7;font-size:14px;margin-bottom:22px}
  a.btn{display:block;background:#ff7a2f;color:#fff;text-decoration:none;font-weight:700;font-size:19px;padding:16px;border-radius:16px}
  a.btn:active{opacity:.8}
  ol{text-align:left;font-size:14px;line-height:1.5;opacity:.9;padding-left:20px}
  .small{font-size:12px;opacity:.6;margin-top:18px}
  a.link{color:#ffc29e}
</style>
</head>
<body>
<div class="card">
  <img src="icon.png" alt="AkkuTemp">
  <h1>AkkuTemp</h1>
  <div class="meta">Version ${VERSION} (Build ${BUILD}) · ${DATE}</div>
  <a class="btn" href="${INSTALL_URL}">Auf iPhone installieren</a>
  <ol>
    <li>Diese Seite in <b>Safari</b> auf dem iPhone öffnen.</li>
    <li>„Auf iPhone installieren“ tippen › „Installieren“ bestätigen.</li>
    <li>Die App erscheint auf dem Homescreen (Download läuft im Hintergrund).</li>
    <li>Falls iOS „Entwicklermodus erforderlich“ meldet: Einstellungen › Datenschutz &amp; Sicherheit › Entwicklermodus › Ein › Neustart.</li>
  </ol>
  <p class="small">Installierbar nur auf registrierten Geräten. Gültig ca. 1 Jahr.<br>
  Alternative: <a class="link" href="AkkuTemp.ipa">IPA herunterladen</a></p>
</div>
</body>
</html>
EOF

echo "Installationsseite: ${BASE_URL}/"
echo "### 📲 Installieren: ${BASE_URL}/" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
ls -la site
