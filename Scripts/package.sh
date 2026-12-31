#!/bin/bash
# Build from the exact source archive delivered alongside the signed local app.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
stage="$(mktemp -d "${TMPDIR:-/tmp}/ByePill-package.XXXXXXXX")"
echo "Build directory: $stage"
mkdir -p "$root/outputs" "$stage/source/ByePill/Scripts"
rsync -a --exclude=.DS_Store --exclude=xcuserdata --exclude='*.xcuserstate' \
  .gitignore App ArtworkSource Core Monitor Shared Resources Tests Info.plist MonitorInfo.plist \
  Docs README.md CONTRIBUTING.md BRANDING.md LICENSE NOTICE CREDITS.txt project.yml ByePill.xcodeproj "$stage/source/ByePill/"
cp -p Scripts/package.sh "$stage/source/ByePill/Scripts/"

make_archive() {
  local src="$1" zip="$stage/$2.zip" dest="$3"
  ditto -c -k --norsrc --noextattr --keepParent "$src" "$zip"
  unzip -tq "$zip"
  if unzip -Z1 "$zip" | grep -E '(^|/)(work|outputs|xcuserdata)/|[.]bookmark|undo[.]json|[.]DS_Store|[.]xcuserstate|[.]p12$|[.]lock$'; then
    echo "Unexpected local files in $zip" >&2
    exit 1
  fi
  ditto -x -k "$zip" "$dest"
}
make_archive "$stage/source/ByePill" ByePill-Xcode "$stage/check"
cd "$stage/check/ByePill"
diff -r "$stage/source/ByePill" .
# Match the unmodified GPL and attribution files from the pinned upstream tag.
test "$(git hash-object LICENSE)" = 53d1f3d01864c35841739c55aeba9700657627b7
test "$(git hash-object NOTICE)" = becd6454fa749feea39ba8600da7383ecbfac48f
test -s Core/NoLive/NoLiveObservation.m
test -s Core/NoLive/NoLiveObservation.h

run_build() {
  local log="$stage/$1.log"
  shift
  if ! xcodebuild -project ByePill.xcodeproj -scheme ByePill \
      -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$stage/build" \
      "$@" >"$log" 2>&1; then
    tail -40 "$log" >&2
    exit 1
  fi
  grep -E 'Executed [0-9]+ tests|Signing Identity:|[*][*] .* SUCCEEDED' "$log" | tail -10
}
run_build tests test
run_build release -configuration Release build
app="$stage/build/Build/Products/Release/ByePill.app"
codesign --verify --strict --deep "$app"
make_archive "$app" ByePill-App "$stage/product"
app="$stage/product/ByePill.app"
codesign --verify --strict --deep "$app"

verify_bundle() {
  local bundle="$1" expectedID="$2" english="$3" chinese="$4"
  local contents="$bundle/Contents" info="$bundle/Contents/Info.plist"
  codesign --verify --strict "$bundle"
  codesign -dv --verbose=4 "$bundle" 2>&1 | grep -E '^(Authority|TeamIdentifier|Identifier)='
  file "$contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$info")"
  test "$(plutil -extract CFBundleIdentifier raw -o - "$info")" = "$expectedID"
  test "$(plutil -extract CFBundleDisplayName raw -o - "$contents/Resources/en.lproj/InfoPlist.strings")" = "$english"
  test "$(plutil -extract CFBundleDisplayName raw -o - "$contents/Resources/zh-Hans.lproj/InfoPlist.strings")" = "$chinese"
  for document in LICENSE NOTICE CREDITS.txt; do
    cmp "$document" "$contents/Resources/$document"
  done
}
verify_bundle "$app" com.maczhang.ByePill ByePill 胶囊拜拜
cmp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
verify_bundle "$app/Contents/Helpers/ByePillMonitor.app" com.maczhang.ByePill.Monitor "ByePill Monitor" 胶囊拜拜助手

# One archive for a standalone download, including the exact source built above.
combined="$stage/combined/ByePill"
mkdir -p "$combined"
ditto --norsrc --noextattr "$app" "$combined/ByePill.app"
cp -X "$stage/ByePill-Xcode.zip" LICENSE NOTICE CREDITS.txt BRANDING.md "$combined/"
make_archive "$combined" ByePill-Full "$stage/verified"
codesign --verify --strict --deep "$stage/verified/ByePill/ByePill.app"
cmp "$stage/ByePill-Xcode.zip" "$stage/verified/ByePill/ByePill-Xcode.zip"
for document in LICENSE NOTICE CREDITS.txt BRANDING.md; do
  cmp "$document" "$stage/verified/ByePill/$document"
done
for name in ByePill-Xcode ByePill-App ByePill-Full; do
  cp -X "$stage/$name.zip" "$root/outputs/"
  ls -lh "$root/outputs/$name.zip"
done
