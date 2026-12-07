#!/usr/bin/env bash
# Evaluates the status queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <file> <panel title> [namespaces] [refId]: the panel's query (its only one, or the one with
# refId) on one line, with the Grafana variables filled in (team infra, the namespaces regex or all,
# all parts, a 1h range at a 1m step)
expr() {
  jq -er --arg t "$2" --arg r "${4:-}" '[.panels[] | (., .panels[]?) | select(.title == $t) | .targets[]
    | select($r == "" or .refId == $r) | .expr]
    | if length == 1 then .[0] else error("expected one query") end' "files/dashboards/$1" \
    | sed -e 's/\${team}/infra/g' -e "s/\\\$Namespace/${3:-.*}/g" -e 's/\$part_of/.*/g' -e 's/\$__range/1h/g' -e 's/\$__interval/1m/g' | tr '\n' ' '
}
quote() { printf "'%s'" "${1//\'/\'\'}"; }
declare -A q=(
  [STATUS]="status-team.json|Status"
  [UPTIME]="status-team.json|Uptime"
  [TEAM_STATUS]="status-overview.json|Team status"
  [SERVICES]="status-team.json|Services with downtime"
  [STATUS_PROD]="status-team.json|Status|infra-services"
  [TEAM_STATUS_PROD]="status-overview.json|Team status|infra-services"
  [TEAM_UPTIME]="status-overview.json|Uptime by team (%)"
  [ENDPOINTS]="status-overview.json|Customer endpoints (blackbox probes)"
  [ENDPOINTS_PROD]="status-overview.json|Customer endpoints (blackbox probes)|infra-services"
  [FAILING]="status-overview.json|Failing probes||A"
  [FAILING_STATUS]="status-overview.json|Failing probes||B"
)
cp tests/dashboard-queries.test.yaml "$work/test.yaml"
for k in "${!q[@]}"; do
  IFS='|' read -r file title ns ref <<<"${q[$k]}"
  e=$(expr "$file" "$title" "$ns" "$ref") || fail "no single query in ${q[$k]}"
  E=$(quote "$e") K="__${k}__" awk '{ gsub(ENVIRON["K"], ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
  mv "$work/next.yaml" "$work/test.yaml"
done
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
