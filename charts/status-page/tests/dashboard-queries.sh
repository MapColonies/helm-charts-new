#!/usr/bin/env bash
# Evaluates the status queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# The dashboards as the chart renders them: without environments (one "All" environment), and with a
# prod and a dev environment (dev probes: targets with "-dev"; dev releases: "-dev" releases in prod
# namespaces; "-qa" / "-int" releases in no environment).
# render <dir> [helm args]: write each rendered dashboard to <dir>/<file>
render() {
  local dir=$1 out f; shift; mkdir "$dir"
  out=$(helm template t . "$@")
  for f in status-overview.json status-team.json; do
    awk -v key="  $f: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }' <<<"$out" > "$dir/$f"
    jq -e . "$dir/$f" >/dev/null || fail "$f: not rendered"
  done
}
render "$work/All"
render "$work/envs" --set-json 'dashboards.environments=[{"name":"prod","namespaces":["prod","infra-services"]},{"name":"dev","namespaces":["infra-dev","raster-dev"],"probeTargets":".*-dev([.:/].*)?","releases":".*-dev"}]' \
  --set dashboards.excludeReleases='.*-(qa|int)'

# expr <file> <panel title> [environment] [refId]: the panel's query (its only one, or the one with
# refId) on one line, with the Grafana variables filled in (team infra, the environment: All, or prod /
# dev of the rendered environments, all parts, a 1h range at a 1m step)
expr() {
  local env=${3:-All} dir=envs
  [ "$env" = All ] && dir=All
  jq -er --arg t "$2" --arg r "${4:-}" --arg env "$env" '
    (.templating.list[] | select(.name == "environment") | .query | split(",") | map(split(" : ") | {(.[0]): .[1]}) | add) as $opts
    | [.panels[] | (., .panels[]?) | select(.title == $t) | .targets[] | select($r == "" or .refId == $r) | .expr]
    | if length == 1 then .[0] else error("expected one query") end
    | gsub("\\$\\{environment:text\\}"; $env) | gsub("\\$environment"; $opts[$env])' "$work/$dir/$1" \
    | sed -e 's/\${team}/infra/g' -e 's/\$part_of/.*/g' -e 's/\$__range/1h/g' -e 's/\$__interval/1m/g' | tr '\n' ' '
}
quote() { printf "'%s'" "${1//\'/\'\'}"; }
declare -A q=(
  [STATUS]="status-team.json|Status"
  [UPTIME]="status-team.json|Uptime"
  [TEAM_STATUS]="status-overview.json|Team status"
  [SERVICES]="status-team.json|Services with downtime"
  [STATUS_PROD]="status-team.json|Status|prod"
  [TEAM_STATUS_PROD]="status-overview.json|Team status|prod"
  [TEAM_UPTIME]="status-overview.json|Uptime by team (%)"
  [ENDPOINTS]="status-overview.json|Customer endpoints (blackbox probes)"
  [ENDPOINTS_PROD]="status-overview.json|Customer endpoints (blackbox probes)|prod"
  [ENDPOINTS_DEV]="status-overview.json|Customer endpoints (blackbox probes)|dev"
  [TEAM_STATUS_DEV]="status-overview.json|Team status|dev"
  [STATUS_DEV]="status-team.json|Status|dev"
  [ISSUES_PROD]="status-team.json|Service issues|prod|A"
  [ISSUES_DEV]="status-team.json|Service issues|dev|A"
  [FAILING]="status-overview.json|Endpoint issues||A"
  [ISSUES]="status-team.json|Service issues||A"
  [ISSUES_UP]="status-team.json|Service issues||B"
  [ISSUES_REPLICAS]="status-team.json|Service issues||C"
  [FAILING_STATUS]="status-overview.json|Endpoint issues||B"
  [ALERT_SINCE_PROD]="status-overview.json|Firing alerts|prod|A"
  [ALERT_FOR_PROD]="status-overview.json|Firing alerts|prod|B"
)
cp tests/dashboard-queries.test.yaml "$work/test.yaml"
for k in "${!q[@]}"; do
  IFS='|' read -r file title env ref <<<"${q[$k]}"
  e=$(expr "$file" "$title" "$env" "$ref") || fail "no single query in ${q[$k]}"
  E=$(quote "$e") K="__${k}__" awk '{ gsub(ENVIRON["K"], ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
  mv "$work/next.yaml" "$work/test.yaml"
done
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
