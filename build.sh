#!/bin/zsh
set -eu
source_dir=${0:A:h}
app=${1:-"$source_dir/build/Keypad Deck.app"}
sign_args=(--force --sign "${KEYPAD_DECK_SIGN_IDENTITY:--}")
signing_dir=${KEYPAD_DECK_SIGNING_DIR:-}
keychain=""
fingerprint=""

build_dir=$(mktemp -d)
cleanup() {
    if [[ -n "$keychain" ]]; then security lock-keychain "$keychain"; fi
    rm -rf -- "$build_dir"
}
trap cleanup EXIT

if [[ -n "$signing_dir" ]]; then
    keychain="$signing_dir/Keypad Deck.keychain-db"
    if [[ ! -r "$keychain" || ! -r "$signing_dir/password" || ! -r "$signing_dir/fingerprint" ]]; then
        print -u2 "The specified Keypad Deck signing directory is incomplete."
        exit 1
    fi
    fingerprint=$(<"$signing_dir/fingerprint")
    security unlock-keychain -p "$(<"$signing_dir/password")" "$keychain"
    sign_args=(--force --keychain "$keychain" --sign "$fingerprint")
fi

compile() {
    local source=$1 output=$2
    if [[ "${KEYPAD_DECK_UNIVERSAL:-0}" == 1 ]]; then
        local arm="$build_dir/${output:t}.arm64" intel="$build_dir/${output:t}.x86_64"
        swiftc -O -target arm64-apple-macos15.0 "$source" -o "$arm"
        swiftc -O -target x86_64-apple-macos15.0 "$source" -o "$intel"
        xcrun lipo -create "$arm" "$intel" -output "$output"
    else
        MACOSX_DEPLOYMENT_TARGET=15.0 swiftc -O "$source" -o "$output"
    fi
}

sign_bundle() {
    local bundle=$1 identifier=$2
    local -a requirement_args=()
    if [[ -n "$fingerprint" ]]; then
        requirement_args=(--requirements "=designated => identifier \"$identifier\" and certificate leaf = H\"$fingerprint\"")
    fi
    codesign "${sign_args[@]}" --timestamp=none "${requirement_args[@]}" "$bundle"
}

staged="$build_dir/Keypad Deck.app"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources"
cp "$source_dir/KeypadDeck.icns" "$staged/Contents/Resources/KeypadDeck.icns"
cp "$source_dir/Info.plist" "$staged/Contents/Info.plist"
compile "$source_dir/KeypadDeck.swift" "$staged/Contents/MacOS/Keypad Deck"
launcher="$staged/Contents/Library/LoginItems/Keypad Deck Login Launcher.app"
mkdir -p "$launcher/Contents/MacOS"
cp "$source_dir/LoginLauncher-Info.plist" "$launcher/Contents/Info.plist"
compile "$source_dir/LoginLauncher.swift" "$launcher/Contents/MacOS/Keypad Deck Login Launcher"
sign_bundle "$launcher" local.mertyildiz.keypad-deck.login
sign_bundle "$staged" local.mertyildiz.keypad-deck
codesign --verify --deep --strict "$staged"
mkdir -p "${app:h}"
ditto "$staged" "$app"
codesign --verify --deep --strict "$app"
