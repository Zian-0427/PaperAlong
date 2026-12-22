#!/bin/bash
# Offline integration tests using synthetic papers and fake readers.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/build/伴读.app}"
resources="$app/Contents/Resources"
if [[ ! -x "$resources/bandu" ]]; then
    echo 'Run ./scripts/build.sh first.' >&2
    exit 1
fi
codesign --verify --deep --strict "$app"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
export BANDU_HOME="$sandbox/library" CODEX_HOME="$sandbox/codex"
export PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 PYTHONPATH="$resources"
unset PYTHONOPTIMIZE DEMO_DELAY DEMO_INTERRUPT
# A Finder launch may have no locale. Verify the UTF-8 CLI response too.
if [[ -f "$resources/reading.py" ]]; then
    codesign --verify --strict "$resources/bandu"
    codesign --verify --strict "$app/Contents/Frameworks/libpython3.13.dylib"
    env -i HOME="$HOME" PATH=/usr/bin:/bin BANDU_HOME="$BANDU_HOME" \
        "$resources/bandu" prompt > "$sandbox/prompt"
    grep -q '中文伴读' "$sandbox/prompt"
fi
/usr/bin/python3 Tests/alignment.py
/usr/bin/python3 Tests/translation.py
/usr/bin/python3 Tests/check.py "$resources/bandu"
/usr/bin/python3 Tests/listings.py "$resources/bandu"
/usr/bin/python3 Tests/library11.py "$resources/bandu"
if [[ -f "$resources/reading.py" ]]; then
    /usr/bin/python3 Tests/reading11.py "$resources/reading.py"
else
    /usr/bin/python3 Tests/reading11.py "$resources/bandu"
fi
/usr/bin/python3 Tests/usage.py
xcrun swiftc Source/ReleasePackage.swift Tests/Updates.swift -o "$sandbox/test-update"
"$sandbox/test-update"
codesign --verify --deep --strict "$app"
