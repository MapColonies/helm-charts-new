#!/usr/bin/env bash
# Evaluates the overview's expiry band counts and the expiration stat and table against tests/dashboard-queries.test.yaml.
# Usage: PROMTOOL=/path/to/promtool tests/dashboard-queries.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PROMTOOL:?set PROMTOOL to the promtool binary path}"
fail() { echo "FAIL: $1" >&2; exit 1; }
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# expr <dashboard file> <panel title>: the panel's query, with the Grafana variables filled in
expr() {
  jq -er --arg t "$2" '[.panels[] | select(.title == $t) | .targets[].expr] | if length == 1 then .[0] else error("expected one query") end' "files/dashboards/$1" \
    | sed -e 's/\$secret_namespace/.*/g' -e 's/\$secret_name/.*/g' -e 's/\$namespace/cert-ns/g'
}
within=$(expr cert-exporter-overview.json "Expire within 6 months") || fail "no 6 months query"
middle=$(expr cert-exporter-overview.json "Expire in 6–12 months") || fail "no 6–12 months query"
after=$(expr cert-exporter-overview.json "Expire after 1 year") || fail "no 1 year query"
stat=$(expr certificate-expiration.json "Days Until Certificate Expiry") || fail "no expiry stat query"
table=$(expr certificate-expiration.json "Certificates Expiring Within 30 Days") || fail "no expiring table query"

quote() { printf "'%s'" "${1//\'/\'\'}"; }
A=$(quote "$within") B=$(quote "$middle") C=$(quote "$after") S=$(quote "$stat") T=$(quote "$table") \
  awk '{ gsub(/__WITHIN__/, ENVIRON["A"]); gsub(/__MIDDLE__/, ENVIRON["B"]); gsub(/__AFTER__/, ENVIRON["C"]);
         gsub(/__STAT__/, ENVIRON["S"]); gsub(/__TABLE__/, ENVIRON["T"]); print }' \
  tests/dashboard-queries.test.yaml > "$work/test.yaml"
"$PROMTOOL" test rules "$work/test.yaml" || fail "dashboard query tests"
echo "OK"
