#!/usr/bin/env bash
# Evaluates the expiry band counts of the cert-exporter overview against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
dashboard=files/dashboards/cert-exporter-overview.json

# expr <panel title>: the panel's query, with the Grafana variables filled in
expr() {
  jq -er --arg t "$1" '[.panels[] | select(.title == $t) | .targets[].expr] | if length == 1 then .[0] else error("expected one query") end' "$dashboard" \
    | sed -e 's/\$namespace/cert-ns/g'
}
within=$(expr "Expire within 6 months") || fail "no 6 months query"
middle=$(expr "Expire in 6–12 months") || fail "no 6–12 months query"
after=$(expr "Expire after 1 year") || fail "no 1 year query"

quote() { printf "'%s'" "${1//\'/\'\'}"; }
A=$(quote "$within") B=$(quote "$middle") C=$(quote "$after") \
  awk '{ gsub(/__WITHIN__/, ENVIRON["A"]); gsub(/__MIDDLE__/, ENVIRON["B"]); gsub(/__AFTER__/, ENVIRON["C"]); print }' \
  tests/dashboard-queries.test.yaml > "$work/test.yaml"
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
