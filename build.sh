#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
src="$PWD"
profile=${1:-ios2}
case "$profile" in
    ios2) arch=armv6; minimum=2.0; sdkver=2.0; target=200; crt=crt1.o; ipa=OldChat2.ipa ;;
    armv7) arch=armv7; minimum=3.0; sdkver=4.3; target=300; crt=crt1.o; ipa=OldChat2-armv7.ipa ;;
    # Keep per-device profiles for regressions against 0.4.106.
    ipad1) arch=armv7; minimum=3.2.1; sdkver=4.3; target=321; crt=crt1.3.1.o; ipa=OldChat2-ipad1-3.2.1.ipa ;;
    iphone4) arch=armv7; minimum=4.3; sdkver=4.3; target=430; crt=crt1.3.1.o; ipa=OldChat2-iphone4-4.3.ipa ;;
    all) for p in ios2 armv7; do bash build.sh "$p"; done; exit 0 ;;
    *) echo "usage: bash build.sh [ios2|armv7|all|ipad1|iphone4]" >&2; exit 2 ;;
esac
base=${OC_TOOLCHAIN_ROOT:-"$HOME/ios2"}
bin="$base/tools/bin/arm-apple-darwin9"
sdk="$base/iPhoneOS$sdkver.sdk"
test -r "$sdk/usr/lib/$crt" || { echo "Missing $sdk/usr/lib/$crt" >&2; exit 2; }
echo "OldChat $profile: $arch, SDK $sdkver, minimum $minimum"
out="$src/build/$profile"
mkdir -p "$out"
# Keep the IPA staging directory clean even if the SDK profile changes.
stage=$(mktemp -d "$out/stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Payload/OldChat.app"
mkdir -p "$app"
cp Icon.png "$app/"
for image in Cards/*.png; do
    if [ "$image" != Cards/Menu-pioneers.png ]; then cp "$image" "$app/"; fi
done
python3 - "$app/Info.plist" "$minimum" "$target" "$arch" <<'PY'
import plistlib,sys
with open('Info.plist','rb') as f: meta=plistlib.load(f)
meta['MinimumOSVersion']=sys.argv[2]
# The release line stays numeric for update comparisons. Reserve the final
# build digit for the target ABI, including on subsequent patch releases.
release=meta['CFBundleVersion']
major,minor,patch=map(int,release.split('.'))
arch=sys.argv[4]
assert arch in ('armv6','armv7') and 0<=patch<=9
short=release if patch else f'{major}.{minor}'
meta['CFBundleShortVersionString']=short
meta['CFBundleVersion']=f'{major}.{minor}.{patch*10+int(arch[-1])}'
meta['OCDisplayVersion']=short+'-'+arch
if int(sys.argv[3])>=300:
    # One adaptive tablet UI. Phones keep the original portrait boot path.
    meta['UIDeviceFamily']=[1,2]
    meta['UISupportedInterfaceOrientations~ipad']=['UIInterfaceOrientation'+side for side in
        ('Portrait','LandscapeLeft','LandscapeRight','PortraitUpsideDown')]
    meta['UISupportedInterfaceOrientations']=['UIInterfaceOrientationPortrait']
    meta['UIRequiredDeviceCapabilities']=['armv7']
with open(sys.argv[1],'wb') as f: plistlib.dump(meta,f,fmt=plistlib.FMT_XML)
PY
python3 MiniNotes/pack.py
cd "$out"
flags=(-DOC_TARGET="$target" -DLUA_RAND32 -Dl_signalT=int -I"$src/vendor/lua54" -I"$src/MiniNotes"
       -target "$arch-apple-ios$minimum" -isysroot "$sdk" -Os -ffixed-r9 -std=gnu99
       -fobjc-exceptions -DCJSON_NESTING_LIMIT=24 -Wall -Wextra -Wno-unused-parameter
       -Wno-sign-compare -Wno-deprecated-declarations -Werror=unguarded-availability)
sources=("$src"/MiniNotes/runner.c "$src"/vendor/lua54/*.c "$src"/vendor/monocypher.c "$src"/vendor/cJSON.c)
clang-19 "${flags[@]}" -c "${sources[@]}" "$src"/{Wire.m,HistoryStore.m,main.m}
objects=()
for source in "${sources[@]}"; do file=${source##*/}; objects+=("${file%.c}.o"); done
link=(-arch "$arch" -iphoneos_version_min "$minimum" -sdk_version "$sdkver" -syslibroot "$sdk" -no_pie -dead_strip "$sdk/usr/lib/$crt")
libs=(-framework UIKit -framework AudioToolbox -framework MediaPlayer -framework QuartzCore
      -framework Foundation -framework CoreGraphics -framework Security -framework CoreFoundation
      -lz -lsqlite3 -lobjc -lSystem -lgcc_s.1)
"$bin-ld" "${link[@]}" "${objects[@]}" main.o Wire.o HistoryStore.o "${libs[@]}" -o OldChat
# Allow page alignment plus the signed metadata on both architectures.
slot=12288
"$bin-codesign_allocate" -i OldChat -a "$arch" "$slot" -o "$app/OldChat"
if [[ ${OC_CHECKS:-0} == 1 ]]; then
    clang-19 "${flags[@]}" -c "$src"/{attachment_check.m,history_store_check.m}
    "$bin-ld" "${link[@]}" "${objects[@]}" attachment_check.o Wire.o HistoryStore.o "${libs[@]}" -o attachment_check
    "$bin-ld" "${link[@]}" history_store_check.o HistoryStore.o "${libs[@]}" -o history_store_check
fi
(cd "$stage" && zip -q -r "$ipa" Payload)
python3 "$src/verify_package.py" "$profile" "$stage/$ipa"
mv -f "$stage/$ipa" "$src/$ipa"
sha256sum "$src/$ipa"
