#!/bin/zsh
# Run from Finder or Terminal to install the redesigned Hark build.
set -e
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --check ) ]]; then
    echo "Usage: Install-Hark.command [--check]" >&2
    exit 2
fi
cd "${0:A:h}/.."
source_app="$PWD/.build/Hark.app"
app=/Applications/Hark.app
if [[ "$1" != --check || ! -d "$source_app" ]]; then
    Support/build-app
    source_app="$PWD/.build/Hark.app"
fi

verify_hark() {
    codesign --verify --strict "$1" &&
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist")" == com.keraliss.hark ]] &&
    cmp Support/Info.plist "$1/Contents/Info.plist" &&
    cmp "$source_app/Contents/MacOS/Hark" "$1/Contents/MacOS/Hark" &&
    cmp Support/Hark.icns "$1/Contents/Resources/Hark.icns"
}

verify_hark "$source_app" || { echo "Hark build or icon verification failed."; exit 1; }
if [[ "$1" == --check ]]; then
    echo "Verified $source_app"
    exit 0
fi
if [[ -e "$app" ]]; then
    [[ ! -L "$app" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == com.keraliss.hark ]] ||
        { echo "Unexpected app at $app. Installation stopped."; exit 1; }
    # A signed installation should keep satisfying the same designated requirement.
    signature=$(codesign -dr - "$app" 2>&1) || {
        echo "Cannot read the installed Hark signature. Installation stopped." >&2
        exit 1
    }
    # Ad-hoc signatures only have an implicit (# designated) per-build hash.
    requirement=$(printf '%s\n' "$signature" | sed -n 's/^designated => //p')
    if [[ -n "$requirement" ]] && ! codesign --verify -R="$requirement" "$source_app"; then
        echo "Signing identity changed. Configure hark.signingIdentity before replacing Hark." >&2
        exit 1
    fi
fi

stage=$(mktemp -d /Applications/.hark-install.XXXXXX)
ditto "$source_app" "$stage/Hark.app"
verify_hark "$stage/Hark.app" || { echo "Copy failed verification."; exit 1; }

running='^/Applications/Hark\.app/Contents/MacOS/(Dive|Hark)( |$)'
hark_running() {
    local result=0
    pgrep -f "$running" >/dev/null || result=$?
    case "$result" in
        0) return 0 ;;
        1) return 1 ;;
        *) echo "Could not check whether Hark is running. Installation stopped." >&2
           exit 1 ;;
    esac
}
if hark_running; then
    echo "Closing Hark…"
    pkill -TERM -f "$running" || true
    for i in {1..40}; do
        hark_running || break
        sleep 0.25
    done
    if hark_running; then
        echo "Quit Hark and run this installer again."
        exit 1
    fi
fi

if [[ -d "$app" ]]; then
    mv "$app" "$stage/previous.app"
fi
if ! mv "$stage/Hark.app" "$app" || ! verify_hark "$app"; then
    if [[ -d "$stage/previous.app" ]]; then
        [[ ! -e "$app" ]] || mv "$app" "$stage/failed.app"
        mv "$stage/previous.app" "$app"
    fi
    echo "Could not install Hark. Check $stage."
    exit 1
fi
if [[ -d "$stage/previous.app" ]]; then
    mv "$stage/previous.app" "$PWD/.build/Hark-backup-${stage:t}.app" || echo "Previous copy saved in $stage"
fi
rmdir "$stage" 2>/dev/null || true
open -n "$app"
echo "Installed and opened the new Hark in /Applications."
