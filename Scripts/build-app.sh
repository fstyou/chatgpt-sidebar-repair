#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
project_dir="$(pwd -P)"
work="$project_dir/.build"
mkdir -p "$work/module-cache"

# Keep build caches inside the checkout for managed workspaces.
export CLANG_MODULE_CACHE_PATH="$work/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$work/module-cache"
swift_flags=(
    --disable-sandbox
    --cache-path "$work/swiftpm-cache"
    --config-path "$work/swiftpm-config"
    --security-path "$work/swiftpm-security"
)

mode="${1:-}"
if [[ "$#" -gt 1 || ( -n "$mode" && "$mode" != "--test" && "$mode" != "--release" ) ]]; then
    echo "Usage: $0 [--test | --release]" >&2
    exit 2
fi
if [[ "$mode" == "--test" ]]; then
    exec swift test "${swift_flags[@]}"
fi

app_name="ChatGPT Sidebar Repair.app"
app="$project_dir/build/$app_name"
info="Scripts/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
minimum="$(plutil -extract LSMinimumSystemVersion raw "$info")"
stage="$(mktemp -d "$work/packaging.XXXXXXXX")"
staged_app="$stage/$app_name"
binary="$staged_app/Contents/MacOS/ChatGPTSidebarRepair"

cleanup() {
    if [[ -e "$stage/previous.app" && ! -e "$app" ]]; then
        mv "$stage/previous.app" "$app" || return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT

build_executable() {
    local -a flags=("${swift_flags[@]}" -c release "$@")
    local bin_dir
    swift build "${flags[@]}" --product ChatGPTSidebarRepair >&2 || return
    bin_dir="$(swift build "${flags[@]}" --show-bin-path)" || return
    printf '%s/ChatGPTSidebarRepair\n' "$bin_dir"
}

mkdir -p "$staged_app/Contents/MacOS"
install -m 644 "$info" "$staged_app/Contents/Info.plist"
if [[ "$mode" == "--release" ]]; then
    arm64="$(build_executable --scratch-path "$work/release-arm64" --triple "arm64-apple-macosx$minimum")"
    intel="$(build_executable --scratch-path "$work/release-x86_64" --triple "x86_64-apple-macosx$minimum")"
    lipo -create "$arm64" "$intel" -output "$binary"
    architectures="$(lipo -archs "$binary")"
    if [[ "$architectures" != "arm64 x86_64" && "$architectures" != "x86_64 arm64" ]]; then
        echo "Unexpected architectures: $architectures" >&2
        exit 1
    fi
    chmod 755 "$binary"
else
    native="$(build_executable)"
    install -m 755 "$native" "$binary"
fi

identity="${SIDEBAR_REPAIR_SIGNING_IDENTITY:-}"
notary_profile="${SIDEBAR_REPAIR_NOTARY_PROFILE:-}"
if [[ "$mode" == "--release" && -n "$notary_profile" && -z "$identity" ]]; then
    echo "Set SIDEBAR_REPAIR_SIGNING_IDENTITY before requesting notarization." >&2
    exit 2
fi
if [[ "$mode" == "--release" && -n "$identity" ]]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$staged_app"
else
    codesign --force --sign - "$staged_app"
fi

zip_flags=(--norsrc --noextattr --noacl)
if [[ "$mode" == "--release" && -n "$notary_profile" ]]; then
    ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$stage/notary-upload.zip"
    xcrun notarytool submit "$stage/notary-upload.zip" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple "$staged_app"
    xcrun stapler validate "$staged_app"
    zip_flags=(--sequesterRsrc)
fi
codesign --verify --strict "$staged_app"

if [[ "$mode" == "--release" ]]; then
    archive="ChatGPT-Sidebar-Repair-v$version-macOS-universal.zip"
    ditto -c -k "${zip_flags[@]}" --keepParent "$staged_app" "$stage/$archive"
    (cd "$stage" && shasum -a 256 "$archive" > SHA256SUMS.txt)
    mkdir -p "$project_dir/dist"
    mv "$stage/$archive" "$stage/SHA256SUMS.txt" "$project_dir/dist/"
    printf '%s\n' "$project_dir/dist/$archive" "$project_dir/dist/SHA256SUMS.txt"
fi

mkdir -p "$project_dir/build"
if [[ -e "$app" ]]; then
    mv "$app" "$stage/previous.app"
fi
mv "$staged_app" "$app"
printf '%s\n' "$app"
