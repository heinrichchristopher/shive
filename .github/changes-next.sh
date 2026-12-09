#!/bin/bash
# The plugin changelog of the next release is collected in CHANGES.next.md (one "- ..." item per
# user-visible change; lines that are a whole <!-- ... --> comment are ignored). release.yml uses:
#   changes-next.sh notes            print the notes; exit 1 if there are none
#   changes-next.sh insert VERSION   put them as ###VERSION at the top of <CHANGES> in shive.plg
#                                    (XML-escaped); refuses if shive.plg has that entry already
#   changes-next.sh reset            empty CHANGES.next.md again, keeping its comment lines
set -euo pipefail
cd "$(dirname "$0")/.."
F=CHANGES.next.md
COMMENT='^[[:space:]]*<!--.*-->[[:space:]]*$'
die() { echo "changes-next.sh: $*" >&2; exit 1; }
[ -f "$F" ] || die "$F is missing"

notes() {   # without comment lines and without leading/trailing blank lines
  awk -v c="$COMMENT" '$0 !~ c { a[n++] = $0 }
    END { s = 0; while (s < n && a[s] ~ /^[[:space:]]*$/) s++
          e = n - 1; while (e >= s && a[e] ~ /^[[:space:]]*$/) e--
          for (i = s; i <= e; i++) print a[i] }' "$F"
}

case "${1:-}" in
  notes)
    out=$(notes); [ -n "$out" ] || die "$F holds no notes"
    printf '%s\n' "$out" ;;
  insert)
    v="${2:-}"; [ -n "$v" ] || die "insert needs the version"
    ! grep -qx "###$v" shive.plg || die "shive.plg has a changelog entry ###$v already"
    [ "$(grep -cx '<CHANGES>' shive.plg)" = 1 ] || die "shive.plg needs exactly one line <CHANGES>"
    out=$(notes); [ -n "$out" ] || die "$F holds no notes"
    tmp=$(mktemp)
    printf '%s\n' "$out" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' > "$tmp.notes"
    awk -v v="$v" -v f="$tmp.notes" '{ print }
      $0 == "<CHANGES>" { print "###" v; while ((getline l < f) > 0) print l; print "" }' shive.plg > "$tmp"
    cat "$tmp" > shive.plg; rm -f "$tmp" "$tmp.notes" ;;
  reset)
    tmp=$(mktemp); grep -E "$COMMENT" "$F" > "$tmp" || true
    cat "$tmp" > "$F"; rm -f "$tmp" ;;
  *) die "usage: changes-next.sh notes | insert VERSION | reset" ;;
esac
