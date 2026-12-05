#!/bin/sh
# Scheduled refresh: print and log only sanitized status, never links or identity.
set -u
umask 077
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1
logger_bin=${FORKOP_LOGGER:-/usr/bin/logger}
output=$(sh "$DIR/forkop-converter.sh" --apply --add-only 2>&1)
code=$?
if [ "$code" -eq 0 ]; then
    case "$output" in
        *'apply=no_changes'*) status=no_changes ;;
        *'apply=ok '*) status=updated ;;
        *) "$logger_bin" -t forkop-converter 'result=error code=1 unexpected_success=yes'; exit 1 ;;
    esac
    "$logger_bin" -t forkop-converter "result=$status"
    exit 0
fi
case "$output" in
    *'manual recovery required'*) recovery=' manual_recovery_required=yes' ;;
    *) recovery='' ;;
esac
"$logger_bin" -t forkop-converter "result=error code=$code$recovery"
exit "$code"
