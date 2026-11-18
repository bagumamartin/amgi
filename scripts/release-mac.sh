#!/bin/bash
# release-mac.sh — turn the repo into a signed, notarized, stapled DMG of
# the Mac app, and refresh the Sparkle appcast.
#
#   ./scripts/release-mac.sh                  # full pipeline incl. notarization
#   ./scripts/release-mac.sh --skip-notarize  # everything except notarize/staple/spctl
#   ./scripts/release-mac.sh --reuse-archive  # keep build/release/amgi.xcarchive, start at export
#
# Pipeline:
#   1. archive AmgiAppMac (Release)                       -> build/release/amgi.xcarchive
#   2. export with Developer ID (ExportOptions-mac.plist) -> build/release/export/Ijuka.app
#   3. verify codesign --deep --strict + hardened runtime on every nested binary
#   4. build + sign the DMG (app + /Applications symlink) -> build/release/Ijuka-<ver>.dmg
#   5. notarytool submit --wait, stapler staple, spctl check   (skipped with --skip-notarize)
#   6. Sparkle generate_appcast over build/release/releases  -> appcast.xml (EdDSA-signed)
#
# Everything lands in ONE fixed folder, build/release/ (gitignored), which is
# wiped at the start of each run — no timestamped accumulation.
#
# Prerequisites (owner, one-time):
#   - "Developer ID Application" certificate in the login keychain
#   - xcrun notarytool store-credentials ijuka-notary   (see CLAUDE.md "Mac release")
#   - Sparkle EdDSA private key in the login keychain (generate_keys)
#
# The script calls xcodebuild itself (archive/export are not "normal builds")
# and pins the one shared DerivedData, waiting for any other xcodebuild first.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PROJECT="$ROOT_DIR/AmgiApp/AmgiApp.xcodeproj"
SCHEME="AmgiAppMac"
DD="$HOME/Library/Developer/Xcode/DerivedData/AmgiApp-device"

RELEASE_DIR="$ROOT_DIR/build/release"
ARCHIVE="$RELEASE_DIR/amgi.xcarchive"
EXPORT_DIR="$RELEASE_DIR/export"
STAGE_DIR="$RELEASE_DIR/dmg-stage"
RELEASES_DIR="$RELEASE_DIR/releases"
SPARKLE_CLI_CACHE="$RELEASE_DIR/sparkle-cli"

NOTARY_PROFILE="${NOTARY_PROFILE:-ijuka-notary}"
SKIP_NOTARIZE=0
REUSE_ARCHIVE=0
for arg in "$@"; do
    case "$arg" in
        --skip-notarize) SKIP_NOTARIZE=1 ;;
        --reuse-archive) REUSE_ARCHIVE=1 ;;
        -h|--help)
            sed -n '2,30p' "$0"; exit 0 ;;
        *) echo "ERROR: unknown argument: $arg (supported: --skip-notarize, --reuse-archive)" >&2; exit 2 ;;
    esac
done

die() { echo "release-mac.sh: ERROR: $*" >&2; exit 1; }
log()  { echo "==> $*"; }

# --- Pre-flight -----------------------------------------------------------

free_gb="$(df -g /System/Volumes/Data | awk 'NR==2{print $4}')"
[ "$free_gb" -lt 6 ] && die "only ${free_gb}G free on /System/Volumes/Data (need >= 6G)"
log "disk free: ${free_gb}G"

# Never run two xcodebuilds at once (shared DerivedData).
while pgrep -qx xcodebuild; do
    log "another xcodebuild is running — waiting"
    sleep 5
done

[ -d "$PROJECT" ] || die "project not found at $PROJECT"
command -v hdiutil >/dev/null || die "hdiutil missing"
command -v xcrun >/dev/null || die "xcrun missing"

# --- Fixed output folder (wiped each run) ---------------------------------

if [ "$REUSE_ARCHIVE" -eq 1 ]; then
    [ -d "$ARCHIVE/Products/Applications/Ijuka.app" ] || die "--reuse-archive: no archive at $ARCHIVE"
    rm -rf "$EXPORT_DIR" "$STAGE_DIR" "$RELEASES_DIR" "$RELEASE_DIR"/*.dmg
    mkdir -p "$RELEASES_DIR"
    log "output folder: $RELEASE_DIR (archive kept)"
else
    rm -rf "$RELEASE_DIR"
    mkdir -p "$RELEASE_DIR" "$RELEASES_DIR"
    log "output folder: $RELEASE_DIR (wiped)"
fi

# --- 1. Archive -----------------------------------------------------------

if [ "$REUSE_ARCHIVE" -eq 0 ]; then
    log "archiving $SCHEME (Release, platform=macOS) → $ARCHIVE"
    xcodebuild -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration Release \
        -destination 'platform=macOS' \
        -archivePath "$ARCHIVE" \
        -derivedDataPath "$DD" \
        archive || die "xcodebuild archive failed"
    [ -d "$ARCHIVE/Products/Applications/Ijuka.app" ] || die "archive contains no Ijuka.app"
    # Export needs only the archive; the Release intermediates are several GB.
    rm -rf "$DD/Build/Intermediates.noindex/ArchiveIntermediates"
fi

# --- 2. Export with Developer ID ------------------------------------------

log "exporting with Developer ID (scripts/ExportOptions-mac.plist) → $EXPORT_DIR"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$SCRIPT_DIR/ExportOptions-mac.plist" \
    -exportPath "$EXPORT_DIR" \
    -allowProvisioningUpdates || die "xcodebuild -exportArchive failed"

APP="$EXPORT_DIR/Ijuka.app"
[ -d "$APP" ] || die "export produced no Ijuka.app at $APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")"
DMG="$RELEASE_DIR/Ijuka-${VERSION}.dmg"
log "version: MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD"

# --- 3. Verify codesign + hardened runtime on ALL nested code -------------

log "verifying codesign --deep --strict on $APP"
codesign --verify --deep --strict --verbose=2 "$APP" \
    || die "codesign --deep --strict failed on Ijuka.app"

log "checking hardened runtime on every nested Mach-O binary:"
nested_ok=0
while IFS= read -r -d '' macho; do
    codesign --verify --strict "$macho" 2>/dev/null \
        || die "codesign --verify --strict failed on $macho"
    # flags=0x10000(runtime) or e.g. 0x10002(adhoc,runtime) for Sparkle's
    # prebuilt binaries — any flags token containing "runtime" counts.
    flags="$(codesign -dvv "$macho" 2>&1 | grep -oE 'flags=0x[0-9a-f]+\([^)]*\)' | head -1)"
    case "$flags" in
        *runtime*)
            printf '    runtime OK: %-70s %s\n' "${macho#$APP/Contents/}" "$flags"
            nested_ok=$((nested_ok + 1)) ;;
        *)
            die "no hardened runtime flag on ${macho#$APP/Contents/} (flags: ${flags:-none})" ;;
    esac
done < <(find "$APP/Contents" -type f -print0 \
         | while IFS= read -r -d '' f; do
               file -b "$f" | grep -q 'Mach-O' && printf '%s\0' "$f"
           done)
[ "$nested_ok" -gt 0 ] || die "no Mach-O binaries found inside Ijuka.app"
log "codesign summary:"
codesign -dvv "$APP" 2>&1 | grep -E '^(Identifier|TeamIdentifier|Code Directory|Flags|Signature size)' || true

# --- 4. DMG ---------------------------------------------------------------

log "building DMG → $DMG"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -R "$APP" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"
hdiutil create -volname "Ijuka" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG" \
    || die "hdiutil create failed"
rm -rf "$STAGE_DIR"

SIGNING_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
[ -n "$SIGNING_IDENTITY" ] || die "no \"Developer ID Application\" identity in the keychain"
log "signing DMG with: $SIGNING_IDENTITY"
codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$DMG" \
    || die "codesign of DMG failed"

# --- 5. Notarize + staple + spctl (skippable) ------------------------------

if [ "$SKIP_NOTARIZE" -eq 1 ]; then
    log "SKIPPING notarization/stapling/spctl (--skip-notarize)"
else
    log "submitting to notarytool (keychain profile: $NOTARY_PROFILE)"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait \
        || die "notarytool submit failed (run: xcrun notarytool store-credentials $NOTARY_PROFILE)"
    log "stapling ticket"
    xcrun stapler staple "$DMG" || die "stapler staple failed"
    log "spctl assessment:"
    spctl -a -vv -t install "$DMG" || die "spctl rejected the DMG"
fi

# --- 6. Sparkle appcast -----------------------------------------------------

sparkle_version() {
    python3 - "$DD" <<'PY'
import json, sys, os
dd = sys.argv[1]
try:
    state = json.load(open(os.path.join(dd, "SourcePackages", "workspace-state.json")))
except Exception:
    sys.exit(1)
def walk(o):
    if isinstance(o, dict):
        ref = o.get("packageRef") or {}
        if ref.get("identity") == "sparkle":
            st = o.get("state") or {}
            co = st.get("checkoutState") or {}
            if co.get("version"):
                print(co["version"]); return True
        for v in o.values():
            if walk(v): return True
    elif isinstance(o, list):
        for v in o:
            if walk(v): return True
    return False
walk(state)
PY
}

find_sparkle_cli() {
    if [ -n "${SPARKLE_CLI_DIR:-}" ] && [ -x "$SPARKLE_CLI_DIR/generate_appcast" ]; then
        echo "$SPARKLE_CLI_DIR"; return 0
    fi
    if [ -x "$SPARKLE_CLI_CACHE/bin/generate_appcast" ]; then
        echo "$SPARKLE_CLI_CACHE/bin"; return 0
    fi
    local ver
    ver="$(sparkle_version)"
    [ -n "$ver" ] || die "could not determine the resolved Sparkle version from $DD"
    # stderr: stdout of this function is the path the caller captures.
    log "fetching Sparkle $ver CLI tools (generate_appcast) into $SPARKLE_CLI_CACHE" >&2
    local tarball="$RELEASE_DIR/Sparkle-${ver}.tar.xz"
    curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/${ver}/Sparkle-${ver}.tar.xz" -o "$tarball" \
        || die "download of Sparkle ${ver} CLI tools failed"
    mkdir -p "$SPARKLE_CLI_CACHE"
    tar -xJf "$tarball" -C "$SPARKLE_CLI_CACHE" --strip-components=1 ./bin \
        || die "extraction of Sparkle CLI tools failed"
    rm -f "$tarball"
    echo "$SPARKLE_CLI_CACHE/bin"
}

CLI_DIR="$(find_sparkle_cli)"
log "using Sparkle CLI tools from $CLI_DIR"
cp "$DMG" "$RELEASES_DIR/"
log "running generate_appcast over $RELEASES_DIR"
# Reads the EdDSA private key from the login keychain (stored by
# generate_keys) and writes/refreshes appcast.xml inside the releases dir.
"$CLI_DIR/generate_appcast" "$RELEASES_DIR" \
    || die "generate_appcast failed"
[ -f "$RELEASES_DIR/appcast.xml" ] || die "generate_appcast produced no appcast.xml"

# --- Summary ---------------------------------------------------------------

echo
echo "================= release-mac.sh summary ================="
echo " app            : $APP"
echo " version        : $VERSION (build $BUILD)"
echo " archive        : $ARCHIVE"
echo " DMG            : $DMG"
echo " appcast        : $RELEASES_DIR/appcast.xml"
if [ "$SKIP_NOTARIZE" -eq 1 ]; then
    echo " notarization   : SKIPPED (--skip-notarize) — untested"
else
    echo " notarization   : submitted, stapled, spctl OK"
fi
echo " nested binaries verified with hardened runtime: $nested_ok"
echo " publish with   : upload $DMG and $RELEASES_DIR/appcast.xml to a"
echo "                  GitHub release (feed: .../releases/latest/download/appcast.xml)"
echo "==========================================================="
