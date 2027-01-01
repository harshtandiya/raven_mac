#!/bin/zsh
# The real window in real full screen, with made-up data: at rest, with the menu bar coming down, down, after, and with
# the search field's list open. No picture is taken while Raven is not in front.
# ASK THE OWNER FIRST. It takes a display, the focus and the pointer for about 8 seconds per display.
# Usage: scripts/fullscreen.sh [<display>[,<display>]]   0 is the display with the menu bar. Default: 1, the second one.
# Pictures go to .local/ui/fullscreen/<display>-{rest,moving,down,after,search}.png
set -e
cd ${0:a:h}/..
export SCRATCH=${SCRATCH:-ui}
scripts/swift.sh build --product RavenMac 2>&1 | grep -E 'error' && exit 1
mkdir -p .local/ui/fullscreen
RAVEN_FULLSCREEN=$PWD/.local/ui/fullscreen RAVEN_DISPLAYS=${1:-1} perl -e 'alarm 40; exec @ARGV' .build/$SCRATCH/debug/RavenMac
ls .local/ui/fullscreen
