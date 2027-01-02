#!/bin/bash
# One command, one answer: builds, then runs the self-test's parts and the RavenKit tests side by side.
# The release gate runs beside them. --live adds the checks against the local test server.
# One line per suite, details only for failures. Full logs in .local/logs. Exit code 0 only if all passed.
# Usage: scripts/check.sh [--live]
#        scripts/check.sh --only <word>[,<word>] [--repeat <n>] [--live]
# --only builds the debug app and runs only what has one of the words in its name: self-test groups, `screens`,
# `transcript` and RavenKit suites. No release gate. --repeat runs that many times and says how many passed:
# side by side, except the live checks, which share two users and take turns.
set -uo pipefail
cd "$(dirname "$0")/.."
usage() { echo "usage: scripts/check.sh [--live] [--only <word>[,<word>] [--repeat <n>]]" >&2; exit 2; }
live= only= repeat=1
while [ $# -gt 0 ]; do
  case "$1" in
    --live) live=1 ;;
    --only) only="${2:-}"; [ -n "$only" ] || usage; shift ;;
    --repeat) repeat="${2:-}"; [[ $repeat =~ ^[1-9]$ ]] || usage; shift ;;
    *) usage ;;
  esac
  shift
done
[ -n "$only" ] || [ "$repeat" = 1 ] || usage

# Which names the words pick, before anything is built.
if [ -n "$only" ]; then
  names="$(grep -oE '\("check[A-Za-z]+",' Sources/RavenMac/Debug/SelfTest.swift | tr -d '(",')
screens
transcript
$(grep -hoE 'struct [A-Za-z]+Tests' Tests/RavenKitTests/*.swift | awk '{ print $2 }')"
  picked=
  for word in ${only//,/ }; do
    found="$(grep -iF -- "$word" <<<"$names")" ||
      { echo "check: nothing is named \"$word\". The names are: $(paste -sd' ' - <<<"$names")" >&2; exit 2; }
    [ -n "$live" ] || grep -qvE 'Live(Tests)?$' <<<"$found" ||
      { echo "check: \"$word\" only matches live checks ($(paste -sd' ' - <<<"$found")), add --live" >&2; exit 2; }
    picked+="$found"$'\n'
  done
  [ -n "$picked" ] || usage
fi

logs=.local/logs
mkdir -p "$logs"
rm -f "$logs"/*.log "$logs"/*.status
export RAVEN_LIMIT="${RAVEN_LIMIT:-150}" # each self-test part stops itself after this many seconds
failed=0
total=$SECONDS

# run <name> <time limit in seconds> <command...>
run() {
  local name=$1 seconds=$2 started=$SECONDS
  shift 2
  perl -e 'alarm shift; exec @ARGV' "$seconds" "$@" >"$logs/$name.log" 2>&1
  echo "$? $((SECONDS - started))" >"$logs/$name.status"
}

# One line for a suite, and what went wrong if it did.
report() {
  local name=$1 code seconds note=""
  read -r code seconds <"$logs/$name.status"
  case $name in
    checks* | screens* | transcript* | live*) note="$(grep -c '^ok' "$logs/$name.log") ok, " ;;
    kit*)
      local tests
      tests="$(grep -oE 'with [0-9]+ tests?' "$logs/$name.log" | tail -1 | cut -d' ' -f2)"
      note="${tests:-0} tests, "
      [ "$code" != 0 ] || [ "${tests:-0}" != 0 ] || code="none ran"
      ;;
  esac
  if [ "$code" = 0 ]; then
    printf 'ok    %-11s %s%s s\n' "$name" "$note" "$seconds"
  else
    failed=1
    printf 'FAIL  %-11s %sexit %s, %s s   %s\n' "$name" "$note" "$code" "$seconds" "$logs/$name.log"
    local why
    why="$(grep -E '^FAIL|^TIMEOUT|checks FAILED|error:|✘|^release gate:' "$logs/$name.log" | head -20)"
    # Without the compiler's colors.
    sed $'s/\x1b\\[[0-9;]*m//g; s/^/      /' <<<"${why:-$(tail -15 "$logs/$name.log")}"
    [ "$code" = 142 ] && echo "      stopped: over its time limit"
  fi
  # A check that did not run is not a check that passed.
  grep '^skip' "$logs/$name.log" | sed 's/^/      /'
}

app=.build/check/debug/RavenMac
server="$PWD/.local/testserver.json"
need_server() {
  if [ ! -f "$server" ] || ! run server 70 .local/server.sh start || ! grep -q '^0 ' "$logs/server.status"; then
    echo "FAIL  live        no local test server (.local/testserver.json, .local/server.sh), see $logs/server.log"
    exit 1
  fi
  # One live run at a time on this Mac: all use the same two users. Lanes and commit checks link to this one file.
  # After the start of the server, which must not inherit the lock. It ends with this script.
  exec 9<"$server"
  lockf -s -t 300 9 || { echo "FAIL  live        another live run did not end in 300 s"; exit 1; }
}
finish() {
  echo "$([ "$failed" = 0 ] && echo "all passed" || echo "FAILED") in $((SECONDS - total)) s"
  exit "$failed"
}

if [ -n "$only" ]; then
  checks="$(grep '^check' <<<"$picked" | grep -v 'Live$')"
  screens="$(grep -x screens <<<"$picked")"
  transcript="$(grep -x transcript <<<"$picked")"
  kit="$(grep 'Tests$' <<<"$picked" | grep -vx ClientLiveTests | sort -u | paste -sd'|' -)"
  app_live= kit_live=
  if [ -n "$live" ]; then
    app_live="$(grep '^check.*Live$' <<<"$picked")"
    kit_live="$(grep -x ClientLiveTests <<<"$picked")"
  fi

  [ -n "$checks$screens$transcript$app_live" ] && run build 600 env SCRATCH=check scripts/swift.sh build --product RavenMac &
  [ -n "$kit$kit_live" ] && run build-kit 600 env SCRATCH=check-test scripts/swift.sh test --filter nothing-just-build &
  wait
  for name in build build-kit; do [ ! -f "$logs/$name.status" ] || report "$name"; done
  [ "$failed" = 0 ] || finish
  [ -z "$app_live$kit_live" ] || need_server

  parts=()
  for ((i = 1; i <= repeat; i++)); do
    n=; [ "$repeat" = 1 ] || n="-$i"
    [ -z "$checks" ] || { run "checks$n" 200 env RAVEN_SELFTEST=1 RAVEN_ONLY="$only" "$app" & parts+=("checks$n"); }
    [ -z "$screens" ] || { run "screens$n" 200 env RAVEN_SELFTEST=screens "$app" & parts+=("screens$n"); }
    [ -z "$transcript" ] || { run "transcript$n" 200 env RAVEN_SELFTEST=transcript "$app" & parts+=("transcript$n"); }
    [ -z "$kit" ] || { run "kit$n" 300 env SCRATCH=check-test scripts/swift.sh test --filter "RavenKitTests\.($kit)/" & parts+=("kit$n"); }
  done
  wait
  for ((i = 1; i <= repeat; i++)); do
    n=; [ "$repeat" = 1 ] || n="-$i"
    [ -z "$app_live" ] || { run "live$n" 200 env RAVEN_SELFTEST=live RAVEN_ONLY="$only" RAVEN_TEST_SERVER="$server" "$app"; parts+=("live$n"); }
    [ -z "$kit_live" ] || { run "kit-live$n" 300 env SCRATCH=check-test scripts/swift.sh test --filter ClientLiveTests; parts+=("kit-live$n"); }
  done
  passed=0
  for ((i = 1; i <= repeat; i++)); do
    before=$failed failed=0
    for name in "${parts[@]}"; do [ "$repeat" = 1 ] || [ "${name##*-}" = "$i" ] || continue; report "$name"; done
    [ "$failed" = 1 ] || passed=$((passed + 1))
    failed=$((before | failed))
  done
  [ "$repeat" = 1 ] || echo "$passed of $repeat runs passed"
  finish
fi

# The release gate takes the longest and no test needs it, so nothing waits for it until the end. It gives way to them.
run gate 600 nice -n 10 env SCRATCH=check-release scripts/build-app.sh --check &
gate=$!
trap wait EXIT # an early end must not leave it building in a folder that goes away
run build 600 env SCRATCH=check scripts/swift.sh build --product RavenMac & builds=($!)
run build-kit 600 env SCRATCH=check-test scripts/swift.sh test --filter nothing-just-build & builds+=($!)
wait "${builds[@]}"
for name in build build-kit; do report "$name"; done
[ "$failed" = 0 ] || { wait "$gate"; report gate; finish; }

[ -z "$live" ] || need_server

# The long ones in parts. Together they run every group and every scene.
parts="checks-1 checks-2 checks-3 screens-1 screens-2 transcript kit"
run checks-1 200 env RAVEN_SELFTEST=1 RAVEN_SHARE=0/3 "$app" & tests=($!)
run checks-2 200 env RAVEN_SELFTEST=1 RAVEN_SHARE=1/3 "$app" & tests+=($!)
run checks-3 200 env RAVEN_SELFTEST=1 RAVEN_SHARE=2/3 "$app" & tests+=($!)
run screens-1 200 env RAVEN_SELFTEST=screens RAVEN_SHARE=0/2 "$app" & tests+=($!)
run screens-2 200 env RAVEN_SELFTEST=screens RAVEN_SHARE=1/2 "$app" & tests+=($!)
run transcript 200 env RAVEN_SELFTEST=transcript "$app" & tests+=($!)
run kit 300 env SCRATCH=check-test scripts/swift.sh test --skip ClientLiveTests & tests+=($!)
if [ -n "$live" ]; then
  parts="$parts live"
  run live 200 env RAVEN_SELFTEST=live RAVEN_TEST_SERVER="$server" "$app" & tests+=($!)
fi
wait "${tests[@]}"
# After the others: it uses the same two users as the app's live checks, and they would see each other.
if [ -n "$live" ]; then
  parts="$parts kit-live"
  run kit-live 300 env SCRATCH=check-test scripts/swift.sh test --filter ClientLiveTests
  exec 9<&- # the next live run can start while the gate ends
fi
for name in $parts; do report "$name"; done
wait "$gate"
report gate
finish
