#!/usr/bin/env bash
# Evaluates the queue usage, average batch size, instance count and Spans flow node queries against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <panel title> [refId]: the panel's query on one line, without comments, with the Grafana variables filled in
expr() {
  jq -er --arg t "$1" --arg r "${2:-}" '[.panels[] | (., .panels[]?) | select(.title == $t) | .targets[] | select($r == "" or .refId == $r) | .expr]
    | if length == 1 then .[0] else error("expected one query") end' \
    files/dashboards/opentelemetry-collector.json \
    | sed -e 's/#.*$//' -e 's/\$namespace/otel-ns/g' -e 's/\$collector/otel/g' -e 's/\$exporter/.*/g' -e 's/\$processor/.*/g' \
          -e 's/\$grouping//g' -e 's/\$__rate_interval/2m/g' | tr '\n' ' '
}
usage=$(expr "Exporter Queue Usage") || fail "no queue usage query"
batch=$(expr "Average batch size") || fail "no average batch size query"
count=$(expr "Service Instance Count") || fail "no instance count query"
nodes=$(expr "Spans Flow" nodes) || fail "no Spans flow nodes query"

quote() { printf "'%s'" "${1//\'/\'\'}"; }
U=$(quote "$usage") B=$(quote "$batch") C=$(quote "$count") N=$(quote "$nodes") \
  awk '{ gsub(/__USAGE__/, ENVIRON["U"]); gsub(/__BATCH__/, ENVIRON["B"]); gsub(/__COUNT__/, ENVIRON["C"]); gsub(/__NODES__/, ENVIRON["N"]); print }' \
  tests/dashboard-queries.test.yaml > "$work/test.yaml"
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
