#!/bin/bash
# Debian host tests use the app's Foundation data code, with no device login.
set -euo pipefail
cd "$(dirname "$0")"
root=${OC_GNUSTEP_ROOT:?Set OC_GNUSTEP_ROOT to the extracted GNUstep usr directory}
arch=$(gcc -dumpmachine)
export LD_LIBRARY_PATH="$root/lib/$arch${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export CPATH="${OC_SQLITE_INCLUDE:-/usr/include}${CPATH:+:$CPATH}"
export CC=${CC:-clang-19}
export SQLITE_LIB=${SQLITE_LIB:--l:libsqlite3.so.0}
opts=(-DGNUSTEP -DGNUSTEP_BASE_LIBRARY -I"$root/include/$arch/GNUstep" -I"$(gcc -print-file-name=include)"
      -fconstant-string-class=NSConstantString -fobjc-exceptions -fexceptions -pthread)
libs=(-L"$root/lib/$arch" -lgnustep-base -lobjc "$SQLITE_LIB")
"$CC" "${opts[@]}" records_check.m "${libs[@]}" -o "$work/records"
"$CC" "${opts[@]}" history_store_check.m HistoryStore.m "${libs[@]}" -o "$work/store"
"$CC" "${opts[@]}" moments_upload_check.m "${libs[@]}" -lcrypto -o "$work/upload"
"$CC" "${opts[@]}" session_check.m "${libs[@]}" -o "$work/session"
mkdir -p "$work/tmp"
OC_TEST_ROOT="$work" "$work/session"
"$work/records"
"$work/upload"
"$work/store"
python3 history_ranges.py
