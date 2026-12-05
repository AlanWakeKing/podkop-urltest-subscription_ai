#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/uci" <<'EOF'
#!/bin/sh
[ "$*" = '-X -q show forkop' ] || { echo "WRITE_OR_UNKNOWN_UCI" >&2; exit 99; }
cat <<'CONFIG'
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
forkop.u2.server_filter_mode='exclude'
forkop.u3=urltest
forkop.u3.section='gamma'
forkop.u4=urltest
forkop.u4.section='delta'
CONFIG
EOF
chmod +x "$work/bin/uci"
[ -s "$ROOT/forkop-converter.sh" ] || { echo 'RED: CLI missing' >&2; exit 1; }
output=$(PATH="$work/bin:$PATH" sh "$ROOT/forkop-converter.sh" --input "$ROOT/tests/fixtures/forkop-xray.json" --dry-run)
printf '%s\n' "$output" | grep -q '^pool=Youtube links=2 vless_tcp=1 vless_grpc=0 hysteria2=1'
printf '%s\n' "$output" | grep -q '^pool=Gemini links=1 vless_tcp=0 vless_grpc=1 hysteria2=0'
printf '%s\n' "$output" | grep -q '^pool=AI links=1'
printf '%s\n' "$output" | grep -q '^pool=Other links=1'
printf '%s\n' "$output" | grep -q 'xhttp_skipped=1'
printf '%s\n' "$output" | grep -q '^dry_run=ok'
case "$output" in *secret-hy2*|*youtube.test*) echo 'FAIL: credential or endpoint leaked' >&2; exit 1;; esac
printf '%s\n' 'PASS: CLI dry-run validates existing URLTest groups without writes or leaking links'
