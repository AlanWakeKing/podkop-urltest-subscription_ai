#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
mkdir "$w/bin" "$w/task"
if [ ! -f "$ROOT/forkop-cron.sh" ]; then echo 'RED: cron wrapper missing' >&2; exit 1; fi
cp "$ROOT/forkop-cron.sh" "$w/task/forkop-cron.sh"
cat > "$w/task/forkop-converter.sh" <<'EOF'
#!/bin/sh
[ "$1" = --apply ] && [ "$2" = --add-only ] || { echo 'missing add-only mode' >&2; exit 98; }
case "$MOCK_MODE" in
 updated) printf 'profiles=17 imported_links=80\napply=ok imported_links=80 backup=/private/backup\n';;
 unchanged) printf 'apply=no_changes; live URLTest membership verified; no reload\n';;
 failure) printf 'vless://must-not-log\n' >&2; exit 7;;
 unexpected) printf 'garbled success without apply status\n';;
 *) exit 99;;
esac
EOF
cat > "$w/bin/logger" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_LOG"
EOF
chmod +x "$w/task/forkop-converter.sh" "$w/bin/logger"
export MOCK_LOG="$w/log" FORKOP_LOGGER="$w/bin/logger"
for mode in updated unchanged; do
  MOCK_MODE=$mode PATH="$w/bin:$PATH" sh "$w/task/forkop-cron.sh" > "$w/out" 2>&1 || { echo "FAIL: cron $mode failed" >&2; exit 1; }
  [ ! -s "$w/out" ] || { echo 'FAIL: cron printed converter output' >&2; exit 1; }
done
MOCK_MODE=failure PATH="$w/bin:$PATH" sh "$w/task/forkop-cron.sh" > "$w/out" 2>&1 && { echo 'FAIL: failed converter reported success' >&2; exit 1; }
[ ! -s "$w/out" ] || { echo 'FAIL: cron printed secret-bearing failure' >&2; exit 1; }
MOCK_MODE=unexpected PATH="$w/bin:$PATH" sh "$w/task/forkop-cron.sh" > "$w/out" 2>&1 && { echo 'FAIL: unrecognized successful converter output reported success' >&2; exit 1; }
[ ! -s "$w/out" ] || { echo 'FAIL: cron printed unexpected output' >&2; exit 1; }
[ "$(wc -l < "$w/log")" -eq 4 ] || exit 1
grep -q 'result=updated' "$w/log" || exit 1
grep -q 'result=no_changes' "$w/log" || exit 1
grep -q 'result=error code=7' "$w/log" || exit 1
grep -q 'result=error code=1 unexpected_success=yes' "$w/log" || exit 1
if grep -q 'must-not-log\|/private/backup' "$w/log"; then echo 'FAIL: cron log leaked details' >&2; exit 1; fi
echo 'PASS: cron wrapper logs sanitized changes and failure without exposing links'
