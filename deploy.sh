#!/bin/bash
set -euo pipefail

# BarnHub - Local TestFlight Deploy
#
# Options: see usage() below, or ./deploy.sh --help.
#
# Uploads are serial with a 60s gap between each to avoid Apple's CDN
# rejecting concurrent uploads from the same API key.

usage() {
    cat <<'USAGE'
Usage: ./deploy.sh [--skip-tests] [--ios] [--macos] [--watch] [--all]

  (no platform flag)  every platform the project has a scheme for
  --ios / --macos / --watch   that platform only (flags combine)
  --all               every available platform (same as the default)
  --skip-tests        don't run ./scripts/test.sh first
  -h, --help          show this help and exit

Needs .env (see .env.example) and a clean git working tree.
USAGE
}

SKIP_TESTS=false
BUILD_IOS=false
BUILD_MACOS=false
BUILD_WATCH=false
EXPLICIT_IOS=false
EXPLICIT_MACOS=false
EXPLICIT_WATCH=false
FAN_OUT=false
for arg in "$@"; do
    case "$arg" in
        --skip-tests) SKIP_TESTS=true ;;
        --ios)   EXPLICIT_IOS=true ;;
        --macos) EXPLICIT_MACOS=true ;;
        --watch) EXPLICIT_WATCH=true ;;
        --all)   FAN_OUT=true ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo "❌ Unknown option: $arg" >&2
            usage >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Only committed code ships, and the build-bump commit holds only the bump.
GIT_CHANGES=$(git status --porcelain --untracked-files=normal)
if [ -n "$GIT_CHANGES" ]; then
    echo "❌ The git working tree isn't clean. Commit or stash these changes first:"
    echo "$GIT_CHANGES"
    exit 1
fi

if [ -f .env ]; then
    set -a
    source .env
    set +a
else
    echo "❌ .env file not found. Copy .env.example to .env and fill in values."
    exit 1
fi

KEY_PATH="$APPSTORE_API_PRIVATE_KEY_PATH"
if [ ! -f "$KEY_PATH" ]; then
    echo "❌ API key not found at: $KEY_PATH"
    exit 1
fi

# altool only looks in ~/.private_keys/ for the API key — symlink it in.
mkdir -p ~/.private_keys
KEY_FILENAME="AuthKey_${APPSTORE_API_KEY_ID}.p8"
if [ ! -f ~/.private_keys/"$KEY_FILENAME" ]; then
    ln -sf "$KEY_PATH" ~/.private_keys/"$KEY_FILENAME"
    echo "🔑 Symlinked API key to ~/.private_keys/"
fi

PROJECT="BarnHub.xcodeproj"
BUILD_DIR="$SCRIPT_DIR/build"

# Scheme names
SCHEME_IOS="BarnHub"
SCHEME_MACOS="BarnHub macOS"
SCHEME_WATCH="BarnHub watchOS"
SCHEME_TEST="BarnHub"
TEST_BUNDLE="BarnHubTests"
APP_NAME="BarnHub"

# Detect available schemes for platform fan-out.
AVAILABLE_SCHEMES=$(xcodebuild -project "$PROJECT" -list 2>/dev/null || true)
has_scheme() { grep -qxE "[[:space:]]*$1" <<< "$AVAILABLE_SCHEMES"; }

HAS_IOS=false;   has_scheme "$SCHEME_IOS"   && HAS_IOS=true
HAS_MACOS=false; has_scheme "$SCHEME_MACOS" && HAS_MACOS=true
HAS_WATCH=false; has_scheme "$SCHEME_WATCH" && HAS_WATCH=true

if ! $EXPLICIT_IOS && ! $EXPLICIT_MACOS && ! $EXPLICIT_WATCH && ! $FAN_OUT; then
    FAN_OUT=true
fi
if $FAN_OUT; then
    $HAS_IOS   && BUILD_IOS=true
    $HAS_MACOS && BUILD_MACOS=true
    $HAS_WATCH && BUILD_WATCH=true
fi
if $EXPLICIT_IOS;   then $HAS_IOS   || { echo "❌ iOS scheme '$SCHEME_IOS' not found";     exit 1; }; BUILD_IOS=true;   fi
if $EXPLICIT_MACOS; then $HAS_MACOS || { echo "❌ macOS scheme '$SCHEME_MACOS' not found"; exit 1; }; BUILD_MACOS=true; fi
if $EXPLICIT_WATCH; then $HAS_WATCH || { echo "❌ watchOS scheme '$SCHEME_WATCH' not found"; exit 1; }; BUILD_WATCH=true; fi

if ! $BUILD_IOS && ! $BUILD_MACOS && ! $BUILD_WATCH; then
    echo "❌ No platforms to build."
    exit 1
fi

MSG="🎯 Deploying to:"
if $BUILD_IOS;   then MSG="$MSG iOS";     fi
if $BUILD_MACOS; then MSG="$MSG macOS";   fi
if $BUILD_WATCH; then MSG="$MSG watchOS"; fi
echo "$MSG"

if ! $SKIP_TESTS; then
    # Unit tests, as in CI. The UI screen walk is a rare audit (./scripts/test.sh --all).
    echo "🧪 Running tests (./scripts/test.sh)..."
    if ! ./scripts/test.sh; then
        echo "❌ Tests failed; not deploying. Results are in .build/test-results/."
        exit 1
    fi
    echo "✅ Tests passed"
fi

# Auto-increment build number. Snapshot the file first so we can roll back
# on any failure and not permanently consume a build # that never shipped.
ORIG_PBXPROJ=$(mktemp)
cp "$PROJECT/project.pbxproj" "$ORIG_PBXPROJ"

DEPLOY_SUCCESS=false
UPLOADED_ONE=false
cleanup() {
    if [ "$DEPLOY_SUCCESS" = "false" ]; then
        if [ "$UPLOADED_ONE" = "false" ]; then
            echo "↩️  Rolling back build number bump (nothing was uploaded)..."
            cp "$ORIG_PBXPROJ" "$PROJECT/project.pbxproj" 2>/dev/null || true
        else
            # App Store Connect won't accept this number again for that platform.
            echo "⚠️  Deploy did not complete, but build $NEW_BUILD was already uploaded for at least one platform."
            echo "⚠️  Keeping build $NEW_BUILD in $PROJECT/project.pbxproj (not rolled back). Commit it before deploying again:"
            echo "    git commit -m \"build: bump to build $NEW_BUILD\" -- $PROJECT/project.pbxproj"
        fi
    fi
    rm -rf "$BUILD_DIR"
    rm -f "$ORIG_PBXPROJ"
}
trap cleanup EXIT

CURRENT_BUILD=$(grep -m1 'CURRENT_PROJECT_VERSION = ' "$PROJECT/project.pbxproj" | awk '{print $3}' | tr -d ';')
NEW_BUILD=$((CURRENT_BUILD + 1))
echo "📦 Build number: $CURRENT_BUILD → $NEW_BUILD"
/usr/bin/sed -i '' "s/CURRENT_PROJECT_VERSION = ${CURRENT_BUILD};/CURRENT_PROJECT_VERSION = ${NEW_BUILD};/g" "$PROJECT/project.pbxproj"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

EXPORT_PLIST="$BUILD_DIR/exportOptions.plist"
cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
</dict>
</plist>
EOF

# altool exits 0 even when uploads fail — grep the log for definitive failure
# banners. Do NOT grep plain "ERROR: " — altool logs transient multipart retry
# events ("WILL RETRY PART N. Checksums do not match." / "The network
# connection was lost.") that Apple's uploader recovers from internally.
FAIL_MARKERS="UPLOAD FAILED|Validation failed \(|ERROR ITMS-|product-errors"

inter_upload_delay() {
    if $UPLOADED_ONE; then
        echo "⏳ Waiting 60s before next upload to avoid Apple CDN contention..."
        sleep 60
    fi
}

# Read-only check of the exported IPA before upload. Containers are read from
# the project's entitlements file, so it stays the only place they're declared.
# Every failure returns explicitly: `set -e` is off in a function called with ||.
verify_ios_ipa() {
    local ipa="$1" source_entitlements="$2" work="$3"
    local app="$work/Payload/${APP_NAME}.app" signed="$work/signed.entitlements"
    local plistbuddy=/usr/libexec/PlistBuddy
    local containers="com.apple.developer.icloud-container-identifiers"
    local entitlements aps container actual i j found

    rm -rf "$work" && mkdir -p "$work" || return 1
    unzip -q "$ipa" -d "$work" || { echo "❌ Could not unpack $ipa"; return 1; }
    codesign --verify --strict --deep "$app" || { echo "❌ Code signature of the exported app is invalid"; return 1; }
    # Captured, not piped to grep -q: under pipefail an early exit can SIGPIPE codesign.
    entitlements=$(codesign -d --entitlements - --xml "$app" 2>/dev/null) \
        || { echo "❌ Could not read the exported app's entitlements"; return 1; }
    printf '%s\n' "$entitlements" > "$signed"

    aps=$("$plistbuddy" -c "Print :aps-environment" "$signed" 2>/dev/null) || aps=""
    if [ "$aps" != "production" ]; then
        echo "❌ Exported app's aps-environment is '${aps:-missing}', expected 'production'"
        return 1
    fi

    i=0
    while container=$("$plistbuddy" -c "Print :$containers:$i" "$source_entitlements" 2>/dev/null); do
        found=false
        j=0
        while actual=$("$plistbuddy" -c "Print :$containers:$j" "$signed" 2>/dev/null); do
            [ "$actual" = "$container" ] && found=true
            j=$((j + 1))
        done
        $found || { echo "❌ Exported app is missing the CloudKit container $container"; return 1; }
        i=$((i + 1))
    done
    [ "$i" -gt 0 ] || { echo "❌ No CloudKit containers declared in $source_entitlements"; return 1; }
}

# --- iOS ---
if $BUILD_IOS; then
    ARCHIVE_IOS="$BUILD_DIR/${APP_NAME}_iOS.xcarchive"
    EXPORT_IOS="$BUILD_DIR/export_ios"

    echo "📦 Archiving iOS..."
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME_IOS" \
        -configuration Release \
        -destination 'generic/platform=iOS' \
        -archivePath "$ARCHIVE_IOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ iOS archive complete"

    echo "📤 Exporting iOS IPA..."
    xcodebuild -exportArchive \
        -archivePath "$ARCHIVE_IOS" \
        -exportOptionsPlist "$EXPORT_PLIST" \
        -exportPath "$EXPORT_IOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet

    IPA_PATH="$EXPORT_IOS/${APP_NAME}.ipa"
    if [ ! -f "$IPA_PATH" ]; then
        echo "❌ iOS IPA not found at $IPA_PATH"
        ls -la "$EXPORT_IOS/"
        exit 1
    fi

    echo "🔎 Verifying the exported IPA..."
    verify_ios_ipa "$IPA_PATH" "BarnHub/BarnHub.entitlements" "$BUILD_DIR/verify_ios" || exit 1
    echo "✅ Signature, CloudKit container and production APS entitlements verified"

    inter_upload_delay
    echo "🚀 Uploading iOS to TestFlight..."
    IOS_UPLOAD_LOG="$BUILD_DIR/ios_upload.log"
    set +e
    xcrun altool --upload-app \
        --file "$IPA_PATH" \
        --type ios \
        --apiKey "$APPSTORE_API_KEY_ID" \
        --apiIssuer "$APPSTORE_ISSUER_ID" 2>&1 | tee "$IOS_UPLOAD_LOG"
    IOS_UPLOAD_STATUS=${PIPESTATUS[0]}
    set -e
    if [ "$IOS_UPLOAD_STATUS" -ne 0 ] || grep -qE "$FAIL_MARKERS" "$IOS_UPLOAD_LOG"; then
        echo "❌ iOS upload failed — see errors above"
        exit 1
    fi
    echo "✅ iOS upload complete!"
    UPLOADED_ONE=true
fi

# --- macOS ---
if $BUILD_MACOS; then
    ARCHIVE_MACOS="$BUILD_DIR/${APP_NAME}_macOS.xcarchive"
    EXPORT_MACOS="$BUILD_DIR/export_macos"

    echo "📦 Archiving macOS..."
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME_MACOS" \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -archivePath "$ARCHIVE_MACOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ macOS archive complete"

    echo "📤 Exporting macOS pkg..."
    xcodebuild -exportArchive \
        -archivePath "$ARCHIVE_MACOS" \
        -exportOptionsPlist "$EXPORT_PLIST" \
        -exportPath "$EXPORT_MACOS" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet

    PKG_PATH=$(find "$EXPORT_MACOS" -name "*.pkg" | head -1)
    if [ -z "$PKG_PATH" ]; then
        echo "❌ macOS package not found in $EXPORT_MACOS"
        ls -la "$EXPORT_MACOS/"
        exit 1
    fi

    inter_upload_delay
    echo "🚀 Uploading macOS to TestFlight..."
    MACOS_UPLOAD_LOG="$BUILD_DIR/macos_upload.log"
    set +e
    xcrun altool --upload-app \
        --file "$PKG_PATH" \
        --type macos \
        --apiKey "$APPSTORE_API_KEY_ID" \
        --apiIssuer "$APPSTORE_ISSUER_ID" 2>&1 | tee "$MACOS_UPLOAD_LOG"
    MACOS_UPLOAD_STATUS=${PIPESTATUS[0]}
    set -e
    if [ "$MACOS_UPLOAD_STATUS" -ne 0 ] || grep -qE "$FAIL_MARKERS" "$MACOS_UPLOAD_LOG"; then
        echo "❌ macOS upload failed — see errors above"
        exit 1
    fi
    echo "✅ macOS upload complete!"
    UPLOADED_ONE=true
fi

# --- watchOS (standalone) ---
if $BUILD_WATCH; then
    ARCHIVE_WATCH="$BUILD_DIR/${APP_NAME}_watchOS.xcarchive"
    EXPORT_WATCH="$BUILD_DIR/export_watchos"

    echo "📦 Archiving watchOS..."
    xcodebuild archive \
        -project "$PROJECT" \
        -scheme "$SCHEME_WATCH" \
        -configuration Release \
        -destination 'generic/platform=watchOS' \
        -archivePath "$ARCHIVE_WATCH" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet
    echo "✅ watchOS archive complete"

    echo "📤 Exporting watchOS IPA..."
    xcodebuild -exportArchive \
        -archivePath "$ARCHIVE_WATCH" \
        -exportOptionsPlist "$EXPORT_PLIST" \
        -exportPath "$EXPORT_WATCH" \
        -allowProvisioningUpdates \
        -authenticationKeyPath "$KEY_PATH" \
        -authenticationKeyID "$APPSTORE_API_KEY_ID" \
        -authenticationKeyIssuerID "$APPSTORE_ISSUER_ID" \
        -quiet

    WATCH_IPA=$(find "$EXPORT_WATCH" -name "*.ipa" | head -1)
    if [ -z "$WATCH_IPA" ]; then
        echo "❌ watchOS IPA not found in $EXPORT_WATCH"
        ls -la "$EXPORT_WATCH/"
        exit 1
    fi

    inter_upload_delay
    echo "🚀 Uploading watchOS to TestFlight..."
    WATCH_UPLOAD_LOG="$BUILD_DIR/watch_upload.log"
    set +e
    # altool --type for standalone watchOS is still "ios" (Apple types: ios, macos, appletvos, visionos)
    xcrun altool --upload-app \
        --file "$WATCH_IPA" \
        --type ios \
        --apiKey "$APPSTORE_API_KEY_ID" \
        --apiIssuer "$APPSTORE_ISSUER_ID" 2>&1 | tee "$WATCH_UPLOAD_LOG"
    WATCH_UPLOAD_STATUS=${PIPESTATUS[0]}
    set -e
    if [ "$WATCH_UPLOAD_STATUS" -ne 0 ] || grep -qE "$FAIL_MARKERS" "$WATCH_UPLOAD_LOG"; then
        echo "❌ watchOS upload failed — see errors above"
        exit 1
    fi
    echo "✅ watchOS upload complete!"
    UPLOADED_ONE=true
fi

echo "✅ Build $NEW_BUILD submitted to TestFlight."
echo "🔗 https://appstoreconnect.apple.com/apps/6760518680/testflight"

# Commit the build-number bump only after every upload succeeds, so a failed
# deploy doesn't leave a consumed build number on main.
git commit -m "build: bump to build $NEW_BUILD" -- "$PROJECT/project.pbxproj"
DEPLOY_SUCCESS=true
echo "📝 Committed build number bump"
