#!/bin/zsh
# Build ClangNotch fork (based on upstream v1.4.1-beta.4) into a signed, staged app.
#   scripts/build-music.sh            build + stage at ~/Library/Caches/clangnotch-music/stage/ClangNotch.app
#   scripts/build-music.sh install    also replace /Applications/ClangNotch.app and start it
# Optional signing env vars: CODESIGN_IDENTITY (default: "-" ad-hoc), CODESIGN_KEYCHAIN.
set -euo pipefail
REPO=${0:A:h:h}
B=${BUILD_CACHE_DIR:-$HOME/Library/Caches/clangnotch-music}
ID=${CODESIGN_IDENTITY:--}
KC=${CODESIGN_KEYCHAIN:-}
APP=$B/stage/ClangNotch.app
mkdir -p $B

echo "== xcodebuild"
xcodebuild -project $REPO/ClangNotch.xcodeproj -scheme ClangNotch -configuration Release -derivedDataPath $B/DerivedData \
  ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO CLANG_ENABLE_CODE_COVERAGE=NO \
  -skipPackagePluginValidation -skipMacroValidation CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO build > $B/build.log 2>&1 || { grep -E 'error:' $B/build.log | sort -u | head -20; echo "build failed, log: $B/build.log" >&2; exit 1; }

echo "== stage"
rm -rf $B/stage && mkdir -p $B/stage
ditto $B/DerivedData/Build/Products/Release/ClangNotch.app $APP

echo "== sign"
sign() {
  if [[ -n "$KC" ]]; then
    codesign --force --keychain "$KC" -s "$ID" "$@"
  else
    codesign --force -s "$ID" "$@"
  fi
}
for f in $APP/Contents/Frameworks/*(N); do sign --deep $f; done
sign --entitlements $REPO/ClangNotch.entitlements $APP
codesign --verify --deep --strict $APP || { echo "signature check FAILED" >&2; exit 1; }

if [[ ${1:-} == install ]]; then
  echo "== install"
  osascript -e 'tell application id "com.clangerror.ClangNotch" to quit' 2>/dev/null || true
  for i in {1..20}; do pgrep -x ClangNotch >/dev/null || break; sleep 0.5; done
  if pgrep -x ClangNotch >/dev/null; then
    echo "ClangNotch did not quit within 10 s; /Applications not touched (quit it, then run again)" >&2
    exit 1
  fi
  # Copy first, then swap, so a failed copy never leaves no app installed.
  rm -rf /Applications/ClangNotch.app.new
  ditto $APP /Applications/ClangNotch.app.new
  rm -rf /Applications/ClangNotch.app
  mv /Applications/ClangNotch.app.new /Applications/ClangNotch.app
  open -a /Applications/ClangNotch.app
  echo "installed and started"
fi
