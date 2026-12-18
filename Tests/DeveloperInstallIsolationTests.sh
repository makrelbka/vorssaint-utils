#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint

set -euo pipefail
cd "$(dirname "$0")/.."
install_test_dir=$(mktemp -d)
trap 'command rm -rf "$install_test_dir"' EXIT

# Exercise the install block against a disposable Applications directory and a
# real ad-hoc signed bundle. Never probe or stop a running copy of Pi Island.
sed -n '/^sign_bundle() {$/,/^}$/p; /^if (( INSTALL )); then$/,$p' build.sh \
    | sed 's|/Applications|$install_test_dir/Applications|g' > "$install_test_dir/install.zsh"
[[ -s "$install_test_dir/install.zsh" ]]
INSTALL=1
APP_NAME="Pi Island"
APP_BUNDLE_ID="local.piisland.utils"
EXECUTABLE="pi-test-$$"
FAN_HELPER_ID="$APP_BUNDLE_ID.fan-control"
NOW_PLAYING_ADAPTER_ID="$APP_BUNDLE_ID.now-playing"
NOW_PLAYING_ADAPTER="adapter.dylib"
BUILD_STAGE="$install_test_dir/stage"
destination="$install_test_dir/Applications/$APP_NAME.app"
mkdir -p "$BUILD_STAGE/Contents/"{MacOS,Frameworks,Library/LaunchServices}
cp Resources/Info.plist "$BUILD_STAGE/Contents/Info.plist"
cp /bin/echo "$BUILD_STAGE/Contents/MacOS/PiIsland"
cp /bin/echo "$BUILD_STAGE/Contents/Library/LaunchServices/$FAN_HELPER_ID"
cp /bin/echo "$BUILD_STAGE/Contents/Frameworks/$NOW_PLAYING_ADAPTER"
for name in Vorss 'Vorssaint Utils' Vorssaint 'Vorssaint (Developer)'; do
    mkdir -p "$install_test_dir/Applications/$name.app"
    print original > "$install_test_dir/Applications/$name.app/content"
done

source "$install_test_dir/install.zsh"
[[ -x "$destination/Contents/MacOS/PiIsland" ]]
print old > "$destination/old"
source "$install_test_dir/install.zsh"
[[ ! -e "$destination/old" ]]

# A different app can have the same display name. Refuse to replace it.
plist="$destination/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.example.other' "$plist"
if (source "$install_test_dir/install.zsh"); then
    print -u2 'unexpectedly replaced an unrelated bundle'
    exit 1
fi
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.example.other ]]
for name in Vorss 'Vorssaint Utils' Vorssaint 'Vorssaint (Developer)'; do
    [[ "$(cat "$install_test_dir/Applications/$name.app/content")" == original ]]
done
print 'DEVELOPER INSTALL ISOLATION TESTS OK'
