#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
fixture="$ROOT/tests/fixtures/forkop-xray.json"
filter="$ROOT/forkop-xray.jq"
[ -s "$filter" ] || { echo 'RED: converter jq filter missing' >&2; exit 1; }
result=$(jq -e -f "$filter" "$fixture")
printf '%s' "$result" | jq -e '(.records | length)==5 and (.skipped_xhttp == 1) and (.skipped_unmatched == 1) and ([.records[].section]|sort)==["AI","Gemini","Other","Youtube","Youtube"]' >/dev/null
printf '%s' "$result" | jq -e '[.records[].uri] | all(.[]; startswith("vless://") or startswith("hysteria2://"))' >/dev/null
printf '%s' "$result" | jq -e '[.records[]|select(.section=="Gemini")|.uri] | length == 1 and (.[0]|contains("type=grpc") and contains("serviceName=grpc%2Fpath"))' >/dev/null
printf '%s' "$result" | jq -e '[.records[]|select(.section=="Youtube")|.uri] | any(.[]; contains("flow=xtls-rprx-vision")) and any(.[]; startswith("hysteria2://") and contains("alpn=h3") and contains("fp=chrome"))' >/dev/null
printf '%s' "$result" | jq -e '[.records[].name] | all(.[]; (startswith("Xray ")|not)) and any(.[]; contains("🇦🇱 Albania YOUTUBE NO ADS"))' >/dev/null
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
jq '.[1].outbounds[0].streamSettings.grpcSettings.multiMode = true' "$fixture" > "$work/multimode.json"
if jq -e -f "$filter" "$work/multimode.json" >/dev/null 2>&1; then
  echo 'FAIL: gRPC multiMode silently converted to gun' >&2; exit 1
fi
for scenario in multi-vnext multi-users unknown-grpc hy2-obfs hy2-reno hy2-resumption duplicate-name; do
  case "$scenario" in
    multi-vnext) edit='.[1].outbounds[0].settings.vnext |= . + [.[0]]' ;;
    multi-users) edit='.[1].outbounds[0].settings.vnext[0].users |= . + [.[0]]' ;;
    unknown-grpc) edit='.[1].outbounds[0].streamSettings.grpcSettings.extraSetting="unsupported"' ;;
    hy2-obfs) edit='.[0].outbounds[2].streamSettings.hysteriaSettings.obfs={type:"salamander"}' ;;
    hy2-reno) edit='.[0].outbounds[2].streamSettings.finalmask.quicParams.congestion="reno"' ;;
    hy2-resumption) edit='.[0].outbounds[2].streamSettings.tlsSettings.enableSessionResumption=true' ;;
    duplicate-name) edit='.[0] as $dup | . + [$dup] | .[-1].outbounds[1].settings.vnext[0].address="different.test"' ;;
  esac
  jq "$edit" "$fixture" > "$work/$scenario.json"
  if jq -e -f "$filter" "$work/$scenario.json" >/dev/null 2>&1; then
    echo "FAIL: unsupported or ambiguous $scenario was imported" >&2; exit 1
  fi
done
for label in 'Germany #2' 'Germany # 5' 'Poland #1' 'Poland # 2' Finland Sweden Vena; do
  jq --arg label "$label" '.[1].remarks=$label' "$fixture" > "$work/label.json"
  if ! jq -e -f "$filter" "$work/label.json" | jq -e '[.records[]|select(.section=="Gemini")]|length==1' >/dev/null; then
    echo "FAIL: Gemini profile matcher missed $label" >&2; exit 1
  fi
done
printf '%s\n' 'PASS: JSON fanout, pool mapping, XHTTP exclusion, VLESS TCP/gRPC and Hysteria2'
