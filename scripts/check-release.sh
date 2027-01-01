#!/bin/bash
# The release gate: fails, naming what it found, if anything made for development is in the app or left in the sources.
# Usage: scripts/check-release.sh [path/to/Raven.app] [repo]
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$here/build/Raven.app}"
root="${2:-$here}"
[ -d "$app" ] || { echo "no app at $app" >&2; exit 2; }
failed=0
fail() { echo "release gate: $*"; failed=1; }

debug="$root/Sources/RavenMac/Debug"
bin="$app/Contents/MacOS/Raven"
plist="$app/Contents/Info.plist"

# The sources: every development file is wholly inside #if DEBUG, and nothing temporary is marked.
for file in "$debug"/*; do
  [ -e "$file" ] || continue
  case "$file" in *.swift) ;; *) fail "not a Swift file in Debug/: ${file##*/}"; continue ;; esac
  awk '
    !NF { next }
    !seen { seen = 1; if ($0 != "#if DEBUG") bad = 1 }
    depth == 0 && closed { bad = 1 }
    /^[[:space:]]*#if / { depth++ }
    /^[[:space:]]*#(else|elseif)/ && depth == 1 { bad = 1 }
    /^[[:space:]]*#endif/ { depth--; if (depth == 0) closed = 1 }
    END { exit bad || depth != 0 || !closed }
  ' "$file" || fail "not wholly inside #if DEBUG: Sources/RavenMac/Debug/${file##*/}"
done
marked="$(grep -rn 'TEMP:' "$root/Sources" || true)"
[ -z "$marked" ] || fail "TEMP: left in the sources:"$'\n'"$marked"

# What only development has: sample people, the test site, the variables of a test run, the dev app.
words=(RAVEN_ ForChecks SelfTest selftest testserver raven-mac.localhost :8018 CGWindowListCreateImage
  "Alice Tester" "Bob Builder" "Carol Danvers" ThemeOverride "does not start as the app" local.raven-mac.dev "Raven Dev")

# Swift keeps a text of up to 15 bytes inside the code, where `strings` does not see it. So the sources are read too:
# all of them outside Debug/, without #if DEBUG blocks and comment lines.
shipped="$(cd "$root" && find Sources -name '*.swift' ! -path 'Sources/RavenMac/Debug/*' -exec awk '
  FNR == 1 { depth = 0 }
  /^[[:space:]]*#if / { if (depth || /^[[:space:]]*#if DEBUG[[:space:]]*$/) depth++; next }
  /^[[:space:]]*#endif/ { if (depth) depth--; next }
  /^[[:space:]]*#(else|elseif)/ { if (depth == 1) depth = 0; next }
  !depth && !/^[[:space:]]*\/\// { print FILENAME ":" FNR ": " $0 }
' {} +)"
for word in "${words[@]}"; do
  found="$(grep -F -- "$word" <<<"$shipped" | head -3)"
  [ -z "$found" ] || fail "\"$word\" in code that ships:"$'\n'"$found"
done

# The binary: none of the development types, hooks or texts.
names="$(sed -nE 's/^(nonisolated |private |final |@[A-Za-z]+ )*(enum|struct|class|actor) ([A-Za-z0-9_]+).*/\3/p' "$debug"/*.swift | sort -u | paste -sd'|' -)"
symbols="$(nm -j "$bin" | xcrun swift-demangle)"
found="$(grep -E "RavenMac\.\(?($names)([^A-Za-z0-9_]|$)" <<<"$symbols" | head -5)"
[ -z "$found" ] || fail "development types in the binary:"$'\n'"$found"
found="$(grep -E 'ForChecks' <<<"$symbols" | head -5)"
[ -z "$found" ] || fail "hooks for the checks in the binary:"$'\n'"$found"
texts="$(strings -a "$bin" "$plist")"
for word in "${words[@]}"; do
  grep -qF -- "$word" <<<"$texts" && fail "development text in the app: \"$word\""
done

# The bundle: exactly these files.
expected="Contents/Info.plist
Contents/MacOS/Raven
Contents/Resources/AppIcon.icns
Contents/_CodeSignature/CodeResources"
actual="$(cd "$app" && find . ! -type d | sed 's|^\./||' | sort)"
[ "$actual" = "$(sort <<<"$expected")" ] ||
  fail "the bundle's files are not the expected ones:"$'\n'"$(diff <(sort <<<"$expected") <(echo "$actual") | grep '^[<>]' | sed 's/^</missing: /; s/^>/unexpected: /')"

# The icon is ours, without the dev badge.
cmp -s "$app/Contents/Resources/AppIcon.icns" "$here/scripts/AppIcon.icns" || fail "the icon is not scripts/AppIcon.icns, byte for byte"

# What the app says it is.
for key in CFBundleIdentifier CFBundleName CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
  want="$(plutil -extract "$key" raw "$here/scripts/Info.plist")"
  have="$(plutil -extract "$key" raw "$plist" 2>/dev/null)"
  [ "$have" = "$want" ] || fail "$key is \"$have\", not \"$want\""
done
cmp -s "$plist" "$here/scripts/Info.plist" || fail "Info.plist differs from scripts/Info.plist"
want="$(plutil -extract LSMinimumSystemVersion raw "$here/scripts/Info.plist")"
have="$(vtool -show-build "$bin" | awk '$1 == "minos" { print $2 }')"
[ "$have" = "$want" ] || fail "the binary's minimum system is \"$have\", not \"$want\""

# What the app may do.
codesign --verify --strict "$app" 2>/dev/null || fail "the signature does not match the bundle"
signed="$(mktemp)"
codesign -d --entitlements - --xml "$app" >"$signed" 2>/dev/null
wrong="$(/usr/bin/python3 -I - "$signed" "$here/scripts/Raven.entitlements" <<'PY'
import plistlib, sys
def read(path):
    data = open(path, "rb").read()
    return plistlib.loads(data) if data.strip() else {}
have, want = read(sys.argv[1]), read(sys.argv[2])
for key in sorted(set(have) | set(want)):
    if have.get(key) != want.get(key):
        print(f"{key} is {have.get(key)}, not {want.get(key)}")
PY
)" || wrong="they could not be read"
rm -f "$signed"
[ -z "$wrong" ] || fail "the entitlements differ from scripts/Raven.entitlements:"$'\n'"$wrong"

[ "$failed" = 0 ] && echo "release gate: passed"
exit "$failed"
