#!/bin/sh
# Screenshots and a video of the demo on a private X server.
# Usage: scripts/shots.sh OUT EMACS ARGS...
# SHOTS_EL=FILE plays FILE in place of scripts/shots.el.
# xvfb-run -a takes a free display: nothing shows on your screen.
set -eu
out=$(realpath -m "$1")
shift
mkdir -p "$out"
export SHOTS_DIR="$out"
emacs=$1
shift
# -Q comes first: Emacs reads it only as its first argument.
GDK_BACKEND=x11 WAYLAND_DISPLAY= xvfb-run -a -s "-screen 0 1920x1080x24" \
  "$emacs" -Q "$@" --eval "(progn (menu-bar-mode -1) (tool-bar-mode -1) (scroll-bar-mode -1))" \
  --eval "(load-theme 'modus-operandi t)" -l "${SHOTS_EL:-scripts/shots.el}"
ls "$out"
