#!/usr/bin/env bash
# Install toko.el from this checkout: rary at the commit of RARY_REF,
# Emacs with canvas, the rary module, config.mk and a short self test.
#
# Usage: scripts/install.sh [--deps] [--emacs PATH] [--rary DIR]
#   --deps        install the missing Debian or Ubuntu packages with apt
#   --emacs PATH  use this Emacs with canvas, do not build one
#   --rary DIR    use this rary checkout as it is (default: ../rary, cloned
#                 at the commit of RARY_REF when it does not exist)
set -euo pipefail

RARY_REPO=https://github.com/donovan-ratefison/rary.git

here=$(cd "$(dirname "$0")/.." && pwd)
ref=$(cat "$here/RARY_REF")
emacs=${EMACS:-}
rary=
pass=()

die() { echo "install: $*" >&2; exit 1; }
say() { echo "install: $*"; }

while [ $# -gt 0 ]; do
  case $1 in
    --deps) pass+=(--deps); shift ;;
    --emacs) emacs=$2; pass+=(--emacs "$2"); shift 2 ;;
    --rary) rary=$2; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

# 1. rary.  Never change a checkout that this script did not make.
if [ -n "$rary" ]; then
  [ -f "$rary/rary.el" ] || die "$rary is not a rary checkout"
else
  rary=$(dirname "$here")/rary
  if [ ! -e "$rary" ]; then
    say "clone rary $ref into $rary"
    git clone -q "$RARY_REPO" "$rary"
    git -C "$rary" checkout -q --detach "$ref"
  elif [ ! -f "$rary/rary.el" ]; then
    die "$rary exists and is not a rary checkout.  Use --rary DIR."
  elif [ "$(git -C "$rary" rev-parse HEAD 2>/dev/null)" != "$ref" ]; then
    say "warning: $rary is not at $ref (the commit of RARY_REF).  toko.el can fail with it."
  fi
fi
rary=$(cd "$rary" && pwd)

# 2. Emacs with canvas and the rary module, with the rary script.
"$rary/scripts/install.sh" "${pass[@]}"
emacs=${emacs:-$HOME/.local/opt/emacs-canvas/bin/emacs}

# 3. The paths for make.
cat > "$here/config.mk" <<EOF
# Written by scripts/install.sh.
EMACS = $emacs
RARY = $rary
EOF
say "wrote $here/config.mk"

# 4. Self test: make the demo boards in batch, in a temporary directory.
say "self test"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
out=$(TMPDIR=$tmp "$emacs" -Q --batch -L "$here" -L "$rary" -l toko-demo \
  --eval '(progn (toko-demo) (princ (length (rary-nodes))))' 2>"$tmp/log") \
  || { cat "$tmp/log" >&2; die "self test failed"; }
[ "$out" = 6 ] || die "self test: the Inbox board of the demo has $out cards, not 6"

say "done.  Start toko on your data with:
  make -C $here run
or the demo (a temporary database) with:
  make -C $here demo"
