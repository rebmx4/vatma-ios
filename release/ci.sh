#!/usr/bin/env bash
set -euo pipefail

task_root="${CM_BUILD_DIR:?Codemagic build directory is required}"
cd "$task_root"
export TMPDIR="$task_root/.cache/tmp"
export PIP_CACHE_DIR="$task_root/.cache/pip"
export PYTHONPYCACHEPREFIX="$task_root/.cache/python"
export PYTHONDONTWRITEBYTECODE=1
export HOMEBREW_CACHE="$task_root/.cache/homebrew"
export HOMEBREW_LOGS="$task_root/.cache/homebrew-logs"
export HOMEBREW_TEMP="$task_root/.cache/tmp"
mkdir -p "$TMPDIR" "$task_root/out"

require_verified_revision() {
  test -n "${ATMA_VERIFIED_COMMIT:-}"
  test "$ATMA_VERIFIED_COMMIT" = "$(git rev-parse HEAD)" || {
    echo 'verified_commit must equal the successfully tested HEAD revision' >&2
    return 1
  }
}

export_screenshots() {
  for device in iphone ipad; do
    result="$task_root/out/ATMA-$device.xcresult"
    if [[ -d "$result" ]]; then
      xcrun xcresulttool export attachments --path "$result" \
        --output-path "$task_root/out/screenshots/$device" || true
    fi
  done
}

capture_ui_diagnostics() {
  [[ -n "${simulator:-}" && -n "${device:-}" ]] || return 0
  local diagnostic_log="$task_root/out/runtime-$device.log"
  if [[ ! -s "$diagnostic_log" ]]; then
    xcrun simctl spawn "$simulator" log show --last 5m --style compact \
      --predicate 'process == "ATMA" OR process BEGINSWITH "com.apple.WebKit"' > "$diagnostic_log" 2>&1 || true
  fi
}

case "${1:?Expected gate, prepare, smoke or archive}" in
  gate)
    require_verified_revision
    ;;
  prepare)
    mkdir -p "$task_root/.cache/resource-tests"
    xcrun swiftc -O -swift-version 5 -module-cache-path "$task_root/.cache/swift-module-cache" \
      BrowserNative/BrowserSecurity.swift BrowserNative/LocalUIServer.swift tests/ui_resources.swift \
      -o "$task_root/.cache/resource-tests/ui-resources"
    "$task_root/.cache/resource-tests/ui-resources"
    python3 -B -m unittest discover -s tests -v
    node --test tests/*.test.mjs
    python3 -B release/store_assets.py --check
    python3 -B release/validate.py --report out/source-validation.json
    for script in BrowserUI/*.js BrowserUI/assets/*.js BrowserUI/assets/*.mjs; do
      [[ ! -f "$script" ]] || node --check "$script"
    done
    if ! command -v xcodegen >/dev/null; then brew install xcodegen; fi
    xcodegen --version | tee out/xcodegen-version.log
    xcodebuild -version | tee out/xcode-version.log
    xcodegen generate --spec project.yml
    xcodebuild -list -project ATMA.xcodeproj > out/project-targets.log
    plutil -lint BrowserResources/Info.plist BrowserResources/PrivacyInfo.xcprivacy
    plutil -lint BrowserResources/*.lproj/InfoPlist.strings
    ;;
  smoke)
    test -d ATMA.xcodeproj
    scope="${ATMA_TEST_SCOPE:-full}"
    case "$scope" in full|shortcut-rename|browser-fixes) ;; *) echo "Unknown test scope: $scope" >&2; exit 1 ;; esac
    printf '{"scope":"%s"}\n' "$scope" > out/native-test-scope.json
    if [[ "$scope" != browser-fixes ]]; then trap 'capture_ui_diagnostics; export_screenshots' EXIT; fi
    simulator_sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"
    xcrun simctl list devices available -j | python3 -B release/simulators.py --ios-version "$simulator_sdk" > out/simulators.json
    for device in ipad iphone; do
      simulator="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' out/simulators.json "$device")"
      xcrun simctl boot "$simulator" 2>/dev/null || true
      xcrun simctl bootstatus "$simulator" -b
      # macOS Bash 3.2 treats an empty array as unset under nounset.
      # Keep the command nonempty so iPhone tests cannot be skipped at expansion.
      simulator_settings=(-project ATMA.xcodeproj -scheme ATMA -configuration Release
        -destination "platform=iOS Simulator,id=$simulator"
        -derivedDataPath "$task_root/.cache/derived-simulator"
        -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES)
      test_command=(xcodebuild test "${simulator_settings[@]}" -resultBundlePath "$task_root/out/ATMA-$device.xcresult")
      if [[ "$scope" = shortcut-rename ]]; then
        test_command+=(
          -only-testing:BrowserNativeTests/BrowserPrivateDesktopTests/testShortcutRenameUsesFocusedFieldAndPersistsToDesktop
          -only-testing:BrowserNativeUITests/BrowserPrivacyUITests/testRenameShortcutFromHome
        )
      elif [[ "$scope" = browser-fixes ]]; then
        if [[ "$device" = ipad ]]; then
          xcodebuild build-for-testing "${simulator_settings[@]}" 2>&1 | tee "$task_root/out/build-simulator-tests.log"
        fi
        test_command[1]=test-without-building
        test_command+=(
          -only-testing:BrowserNativeTests/BrowserContentBlockerTests/testBundledContentRulesCompile
          -only-testing:BrowserNativeTests/BrowserPreviewCompletionTests
          -only-testing:BrowserNativeTests/BrowserLocalizationTests
          -only-testing:BrowserNativeTests/BrowserMediaTests
          -only-testing:BrowserNativeTests/BrowserPiPComparisonTests
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPiPComparisonModesRunIsolatedPlayers
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testYouTubeFullscreenPiPGuardCanBeRolledBack
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPiPComparisonRejectsPrivateAndMalformedRequests
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPiPComparisonClosesWithoutChangingTheActiveTab
          -only-testing:BrowserNativeTests/BrowserPrivateNavigationTests/testShortcutToolbarNeedsSustainedScrollAndIgnoresOverscroll
          -only-testing:BrowserNativeTests/BrowserAppearanceTests
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testWebsiteScrollsUnderIslandAndCanExpandAgain
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPlaybackContinuesAcrossPeriodicNativeMediaStateReports
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPiPTraceDoesNotReplacePlaybackStateOrAcceptArbitraryPageData
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testDelayedPiPDismissalDoesNotKeepThePlayingVideoReserved
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPiPReturnsToInlineWithoutLeaveWhenWebKitKeepsTheOldOwner
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testPassiveInterruptionNoticeDoesNotManufactureAJavaScriptPause
          -only-testing:BrowserNativeTests/BrowserRenderingTests/testLeavingAnInlineVideoStopsItAndRejectsAnAutomaticRestart
          -only-testing:BrowserNativeTests/BrowserPrivacyTests/testPrivateDesktopHasSeparateTabsAndWebsiteDataInBothModes
        )
      elif [[ "$device" = ipad ]]; then
        test_command+=(-only-testing:BrowserNativeUITests)
      fi
      "${test_command[@]}" 2>&1 | tee "$task_root/out/test-$device.log"
      if [[ "$scope" = shortcut-rename ]]; then
        for name in testShortcutRenameUsesFocusedFieldAndPersistsToDesktop testRenameShortcutFromHome; do
          grep -Eq "Test Case .*${name}.* passed" "$task_root/out/test-$device.log" || { echo "Missing passing test: $name" >&2; exit 1; }
        done
      elif [[ "$scope" = browser-fixes ]]; then
        for name in testBundledContentRulesCompile testPrivateDesktopPreviewsStayInMemoryAndAreHiddenOnExit testIncognitoPreviewsNeverUseDiskInEitherWorkspace testPrivateDesktopHasSeparateTabsAndWebsiteDataInBothModes \
          testGlassPreservesTheExistingSystemAndExplicitThemeChoices testWebsiteScrollsUnderIslandAndCanExpandAgain testShortcutToolbarNeedsSustainedScrollAndIgnoresOverscroll \
          testBrowserChromeReservesWebsiteMenuSpaceWhileKeepingThePageBehindGlass testFullscreenAndPiPRequestsShareThePlaybackHandoff \
          testDelayedPiPDismissalDoesNotKeepThePlayingVideoReserved testPiPReturnsToInlineWithoutLeaveWhenWebKitKeepsTheOldOwner \
          testYouTubeNavigationScope testWatchURLDropsUnrelatedData testPiPComparisonModesRunIsolatedPlayers \
          testYouTubeFullscreenPiPGuardCanBeRolledBack \
          testPiPComparisonRejectsPrivateAndMalformedRequests testPiPComparisonClosesWithoutChangingTheActiveTab \
          testPlaybackContinuesAcrossPeriodicNativeMediaStateReports testPiPTraceDoesNotReplacePlaybackStateOrAcceptArbitraryPageData testPassiveInterruptionNoticeDoesNotManufactureAJavaScriptPause testLeavingAnInlineVideoStopsItAndRejectsAnAutomaticRestart; do
          # Concurrent simulator output can split a line. Check XCTest's result
          # bundle for the exact test and its status if the text match fails.
          if ! grep -Eq "Test Case .*${name}.* passed" "$task_root/out/test-$device.log"; then
            xcrun xcresulttool get test-results tests --path "$task_root/out/ATMA-$device.xcresult" |
              python3 -c '
import json, sys
def passed(nodes, name):
    for item in nodes:
        if item.get("nodeType") == "Test Case" and item.get("name", "").removesuffix("()") == name and item.get("result") == "Passed":
            return True
        if passed(item.get("children", []), name):
            return True
    return False
if not passed(json.load(sys.stdin)["testNodes"], sys.argv[1]):
    sys.exit("Missing passing test: " + sys.argv[1])
' "$name"
          fi
        done
      fi
      if [[ "$scope" != browser-fixes ]]; then
        capture_ui_diagnostics
        xcrun simctl io "$simulator" screenshot "$task_root/out/$device-final.png"
      fi
      xcrun simctl shutdown "$simulator"
    done
    git rev-parse HEAD > out/verified-commit.txt
    ;;
  archive|device-test-archive)
    if [[ "$1" = archive ]]; then
      require_verified_revision
    else
      [[ "${ATMA_DEVICE_TEST_REVISION:-}" =~ ^[a-f0-9]{40}$ ]]
      test "$ATMA_DEVICE_TEST_REVISION" = "$(git rev-parse HEAD)"
      echo 'Building a TestFlight candidate for manual testing on device.'
    fi
    test -d ATMA.xcodeproj
    python3 -B release/validate.py --report out/prearchive-validation.json
    PYTHONPATH=release python3 -B -c 'import plistlib, validate; validate.validate_google_sign_in(plistlib.load(open("BrowserResources/Info.plist", "rb")), required=True)'
    mkdir -p .cache/signing .cache/export
    cleanup_signing() { rm -f "$task_root/.cache/signing/distribution-key.pem"; }
    trap cleanup_signing EXIT
    python3 - <<'PY'
from pathlib import Path
import base64, os
destination = Path(os.environ['CM_BUILD_DIR']) / '.cache/signing/distribution-key.pem'
destination.write_bytes(base64.b64decode(os.environ['CERT_KEY_B64'], validate=True))
destination.chmod(0o600)
PY
    keychain initialize
    export CERTIFICATE_PRIVATE_KEY
    CERTIFICATE_PRIVATE_KEY="$(cat .cache/signing/distribution-key.pem)"
    bundle_id="$(python3 -B release/app_identity.py bundle-id)"
    app_store_id="$(python3 -B release/app_identity.py app-id)"
    app-store-connect fetch-signing-files "$bundle_id" --type IOS_APP_STORE --create
    keychain add-certificates
    xcode-project use-profiles --project ATMA.xcodeproj \
      --export-options-plist "$task_root/.cache/signing/export.plist"
    latest_build="$(app-store-connect get-latest-testflight-build-number "$app_store_id")"
    # A new App Store record has no previous build; the CLI returns empty on a successful lookup.
    latest_build="${latest_build:-0}"
    [[ "$latest_build" =~ ^[0-9]+$ ]]
    next_build="$((latest_build + 1))"
    printf '%s\n' "$next_build" > out/build-number.txt
    xcodebuild archive -project ATMA.xcodeproj -scheme ATMA -configuration Release \
      -destination 'generic/platform=iOS' -archivePath "$task_root/out/ATMA.xcarchive" \
      -derivedDataPath "$task_root/.cache/derived-device" CURRENT_PROJECT_VERSION="$next_build" \
      2>&1 | tee out/device-archive.log
    app="$task_root/out/ATMA.xcarchive/Products/Applications/ATMA.app"
    codesign --verify --deep --strict "$app"
    codesign -d --entitlements :- "$app" > out/signed-entitlements.plist 2>out/codesign.log
    python3 -B release/verify_signing.py out/signed-entitlements.plist
    xcodebuild -exportArchive -archivePath "$task_root/out/ATMA.xcarchive" \
      -exportPath "$task_root/.cache/export" -exportOptionsPlist "$task_root/.cache/signing/export.plist" \
      2>&1 | tee out/export.log
    python3 -B release/verify_ipa.py .cache/export/ATMA.ipa --build "$next_build" | tee out/ipa-validation.json
    ditto -x -k .cache/export/ATMA.ipa .cache/export-check
    codesign --verify --deep --strict .cache/export-check/Payload/ATMA.app
    codesign -d --entitlements :- .cache/export-check/Payload/ATMA.app > out/exported-entitlements.plist 2>out/exported-codesign.log
    python3 -B release/verify_signing.py out/exported-entitlements.plist
    # Publishing sees only this directory, populated after every validation passed.
    mkdir -p out/ipa
    cp .cache/export/ATMA.ipa out/ipa/ATMA.ipa
    ;;
  *) echo 'Unknown standalone release stage' >&2; exit 2 ;;
esac
