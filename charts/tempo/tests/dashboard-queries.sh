#!/usr/bin/env bash
# Evaluates the rewritten dashboard queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <file> <panel title> <refId> [n]: the n-th (default first) matching panel's query on one line,
# with the Grafana variables filled in (Tempo in namespace tempo-ns, all components)
expr() {
  jq -er --arg t "$2" --arg r "$3" --argjson n "${4:-0}" '[.panels[] | (., .panels[]?) | select(.title == $t)][$n].targets[] | select(.refId == $r) | .expr' \
    "files/dashboards/$1" | sed -e 's/\$namespace/tempo-ns/g' -e 's/\$component/.*/g' -e 's/\$__rate_interval/2m/g' | tr '\n' ' '
}
quote() { printf "'%s'" "${1//\'/\'\'}"; }
declare -A q=(
  [CPU]="tempo-resources.json|CPU (cores)|A"
  [CPU_LIMIT]="tempo-resources.json|CPU (cores)|B"
  [UNAVAILABLE_DEPLOY]="tempo-rollout-progress.json|Unhealthy pods|A"
  [UNREADY_STS]="tempo-rollout-progress.json|Unhealthy pods|B"
  [VERSIONS]="tempo-rollout-progress.json|Pods count per version|A"
  [RESTARTS]="tempo-operational.json|Container Restarts|A"
  [ROLLOUT_STS]="tempo-rollout-progress.json|Rollout progress|A"
  [SEARCH_QPS_FRONTEND]="tempo-operational.json|Search Queries/Sec (Query Frontend)|A"
  [SEARCH_QPS_QUERIER]="tempo-operational.json|Search Queries/Sec (Querier)|A"
)
cp tests/dashboard-queries.test.yaml "$work/test.yaml"
for k in "${!q[@]}"; do
  IFS='|' read -r f t r <<<"${q[$k]}"
  e=$(expr "$f" "$t" "$r") || fail "no query $r in $f / $t"
  E=$(quote "$e") K="__${k}__" awk '{ gsub(ENVIRON["K"], ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
  mv "$work/next.yaml" "$work/test.yaml"
done
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
