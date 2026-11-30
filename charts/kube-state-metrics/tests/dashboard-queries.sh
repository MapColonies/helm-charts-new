#!/usr/bin/env bash
# Evaluates the main dashboard queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <panel title>: the panel's only query on one line, with the Grafana variables filled in
# (exporter in namespace ksm-ns, all namespaces and nodes)
expr() {
  jq -er --arg t "$1" '[.panels[] | (., .panels[]?) | select(.title == $t) | .targets[].expr]
    | if length == 1 then .[0] else error("expected one query") end' files/dashboards/kube-state-metrics.json \
    | sed -e 's/\$exporter/ksm-ns/g' -e 's/\$namespace/.*/g' -e 's/\$node/.*/g' | tr '\n' ' '
}
# namespace_var: the Namespace variable's selector as a query returning one series per namespace
namespace_var() {
  jq -er '.templating.list[] | select(.name == "namespace") | .definition' files/dashboards/kube-state-metrics.json \
    | sed -e 's/^label_values(\(.*\), exported_namespace)$/count by (exported_namespace) (\1)/' -e 's/\$exporter/ksm-ns/g'
}
quote() { printf "'%s'" "${1//\'/\'\'}"; }
declare -A q=(
  [RUNNING]="Pods running"
  [QUOTA]="CPU limits quota used (max)"
  [CPU_REQ]="CPU requested / allocatable"
  [POD_REQ]="Pods / allocatable"
  [NOT_READY]="Running pods not ready"
  [RESTARTS]="Container restarts (30m)"
  [RESTARTS_STAT]="Restarts (30m)"
  [NODES_NOT_READY]="Nodes not ready"
  [JOBS_FAILED]="Jobs with failed pods"
  [STS_READY]="StatefulSet ready replicas"
)
cp tests/dashboard-queries.test.yaml "$work/test.yaml"
for k in "${!q[@]}"; do
  e=$(expr "${q[$k]}") || fail "no single query in panel ${q[$k]}"
  E=$(quote "$e") K="__${k}__" awk '{ gsub(ENVIRON["K"], ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
  mv "$work/next.yaml" "$work/test.yaml"
done
e=$(namespace_var) || fail "no namespace variable query"
grep -q '^count by (exported_namespace) (' <<<"$e" || fail "namespace variable is not label_values(..., exported_namespace)"
E=$(quote "$e") awk '{ gsub(/__NS_VAR__/, ENVIRON["E"]); print }' "$work/test.yaml" > "$work/next.yaml"
mv "$work/next.yaml" "$work/test.yaml"
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
