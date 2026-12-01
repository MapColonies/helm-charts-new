#!/usr/bin/env bash
# Evaluates the status queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <file> <panel title>: the panel's only query on one line, with the Grafana variables filled in
# (all namespaces and parts, a 1h time range at a 1m step)
expr() {
  jq -er --arg t "$2" '[.panels[] | (., .panels[]?) | select(.title == $t) | .targets[].expr]
    | if length == 1 then .[0] else error("expected one query") end' "files/dashboards/$1" \
    | sed -e 's/\$Namespace/.*/g' -e 's/\$part_of/.*/g' -e 's/\$__range/1h/g' -e 's/\$__interval/1m/g' | tr '\n' ' '
}
quote() { printf "'%s'" "${1//\'/\'\'}"; }
declare -A q=(
  [STATUS]="status-infra.json|Status"
  [UPTIME]="status-infra.json|Uptime"
  [TEAM_STATUS]="status-overview.json|Team status"
  [SERVICES]="status-infra.json|Services"
)
cp tests/dashboard-queries.test.yaml "$work/test.yaml"
for k in "${!q[@]}"; do
  e=$(expr "${q[$k]%%|*}" "${q[$k]#*|}") || fail "no single query in ${q[$k]}"
  E=$(quote "$e") K="__${k}__" awk '{ gsub(ENVIRON["K"], ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
  mv "$work/next.yaml" "$work/test.yaml"
done
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
