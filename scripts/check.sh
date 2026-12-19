#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p .local
mode="$1"
shift
case "$mode" in
  core) result=0; swift test --scratch-path .local/core "$@" >.local/core.log 2>&1 || result=$?; grep -E "error:|warning:|failed|Executed .*tests" .local/core.log | head -30 | cut -c1-220; exit "$result" ;;
  sim|phone|wifi|test|uitest|smoke|all|specific|size16) ;;
  *) echo 'Use core, sim, phone, wifi, test, uitest, smoke, all, size16, specific' >&2; exit 64 ;;
esac
xcodegen generate --quiet
args=(-project Iris.xcodeproj -scheme Iris -clonedSourcePackagesDirPath .local/Packages -disablePackageRepositoryCache -derivedDataPath .local/Derived)
case "$mode" in
 phone) args+=(-configuration Release -destination 'generic/platform=iOS' IRIS_DEVICE_INFO=Config/Info.plist IRIS_DEVICE_ENTITLEMENTS= CODE_SIGNING_ALLOWED=NO build) ;;
 wifi) python3 scripts/wifi.py
       args+=(-configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build) ;;
 sim) args+=(-configuration Debug -destination 'generic/platform=iOS Simulator' ARCHS=arm64 build) ;;
 *) if [ "$mode" = size16 ]; then
      device=$(cat .local/simulator-16)
    else
      device=$(/usr/bin/python3 -B scripts/simulator.py)
    fi
    # Never let a UI test see personal logins from the preview app.
    args+=(-configuration Debug -destination "platform=iOS Simulator,id=$device" -testLanguage zh-Hans -testRegion CN -parallel-testing-enabled NO APP_IDENTIFIER=com.example.iris.sandbox test)
    if [ "$mode" = test ]; then args+=(-only-testing:IrisTests); fi
    if [ "$mode" = uitest ]; then args+=(-only-testing:IrisUITests); fi
    if [ "$mode" = size16 ]; then
      args+=(-only-testing:IrisUITests/UserJourney/testFirstRun -only-testing:IrisUITests/UserJourney/testLocalChat
             -only-testing:IrisUITests/UserJourney/testEnglishFirstRunAndSettings
             -only-testing:IrisUITests/UserJourney/testEnglishGlassesAndPrivateFrame
             -only-testing:IrisUITests/UserJourney/testBringReplyBackAndAttachOnce
             -only-testing:IrisUITests/UserJourney/testWearToolsAndSwitchTopicsWhileCameraStaysOn
             -only-testing:IrisUITests/UserJourney/testInterfaceLanguageRoundTrip
             -only-testing:IrisUITests/UserJourney/testAssistantHomeAndInputMenu
             -only-testing:IrisUITests/UserJourney/testSpeechModelsAndLocalTestEntry
             -only-testing:IrisUITests/UserJourney/testEnglishModelConsentOnlyOnExplicitTap)
    fi
    if [ "$mode" = smoke ]; then args+=(-only-testing:IrisUITests/UserJourney/testFirstRun); fi ;;
esac
log=".local/$mode.log"
result=0
xcodebuild "${args[@]}" "$@" >"$log" 2>&1 || result=$?
grep -E '^(/.*)?[^ ]*:[0-9]+:[0-9]+: (warning|error):|error:|warning:|Test Case .*failed|Executed .*tests|SUCCEEDED|\\*\\* .*FAILED' "$log" | grep -v 'AppIntents.framework' | cut -c1-330 | tail -45 || true
if [ $result -ne 0 ]; then tail -15 "$log" | cut -c1-320; exit "$result"; fi
if [ "$mode" = phone ] || [ "$mode" = wifi ]; then /usr/bin/python3 -B scripts/verify_product.py "$mode"; fi
if grep -q 'Publishing changes from within view updates' "$log"; then exit 1; fi
