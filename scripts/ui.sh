#!/bin/zsh
# See a change without opening the app: draws named scenes off screen into .local/ui.
# No window on screen, no focus taken, no network, no Keychain.
# Usage: scripts/ui.sh <scene>...|all [--light|--dark] [--size WxH] [--theme file.json] [--before]
#        scripts/ui.sh --list
# --before keeps the pictures. Later runs also write before/after pictures to .local/ui/compare and say what did not change.
set -e
zmodload zsh/datetime
(( $# )) || { print "ui: name a scene, or all (scripts/ui.sh --list)"; exit 1 }

# A theme file is named from where the caller stands.
args=()
last=
for arg in "$@"; do
  [[ $last == --theme ]] && arg=${arg:a}
  args+=("$arg")
  last=$arg
done
cd ${0:a:h}/..

export SCRATCH=${SCRATCH:-ui}
started=$EPOCHREALTIME
out=$(perl -e 'alarm 600; exec @ARGV' scripts/swift.sh build --product RavenMac 2>&1) || {
  print -r -- "$out" | grep -E 'error' | head -20
  exit 1
}
printf 'build %.1f s\n' $((EPOCHREALTIME - started))
# The run has its own time limit (RAVEN_LIMIT, 60 s), and says where it was when it hits it.
RAVEN_UI=1 .build/$SCRATCH/debug/RavenMac "${args[@]}"
