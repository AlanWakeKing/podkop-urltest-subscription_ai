#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
mkdir "$w/bin" "$w/backups"
printf 'fixture-config\n' > "$w/config"
cat > "$w/base-uci" <<'EOF'
forkop.alpha=section
forkop.alpha.label='Youtube'
forkop.beta=section
forkop.beta.label='Gemini'
forkop.gamma=section
forkop.gamma.label='AI'
forkop.delta=section
forkop.delta.label='Other'
forkop.u1=urltest
forkop.u1.section='alpha'
forkop.u2=urltest
forkop.u2.section='beta'
forkop.u3=urltest
forkop.u3.section='gamma'
forkop.u4=urltest
forkop.u4.section='delta'
EOF
cat > "$w/bin/uci" <<'EOF'
#!/bin/sh
case "$1 $2 $3" in
 '-X -q show') cat "$MOCK_BASE"; [ ! -f "$MOCK_STATE" ] || cat "$MOCK_STATE"; exit 0;;
 '-q changes forkop') exit 0;;
 '-q revert forkop') cp "$MOCK_COMMITTED_STATE" "$MOCK_STATE"; printf 'revert\n' >> "$MOCK_CALLS"; exit 0;;
 '-q get '*) key=$3; awk -F= -v k="$key" '$1==k {v=substr($0,index($0,"=")+1)} END {if(v=="")exit 1;print v}' "$MOCK_STATE" 2>/dev/null; exit $?;;
 '-q delete '*) printf 'delete=%s\n' "$3" >> "$MOCK_CALLS"; exit 0;;
esac
case "$1" in
 set) printf '%s\n' "$2" >> "$MOCK_STATE"; printf 'set\n' >> "$MOCK_CALLS";
      if [ "${MOCK_SIGNAL_ON_FIRST_SET:-0}" = 1 ] && [ ! -e "$MOCK_SIGNAL_SENT" ]; then
        : > "$MOCK_SIGNAL_SENT"
        kill -TERM "$PPID"
      fi;;
 commit) cp "$MOCK_STATE" "$MOCK_COMMITTED_STATE"; printf 'commit\n' >> "$MOCK_CALLS";;
 *) printf 'unknown-uci=%s\n' "$1" >&2; exit 1;;
esac
EOF
cat > "$w/bin/forkop" <<'EOF'
#!/bin/sh
case "$1" in
 reload)
   printf 'reload\n' >> "$MOCK_CALLS"
   if [ -n "${MOCK_RELOAD_FAIL_ONCE:-}" ] && [ ! -e "$MOCK_RELOAD_FAIL_ONCE" ]; then
     : > "$MOCK_RELOAD_FAIL_ONCE"; exit 1
   fi
   : > "$MOCK_TAGS"
   [ ! -s "$MOCK_COMMITTED_STATE" ] || awk -F= '
     $1 ~ /^forkop\.fxj_[0-9a-f]+$/ && $2=="connection_link" {split($1,a,"."); present[a[2]]=1}
     $1 ~ /^forkop\.fxj_[0-9a-f]+\.section$/ {split($1,a,"."); sec[a[2]]=$2}
     $1 ~ /^forkop\.fxj_[0-9a-f]+\.name$/ {split($1,a,".");name[a[2]]=substr($0,index($0,"=")+1)}
     END {for(id in present) {
       pool=sec[id]=="alpha"?"Youtube":sec[id]=="beta"?"Gemini":sec[id]=="gamma"?"AI":"Other";
       if(name[id]!="") print pool "\t" pool "/" name[id]
     }}' "$MOCK_COMMITTED_STATE" > "$MOCK_TAGS"
   ;;
 clash_api)
   if [ "${MOCK_API_EMPTY:-0}" = 1 ]; then
     jq -cn '{status:200,body:({proxies:(reduce ["Youtube","Gemini","AI","Other"][] as $pool ({}; .[$pool+"/URLTest"]={type:"URLTest",all:[]}))}|tojson)}'
     exit 0
   fi
   jq -cn --rawfile tags "$MOCK_TAGS" '
     ($tags|split("\n")|map(select(length>0)|split("\t"))) as $rows |
     {status:200, body:({proxies:(reduce ["Youtube","Gemini","AI","Other"][] as $pool ({}; .[$pool+"/URLTest"]={type:"URLTest",all:([$rows[]|select(.[0]==$pool)|.[1]])}))}|tojson)}';;
 *) exit 1;;
esac
EOF
chmod +x "$w/bin/uci" "$w/bin/forkop"
export MOCK_BASE="$w/base-uci" MOCK_STATE="$w/state" MOCK_CALLS="$w/calls" MOCK_RECORDS="$w/records"
export MOCK_COMMITTED_STATE="$w/committed-state" MOCK_TAGS="$w/live-tags"
: > "$MOCK_COMMITTED_STATE"
: > "$MOCK_TAGS"
jq -e -f "$ROOT/forkop-xray.jq" "$ROOT/tests/fixtures/forkop-xray.json" > "$MOCK_RECORDS"
export FORKOP_CONFIG_PATH="$w/config" FORKOP_BACKUP_DIR="$w/backups"
if ! output=$(PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply 2>&1); then
  echo "RED: apply failed (exit); output withheld" >&2; exit 1
fi
[ "$(grep -c '^forkop\.fxj_[0-9a-f]*=connection_link$' "$MOCK_STATE")" -eq 5 ] || { echo 'FAIL: expected 5 separate connection_link entries' >&2; exit 1; }
[ "$(grep -c '^reload$' "$MOCK_CALLS")" -eq 1 ] || { echo 'FAIL: reload count' >&2; exit 1; }
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq 20 ] || { echo 'FAIL: unexpected number of connection fields' >&2; exit 1; }
[ -s "$w/backups" ] 2>/dev/null || [ "$(find "$w/backups" -type f | wc -l)" -eq 1 ] || { echo 'FAIL: backup absent' >&2; exit 1; }
PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null
[ "$(grep -c '^reload$' "$MOCK_CALLS")" -eq 1 ] || { echo 'FAIL: no-op rerun reloaded service' >&2; exit 1; }
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq 20 ] || { echo 'FAIL: no-op rerun staged writes' >&2; exit 1; }
PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply --add-only >/dev/null
[ "$(grep -c '^reload$' "$MOCK_CALLS")" -eq 1 ] || { echo 'FAIL: unchanged add-only rerun reloaded service' >&2; exit 1; }
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq 20 ] || { echo 'FAIL: unchanged add-only rerun staged writes' >&2; exit 1; }
jq '.[0].outbounds |= map(select(.protocol!="hysteria"))' "$ROOT/tests/fixtures/forkop-xray.json" > "$w/partial-youtube.json"
sets_before=$(grep -c '^set$' "$MOCK_CALLS")
if PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$w/partial-youtube.json" --apply --add-only >/dev/null 2>&1; then
  echo 'FAIL: cron accepted a partial feed that lost a prior link' >&2; exit 1
fi
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq "$sets_before" ] || { echo 'FAIL: partial feed staged writes' >&2; exit 1; }
[ "$(wc -l < "$w/backups/owned-ids")" -eq 5 ] || exit 1
jq '.[2] as $new | . + [$new | .remarks="🇦🇱 New" | .outbounds[0].settings.vnext[0].address="fresh.test"]' "$ROOT/tests/fixtures/forkop-xray.json" > "$w/add-one.json"
if ! PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$w/add-one.json" --apply --add-only >/dev/null 2>&1; then
  echo 'FAIL: add-only refresh rejected an actual new link' >&2; exit 1
fi
[ "$(wc -l < "$w/backups/owned-ids")" -eq 6 ] || { echo 'FAIL: add-only ownership is not cumulative' >&2; exit 1; }
[ "$(grep -c '^delete=' "$MOCK_CALLS" 2>/dev/null || :)" -eq 0 ] || { echo 'FAIL: add-only refresh deleted an old link' >&2; exit 1; }
jq 'map(select(.remarks|contains("🇦🇱")|not))' "$ROOT/tests/fixtures/forkop-xray.json" > "$w/no-youtube.json"
sets_before=$(grep -c '^set$' "$MOCK_CALLS")
if PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$w/no-youtube.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: refresh removed all managed Youtube links' >&2; exit 1
fi
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq "$sets_before" ] || { echo 'FAIL: empty pool staged writes' >&2; exit 1; }
exec 8>"$w/backups/.apply.lock"
flock -n 8
if PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: concurrent apply did not honor lock' >&2; exit 1
fi
flock -u 8
printf 'do-not-truncate\n' > "$w/victim"
rm -f "$w/backups/.apply.lock"
ln -s "$w/victim" "$w/backups/.apply.lock"
if PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: symlink lock target was accepted' >&2; exit 1
fi
[ "$(cat "$w/victim")" = do-not-truncate ] || { echo 'FAIL: lock truncated symlink target' >&2; exit 1; }
rm -f "$w/backups/.apply.lock"
if MOCK_API_EMPTY=1 PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: no-op apply ignored absent live URLTest members' >&2; exit 1
fi
id=$(awk -F= '/^forkop\.fxj_[0-9a-f]+=connection_link$/ {k=$1;sub(/^forkop\./,"",k);print k;exit}' "$MOCK_STATE")
[ -n "$id" ] || exit 1
rm -f "$w/backups/owned-ids"
printf 'forkop.%s.uri=foreign-entry\n' "$id" >> "$MOCK_STATE"
sets_before=$(grep -c '^set$' "$MOCK_CALLS")
if PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: unowned fxj_ collision was overwritten' >&2; exit 1
fi
[ "$(grep -c '^set$' "$MOCK_CALLS")" -eq "$sets_before" ] || { echo 'FAIL: unowned fxj_ modified' >&2; exit 1; }
: > "$MOCK_STATE"
export MOCK_SIGNAL_SENT="$w/signal-sent"
reload_before=$(grep -c '^reload$' "$MOCK_CALLS")
if MOCK_SIGNAL_ON_FIRST_SET=1 PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: TERM after first UCI set returned success' >&2; exit 1
fi
[ "$(grep -c '^reload$' "$MOCK_CALLS")" -eq "$((reload_before+1))" ] || { echo 'FAIL: signal did not trigger rollback reload' >&2; exit 1; }
[ "$(cat "$w/config")" = fixture-config ] || { echo 'FAIL: backup not restored after signal' >&2; exit 1; }
: > "$MOCK_STATE"
jq '.[0].remarks += " \\ Lab"' "$ROOT/tests/fixtures/forkop-xray.json" > "$w/backslash.json"
jq -e -f "$ROOT/forkop-xray.jq" "$w/backslash.json" > "$MOCK_RECORDS"
if ! PATH="$w/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$w/backslash.json" --apply >/dev/null 2>&1; then
  echo 'FAIL: backslash in profile name broke live membership verification' >&2; exit 1
fi
echo 'PASS: apply writes five idempotent links, preserves groups, creates backup, verifies reload'
