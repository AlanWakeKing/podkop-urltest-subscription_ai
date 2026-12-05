#!/bin/sh
# Standalone Forkop Xray JSON subscription converter. Default: read-only dry-run.
set -eu
umask 077
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
FILTER="$DIR/forkop-xray.jq"
INPUT=''
MODE=dry-run
ADD_ONLY=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --input) [ "$#" -ge 2 ] || { echo 'missing --input value' >&2; exit 2; }; INPUT=$2; shift 2 ;;
        --dry-run) MODE=dry-run; shift ;;
        --apply) MODE=apply; shift ;;
        --add-only) ADD_ONLY=1; shift ;;
        *) echo 'usage: forkop-converter.sh [--input JSON] [--dry-run|--apply [--add-only]]' >&2; exit 2 ;;
    esac
done
[ "$ADD_ONLY" -eq 0 ] || [ "$MODE" = apply ] || { echo '--add-only requires --apply' >&2; exit 2; }
[ -r "$FILTER" ] || { echo 'missing converter filter' >&2; exit 1; }
for program in jq uci mktemp awk; do command -v "$program" >/dev/null 2>&1 || { echo "missing prerequisite: $program" >&2; exit 1; }; done
work=$(mktemp -d /tmp/forkop-converter.XXXXXX) || exit 1
dirty=0
backup=''
cleanup_on_exit() {
    status=$1
    trap - EXIT HUP INT TERM
    if [ "$dirty" -eq 1 ]; then rollback || :; fi
    rm -rf "$work"
    exit "$status"
}
trap 'cleanup_on_exit $?' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [ -n "$INPUT" ]; then
    [ -r "$INPUT" ] || { echo 'input file not readable' >&2; exit 1; }
    cp "$INPUT" "$work/source.json" || exit 1
else
    [ -r /etc/podkop-update.conf ] && [ -s /etc/podkop-hwid ] || { echo 'subscription configuration or persisted identity missing' >&2; exit 1; }
    . /etc/podkop-update.conf
    [ -n "${SOURCE_1:-}" ] && [ -n "${SUBSCRIPTION_USER_AGENT:-}" ] || { echo 'SOURCE_1 or User-Agent missing' >&2; exit 1; }
    hwid=$(sed -n '1p' /etc/podkop-hwid | tr -d '\r\n')
    [ -n "$hwid" ] || { echo 'persisted identity is empty' >&2; exit 1; }
    release=$(sed -n "s/^DISTRIB_RELEASE=['\"]\{0,1\}\([^'\"]*\).*/\1/p" /etc/openwrt_release 2>/dev/null | sed -n '1p')
    model=$(uname -m)
    command -v curl >/dev/null 2>&1 || { echo 'curl missing' >&2; exit 1; }
    set -- -fsS --max-time 25 -A "$SUBSCRIPTION_USER_AGENT" -H "X-HWID: $hwid" \
        -H "X-Device-OS: ${X_DEVICE_OS:-OpenWrt}" \
        -H "X-Ver-OS: ${X_VER_OS:-$release}" \
        -H "X-Device-Model: ${X_DEVICE_MODEL:-$model}"
    [ -z "${X_OS:-}" ] || set -- "$@" -H "X-OS: $X_OS"
    [ -z "${X_MODEL:-}" ] || set -- "$@" -H "X-Model: $X_MODEL"
    case "$SOURCE_1" in https://*) ;; *) echo 'subscription must use HTTPS' >&2; exit 1;; esac
    status=$(curl "$@" "$SOURCE_1" -o "$work/source.json" -w '%{http_code}' 2>/dev/null) || {
        echo 'subscription fetch failed; Forkop unchanged' >&2; exit 1;
    }
    [ "$status" = 200 ] || { echo 'subscription redirected or returned non-200 status; Forkop unchanged' >&2; exit 1; }
fi
if ! jq -e -f "$FILTER" "$work/source.json" > "$work/records.json" 2>/dev/null; then
    echo 'Xray JSON invalid or contains unsupported/malformed supported links; Forkop unchanged' >&2; exit 1
fi
if ! jq -e '.records|length>0' "$work/records.json" >/dev/null; then
    echo 'no usable profiles; Forkop unchanged' >&2; exit 1
fi
uci -X -q show forkop > "$work/uci" || { echo 'Forkop UCI unavailable' >&2; exit 1; }
awk -F= '
    /^forkop\.[^.]+=section$/ {k=$1;sub(/^forkop\./,"",k); sec[k]=1}
    /^forkop\.[^.]+=urltest$/ {k=$1;sub(/^forkop\./,"",k); url[k]=1}
    /^forkop\.[^.]+\.(label|section|server_filter_mode)=/ {
      split($1,p,".");v=$2;gsub(/\047/,"",v);
      if(p[3]=="label") label[p[2]]=v;
      if(p[3]=="section") owner[p[2]]=v;
      if(p[3]=="server_filter_mode") mode[p[2]]=v;
    }
    END {
      for(s in sec) if(label[s]=="Youtube"||label[s]=="Gemini"||label[s]=="AI"||label[s]=="Other") {
        n=0;u_id="";filter="all";
        for(u in url) if(owner[u]==s) {n++;u_id=u; if(mode[u]!="") filter=mode[u]}
        if(n!=1) {print "invalid_destination=" label[s] > "/dev/stderr";exit 1}
        print label[s] " " s " " u_id " " filter
      }
    }
' "$work/uci" > "$work/destinations" || { echo 'Forkop URLTest destination inventory failed' >&2; exit 1; }
[ "$(wc -l < "$work/destinations")" -eq 4 ] || { echo 'expected four unique Forkop sections with URLTest' >&2; exit 1; }
for pool in Youtube Gemini AI Other; do
    counts=$(jq -r --arg pool "$pool" '
        [.records[]|select(.section==$pool)|.uri] as $rows |
        "links=\($rows|length) vless_tcp=\([$rows[]|select(startswith("vless://") and contains("type=tcp"))]|length) vless_grpc=\([$rows[]|select(startswith("vless://") and contains("type=grpc"))]|length) hysteria2=\([$rows[]|select(startswith("hysteria2://"))]|length)"
    ' "$work/records.json")
    filter_mode=$(awk -v pool="$pool" '$1==pool {print $4}' "$work/destinations")
    printf 'pool=%s %s filter=%s\n' "$pool" "$counts" "$filter_mode"
done
jq -r '"profiles=\(.source_profiles) xhttp_skipped=\(.skipped_xhttp) unmatched_profiles=\(.skipped_unmatched) imported_links=\(.records|length)"' "$work/records.json"
if [ "$MODE" = dry-run ]; then
    echo 'dry_run=ok; no UCI, service, or cron changes'
    exit 0
fi
for program in sha256sum cut base64 forkop flock; do command -v "$program" >/dev/null 2>&1 || { echo "missing prerequisite: $program" >&2; exit 1; }; done
backup_dir=${FORKOP_BACKUP_DIR:-/etc/forkop-xray-backups}
[ ! -L "$backup_dir" ] && mkdir -p "$backup_dir" && chmod 700 "$backup_dir" || {
    echo 'invalid private backup directory' >&2; exit 1;
}
lock_path="$backup_dir/.apply.lock"
[ ! -L "$lock_path" ] || { echo 'symlink converter lock refused' >&2; exit 1; }
exec 9>>"$lock_path" || { echo 'cannot open converter lock' >&2; exit 1; }
flock -n 9 || { echo 'another Forkop converter apply is running; unchanged' >&2; exit 1; }
# Never discard or silently commit somebody else's staged UCI edits.
[ -z "$(uci -q changes forkop)" ] || { echo 'Forkop has pending UCI changes; refusing apply' >&2; exit 1; }
config_path=${FORKOP_CONFIG_PATH:-/etc/config/forkop}
[ -s "$config_path" ] || { echo 'Forkop config missing' >&2; exit 1; }
manifest="$backup_dir/owned-ids"
awk -F= '$1 ~ /^forkop\.fxj_[0-9a-f]+$/ && $2=="connection_link" {id=$1;sub(/^forkop\./,"",id);print id}' "$work/uci" > "$work/previous"
if [ -e "$manifest" ]; then
    [ -f "$manifest" ] && [ ! -L "$manifest" ] || { echo 'invalid ownership manifest' >&2; exit 1; }
    if ! awk '/^fxj_[0-9a-f]+$/ && length($0)==24 {next} {exit 1}' "$manifest"; then
        echo 'invalid ownership manifest contents' >&2; exit 1
    fi
    cp "$manifest" "$work/previous-manifest" || exit 1
fi
while IFS= read -r existing_id; do
    if [ ! -f "$manifest" ] || ! grep -qxF "$existing_id" "$manifest"; then
        echo 'foreign fxj_ section exists; refusing to overwrite or prune' >&2; exit 1
    fi
done < "$work/previous"
for pool in Youtube Gemini AI Other; do : > "$work/old-$pool"; done
while IFS= read -r existing_id; do
    parent=$(uci -q get "forkop.$existing_id.section") || { echo 'managed link has no section' >&2; exit 1; }
    pool=$(awk -v parent="$parent" '$2==parent {print $1}' "$work/destinations")
    [ -n "$pool" ] || { echo 'managed link belongs to unknown section' >&2; exit 1; }
    printf '%s\n' "$existing_id" >> "$work/old-$pool"
done < "$work/previous"
for pool in Youtube Gemini AI Other; do
    previous_count=$(wc -l < "$work/old-$pool")
    new_count=$(jq --arg pool "$pool" '[.records[]|select(.section==$pool)]|length' "$work/records.json")
    if [ "$previous_count" -gt 0 ] && [ "$new_count" -eq 0 ]; then
        echo "refusing to empty previously managed $pool URLTest pool; Forkop unchanged" >&2
        exit 1
    fi
done
if [ "$ADD_ONLY" -eq 1 ]; then
    jq -r '.records[]|[.section,(.uri|@base64)]|@tsv' "$work/records.json" > "$work/prospective.tsv" || exit 1
    : > "$work/prospective-ids"
    tab=$(printf '\t')
    while IFS="$tab" read -r pool encoded_uri; do
        uri=$(printf '%s' "$encoded_uri" | base64 -d) || exit 1
        digest=$(printf '%s\n%s' "$pool" "$uri" | sha256sum | cut -c1-20)
        printf 'fxj_%s\n' "$digest" >> "$work/prospective-ids"
    done < "$work/prospective.tsv"
    while IFS= read -r existing_id; do
        if ! grep -qxF "$existing_id" "$work/prospective-ids"; then
            echo 'subscription dropped or changed a managed link; scheduled add-only refresh unchanged' >&2
            exit 1
        fi
    done < "$work/previous"
fi
backup="$backup_dir/forkop-$(date '+%Y%m%d-%H%M%S')-$$.conf"
cp "$config_path" "$backup" && chmod 600 "$backup" || { echo 'backup failed; Forkop unchanged' >&2; exit 1; }
rollback() {
    [ "$dirty" -eq 1 ] || return 0
    echo 'apply failed; restoring Forkop UCI backup' >&2
    restored=1
    if cp "$backup" "$config_path"; then
        uci -q revert forkop >/dev/null 2>&1 || :
        if ! forkop reload >/dev/null 2>&1; then
            echo 'service reload after restore failed; manual recovery required' >&2
            restored=0
        fi
    else
        echo 'backup restore failed; manual recovery required' >&2
        restored=0
    fi
    if [ "${manifest_updated:-0}" -eq 1 ]; then
        if [ -f "$work/previous-manifest" ]; then
            if ! cp "$work/previous-manifest" "$manifest"; then
                echo 'ownership manifest restore failed' >&2
                restored=0
            fi
        elif ! rm -f "$manifest"; then
            echo 'ownership manifest restore failed' >&2
            restored=0
        fi
    fi
    [ "$restored" -eq 1 ] || return 1
    dirty=0
}
manifest_updated=0
# The importer owns only fxj_* connection_link sections. All subscriptions,
# user links, URLTest groups, routes and filters remain unchanged.
jq -r '.records[]|[.section,(.name|@base64),(.uri|@base64)]|@tsv' "$work/records.json" > "$work/links.tsv" || exit 1
: > "$work/wanted"
changed=0
tab=$(printf '\t')
while IFS="$tab" read -r pool encoded_name encoded_uri; do
    name=$(printf '%s' "$encoded_name" | base64 -d) || exit 1
    uri=$(printf '%s' "$encoded_uri" | base64 -d) || exit 1
    [ -n "$pool" ] && [ -n "$uri" ] || { rollback; exit 1; }
    target=$(awk -v label="$pool" '$1==label {print $2}' "$work/destinations")
    [ -n "$target" ] || { rollback; exit 1; }
    digest=$(printf '%s\n%s' "$pool" "$uri" | sha256sum | cut -c1-20)
    case "$digest" in ''|*[!0-9a-f]*) rollback; exit 1;; esac
    id="fxj_$digest"
    printf '%s\n' "$id" >> "$work/wanted"
    old_type=$(uci -q get "forkop.$id" 2>/dev/null || :)
    [ -z "$old_type" ] || [ "$old_type" = connection_link ] || { echo 'managed ID collides with existing UCI section' >&2; rollback; exit 1; }
    old_section=$(uci -q get "forkop.$id.section" 2>/dev/null || :)
    old_name=$(uci -q get "forkop.$id.name" 2>/dev/null || :)
    old_uri=$(uci -q get "forkop.$id.uri" 2>/dev/null || :)
    if [ "$old_type" = connection_link ] && [ "$old_section" = "$target" ] && [ "$old_name" = "$name" ] && [ "$old_uri" = "$uri" ]; then
        continue
    fi
    dirty=1
    if ! uci set "forkop.$id=connection_link" >/dev/null 2>&1 ||
       ! uci set "forkop.$id.section=$target" >/dev/null 2>&1 ||
       ! uci set "forkop.$id.name=$name" >/dev/null 2>&1 ||
       ! uci set "forkop.$id.uri=$uri" >/dev/null 2>&1; then rollback; exit 1; fi
    changed=$((changed + 1))
done < "$work/links.tsv"
if [ "$ADD_ONLY" -eq 0 ]; then
    while IFS= read -r id; do
        if ! grep -qxF "$id" "$work/wanted"; then
            dirty=1
            uci -q delete "forkop.$id" >/dev/null 2>&1 || { rollback; exit 1; }
            changed=$((changed + 1))
        fi
    done < "$work/previous"
fi
if [ "$changed" -gt 0 ]; then
    if ! uci commit forkop >/dev/null 2>&1 || ! forkop reload >/dev/null 2>&1; then
        rollback
        exit 1
    fi
fi
# Read back the live URLTest membership, not merely the staged UCI entries.
healthy=0
attempt=0
while [ "$attempt" -lt 6 ]; do
    attempt=$((attempt + 1))
    if forkop clash_api GET /proxies > "$work/proxies" 2>/dev/null &&
       jq -e 'select(.status==200) | (.body|fromjson).proxies|type=="object"' "$work/proxies" >/dev/null 2>&1; then
        healthy=1
        break
    fi
    sleep 2
done
if [ "$healthy" -eq 0 ]; then
    [ "$changed" -eq 0 ] || rollback
    exit 1
fi
for pool in Youtube Gemini AI Other; do
    if ! jq -e --slurpfile expected "$work/records.json" --arg pool "$pool" '
        select(.status==200) | (.body|fromjson).proxies |
        [to_entries[]|select(.value.type=="URLTest" and (.key|startswith($pool+"/")))] as $groups |
        ($expected[0].records|map(select(.section==$pool)|$pool+"/"+.name)) as $wanted |
        if ($groups|length)!=1 then false
        else ($groups[0].value.all//[]) as $members |
             all($wanted[]; . as $tag | ($members|index($tag)) != null)
        end
    ' "$work/proxies" >/dev/null 2>&1; then
        echo "URLTest membership verification failed for $pool" >&2
        [ "$changed" -eq 0 ] || rollback
        exit 1
    fi
done
if [ "$changed" -eq 0 ]; then
    rm -f "$backup"
    echo 'apply=no_changes; live URLTest membership verified; no reload'
    exit 0
fi
if [ "$ADD_ONLY" -eq 1 ]; then
    cat "$work/previous" "$work/wanted" | sort -u > "$work/owned-new" || { rollback; exit 1; }
else
    sort -u "$work/wanted" > "$work/owned-new" || { rollback; exit 1; }
fi
manifest_updated=1
if ! cp "$work/owned-new" "$backup_dir/.owned-ids.$$.new" ||
   ! chmod 600 "$backup_dir/.owned-ids.$$.new" ||
   ! mv "$backup_dir/.owned-ids.$$.new" "$manifest"; then
    rollback
    exit 1
fi
dirty=0
echo "apply=ok imported_links=$(jq -r '.records|length' "$work/records.json") backup=$backup"
