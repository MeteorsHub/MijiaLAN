#!/usr/bin/env bash
# Keeps our changes to upstream's files small. Compares the working tree with the upstream commit merged last.
#   scripts/extensions/check_upstream.sh [upstream-ref]      (default: upstream/main)
set -euo pipefail
cd "$(dirname "$0")/../.."
REF="${1:-upstream/main}"
BASE="$(git merge-base HEAD "$REF")"
LIMITS=scripts/extensions/upstream_changes.txt
FAILED=0; TOTAL=0
while IFS=$'\t' read -r ADDED DELETED FILE; do
    [[ "$ADDED" == - ]] && { ADDED=1; DELETED=0; }
    COUNT=$((ADDED + DELETED)); TOTAL=$((TOTAL + COUNT))
    LIMIT="$(awk -v file="$FILE" '$1 == file { print $2 }' "$LIMITS")"
    if [[ -z "$LIMIT" ]]; then echo "NOT ALLOWED  $FILE (+$ADDED -$DELETED)"; FAILED=1
    elif (( COUNT > LIMIT )); then echo "OVER LIMIT   $FILE (+$ADDED -$DELETED, limit $LIMIT)"; FAILED=1
    else echo "ok           $FILE (+$ADDED -$DELETED)"; fi
done < <(git diff --numstat --no-renames --diff-filter=MDT "$BASE")
echo "$TOTAL changed lines in upstream files, compared with $(git log -1 --format='%h %s' "$BASE")"
exit "$FAILED"
