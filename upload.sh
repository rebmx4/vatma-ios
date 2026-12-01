#!/usr/bin/env bash
set -euo pipefail
umask 077

project="$RUNNER_TEMP/BFA7Bridge/BFA7Bridge.xcodeproj"
archive="$RUNNER_TEMP/BFA7Bridge.xcarchive"
app_bundle="$archive/Products/Applications/BFA7Bridge.app"
options="$RUNNER_TEMP/bfa7-export.plist"
key="$RUNNER_TEMP/AuthKey_${APP_STORE_CONNECT_KEY_IDENTIFIER}.p8"
trap 'rm -f "$key"' EXIT

app_version="$(sed -n "1p" "$RUNNER_TEMP/bfa7-testflight-version")"
build_number="$(sed -n "2p" "$RUNNER_TEMP/bfa7-testflight-version")"
[[ "$app_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build_number" =~ ^[0-9]+$ ]]
export APP_VERSION="$app_version" BUILD_NUMBER="$build_number"

xcodebuild -help > "$RUNNER_TEMP/bfa7-xcode-help" 2>&1 || true
grep -q testFlightInternalTestingOnly "$RUNNER_TEMP/bfa7-xcode-help"
python3 -B store.py enable-hotspot
python3 -B store.py enable-wifi-info
keychain initialize
export CERTIFICATE_PRIVATE_KEY
CERTIFICATE_PRIVATE_KEY="$(python3 -B -c 'import base64, os, sys; sys.stdout.buffer.write(base64.b64decode(os.environ["CERT_KEY_B64"], validate=True))')"
bundle_id="$(python3 -B -c 'from prepare import BUNDLE_ID; print(BUNDLE_ID)')"
app-store-connect fetch-signing-files "$bundle_id" --type IOS_APP_STORE --create
unset CERTIFICATE_PRIVATE_KEY CERT_KEY_B64
keychain add-certificates
xcode-project use-profiles --project "$project" --export-options-plist "$options"

xcodebuild archive -project "$project" -scheme BFA7Bridge -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$archive" \
  -derivedDataPath "$RUNNER_TEMP/bfa7-derived-data" \
  "MARKETING_VERSION=$app_version" "CURRENT_PROJECT_VERSION=$build_number"
codesign --verify --deep --strict "$app_bundle"
codesign -d --entitlements :- "$app_bundle" > "$RUNNER_TEMP/bfa7-signed-entitlements.plist"
python3 -B - "$app_bundle" "$options" "$key" "$RUNNER_TEMP/bfa7-signed-entitlements.plist" <<'PY'
import os
import plistlib
import sys
from pathlib import Path

from prepare import BUNDLE_ID, DISPLAY_NAME, HOTSPOT_ENTITLEMENT

bundle, options_path, key_path, entitlement_path = map(Path, sys.argv[1:])
info = plistlib.loads((bundle / "Info.plist").read_bytes())
assert info["CFBundleIdentifier"] == BUNDLE_ID
assert info["CFBundleDisplayName"] == DISPLAY_NAME
assert info["CFBundleShortVersionString"] == os.environ["APP_VERSION"]
assert info["CFBundleVersion"] == os.environ["BUILD_NUMBER"]
assert info["ITSAppUsesNonExemptEncryption"] is False
assert int(info["DTSDKName"].removeprefix("iphoneos").split(".")[0]) >= 26
entitlements = plistlib.loads(entitlement_path.read_bytes())
assert entitlements[HOTSPOT_ENTITLEMENT] is True
assert entitlements["com.apple.developer.networking.wifi-info"] is True
assert info["MWDAT"]["AppLinkURLScheme"] == "gaga-meta-dat://"
for framework in ("MWDATCore", "MWDATCamera"):
    assert (bundle / "Frameworks" / f"{framework}.framework" / framework).is_file()
assert (bundle / "PrivacyInfo.xcprivacy").is_file()
options = plistlib.loads(options_path.read_bytes())
options.update(method="app-store-connect", destination="upload",
               testFlightInternalTestingOnly=os.environ.get("GAGA_TESTFLIGHT_INTERNAL_ONLY") == "1",
               manageAppVersionAndBuildNumber=False)
options_path.write_bytes(plistlib.dumps(options))
key_path.write_text(os.environ["APP_STORE_CONNECT_PRIVATE_KEY"].strip().replace("\\n", "\n") + "\n",
                    encoding="utf-8")
print(f"Verified signed archive {BUNDLE_ID} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")
PY

xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
  -exportPath "$RUNNER_TEMP/bfa7-upload" -allowProvisioningUpdates \
  -authenticationKeyPath "$key" -authenticationKeyID "$APP_STORE_CONNECT_KEY_IDENTIFIER" \
  -authenticationKeyIssuerID "$APP_STORE_CONNECT_ISSUER_ID"
echo "Xcode delivered the TestFlight archive to Apple."
