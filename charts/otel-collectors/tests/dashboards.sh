#!/usr/bin/env bash
# Tests the rendered otel-collectors dashboard ConfigMap.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/otel-collectors"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/otel-collectors/"
printf 'apiVersion: v2\nname: otel-collectors\nversion: 0.0.0\n' > "$tmp/otel-collectors/Chart.yaml"
render() { helm template infra-otel "$tmp/otel-collectors" --namespace infra-x "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
folder() { sed -n 's/^    mapcolonies.io\/grafana-dashboards-folder: "\(.*\)"$/\1/p' <<<"$1"; }
dashboards_cm() { grep -c '^  name: infra-otel-dashboards$' <<<"$1" || true; }
declare -A uids=([opentelemetry-collector.json]=BKf2sowmj)
file=opentelemetry-collector.json
source_json="$src/files/dashboards/$file"
copy="$tmp/otel-collectors/files/dashboards/$file"
# dashboard_json [file]: one rendered dashboard's JSON (default: $file), read from stdin
dashboard_json() {
  awk -v key="  ${1:-$file}: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'
}
# Every panel query has at least one {...} selector, every selector filters on the namespace (dev
# Prometheus also scrapes prod) and on the collector (Alloy exports the same otelcol_* names in the
# same namespaces), and no metric is used without a selector (comments, strings, selectors, ranges
# and by/on label lists are removed; an identifier left that isn't a function call or keyword is a bare metric).
scoped() {
  jq -e '
    def bare_metrics:
      gsub("#[^\n]*"; "") | gsub("\"(?:[^\"\\\\]|\\\\.)*\""; "\"\"") | gsub("[{][^}]*[}]"; "{}") | gsub("\\[[^\\]]*\\]"; "[]")
      | gsub("\\b(?:by|without|on|ignoring|group_left|group_right)\\s*\\([^)]*\\)"; " ")
      | [scan("(?<![\\w:.$])[a-zA-Z_:][\\w:]*(?!\\s*[({\\w:])")]
      | map(select(test("^(?:by|without|on|ignoring|group_left|group_right|and|or|unless|bool|offset|atan2|inf|nan|Inf|NaN)$") | not));
    [.panels[] | (., .panels[]?) | .targets[]?.expr] | length > 0 and all(.[];
      ([scan("[{][^}]*[}]")] | length > 0 and all(.[];
        contains("namespace=~\"$namespace\"") and contains("app_kubernetes_io_name=~\"$collector\"")))
      and (bare_metrics | length == 0))' >/dev/null
}
# The receiver, processor and exporter pickers (definition and query) filter on the namespace and the
# collector too: Alloy's otelcol_* series in the same namespace would add its components to the lists.
pickers_scoped() {
  jq -e '[.templating.list[] | select(.name == "receiver" or .name == "processor" or .name == "exporter") | .definition, (.query | if type == "object" then .query else . end)]
    | length == 6 and all(.[]; contains("namespace=~\"$namespace\"") and contains("app_kubernetes_io_name=~\"$collector\""))' >/dev/null
}

# 1. defaults: one ConfigMap with the sidecar label and folder, and the dashboard with its uid,
#    editable: false and every Prometheus datasource pinned
out=$(render)
[ "$(dashboards_cm "$out")" = 1 ] || fail "defaults must render the dashboards ConfigMap"
grep -q '^    mapcolonies.io/grafana-dashboards: "true"$' <<<"$out" || fail "the sidecar label is missing"
[ "$(folder "$out")" = "infra/OpenTelemetry" ] || fail "default folder must be infra/OpenTelemetry"
grep -q '^  namespace: infra-x$' <<<"$out" || fail "default namespace must be the release namespace"
[ "$(ls "$src"/files/dashboards/*.json | wc -l)" = "${#uids[@]}" ] || fail "a dashboard file has no expected uid in this test"
for f in "${!uids[@]}"; do
  json=$(dashboard_json "$f" <<<"$out")
  jq -e --arg uid "${uids[$f]}" '.uid == $uid and .editable == false and .id == null' <<<"$json" >/dev/null \
    || fail "$f: expected uid ${uids[$f]}, editable: false and id: null"
  jq -e '[.. | objects | select(.type? == "prometheus") | .uid] | unique == ["prometheus"]' <<<"$json" >/dev/null \
    || fail "$f: every Prometheus datasource must be pinned to prometheus"
  jq -e '[.. | objects | select(has("datasource")) | .datasource | strings] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: datasources must be objects with a uid, not names"
  scoped <<<"$json" || fail "$f: every selector must filter on the namespace and collector variables"
  pickers_scoped <<<"$json" || fail "$f: the receiver, processor and exporter pickers must filter on the namespace and collector variables"
  # collectors come from otelcol_process_uptime (Alloy doesn't export it), not from a metric both export
  jq -e '[.templating.list[] | select(.name == "collector") | .definition, (.query | if type == "object" then .query else . end)] | unique
    == ["label_values(otelcol_process_uptime{namespace=~\"$namespace\"}, app_kubernetes_io_name)"]' <<<"$json" >/dev/null \
    || fail "$f: the collector picker must list the collectors from otelcol_process_uptime"
  # no datasource or ad hoc pickers; one namespace and one collector at a time
  jq -e '[.templating.list[] | select(.type == "datasource" or .type == "adhoc")] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: datasource and ad hoc variables are not allowed"
  jq -e '[.templating.list[] | select(.name == "namespace" or .name == "collector") | .multi == false and .includeAll == false] == [true, true]' <<<"$json" >/dev/null \
    || fail "$f: the namespace and collector variables must be single-select"
  # air-gapped sites: no links to the internet and no grafana.com dashboard id
  if grep -Eq 'https?://' <<<"$json" || jq -e 'has("gnetId")' <<<"$json" >/dev/null; then fail "$f: no external links or gnetId"; fi
  jq -e '[.. | objects | select(has("spanNulls")) | .spanNulls] | all(. == false)' <<<"$json" >/dev/null \
    || fail "$f: spanNulls must be false"
  # the grouping picker splits every receiver, processor and exporter series
  jq -e '[.panels[] | (., .panels[]?) | select(.type == "timeseries") | .targets[]?.expr | select(test("by \\((receiver|processor|exporter)\\)"))] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: receiver, processor and exporter series must be grouped by \$grouping too"
  # node graph values are rates of the signal, with its unit
  jq -e '[.panels[] | select(.type == "nodeGraph") | .options.nodes.mainStatUnit] == ["count:spans/s", "count:points/s", "count:records/s"]' <<<"$json" >/dev/null \
    || fail "$f: node graph units must be spans/s, points/s and records/s"
done

# 2. a missing dashboards map uses the defaults (no nil pointer)
out=$(render --set dashboards=null) || fail "dashboards=null must render"
[ "$(dashboards_cm "$out")" = 1 ] && [ "$(folder "$out")" = "infra/OpenTelemetry" ] || fail "dashboards=null must use the defaults"

# 3. an explicit enabled=false renders no ConfigMap
out=$(render --set dashboards.enabled=false)
[ "$(dashboards_cm "$out")" = 0 ] || fail "dashboards.enabled=false must render no dashboards ConfigMap"

# 4. folder, namespace and datasource uid are configurable; an empty uid fails
out=$(render --set dashboards.folder=Monitoring/OTel --set dashboards.namespace=monitoring --set dashboards.prometheusDatasourceUid=prom-x)
[ "$(folder "$out")" = "Monitoring/OTel" ] || fail "dashboards.folder must set the folder"
grep -q '^  namespace: monitoring$' <<<"$out" || fail "dashboards.namespace must set the namespace"
[ "$(dashboard_json <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
  || fail "dashboards.prometheusDatasourceUid must be pinned everywhere"
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 5. the scope check catches a selector without the collector filter, an empty selector and a bare metric
for mutation in 'otelcol_exporter_queue_capacity{exporter=~"$exporter", namespace=~"$namespace"}' \
                'otelcol_exporter_queue_capacity{}' 'otelcol_exporter_queue_capacity'; do
  jq --arg to "$mutation" '(.panels[] | select(.title == "Exporter Queue Usage") | .targets[0].expr) |=
    sub("otelcol_exporter_queue_capacity[{][^}]*[}]"; $to)' "$source_json" > "$copy"
  grep -Fq "$(jq -Rr @json <<<"$mutation" | sed 's/^"//; s/"$//')" "$copy" || fail "mutation was not applied: $mutation"
  if render | dashboard_json | scoped; then fail "an unscoped selector passed: $mutation"; fi
done
# and the pickers: the exporter picker without the collector filter, the collectors from a metric Alloy exports too
jq '(.templating.list[] | select(.name == "exporter") | .definition, .query.query) |= sub(", app_kubernetes_io_name=~\"[$]collector\""; "")' \
  "$source_json" > "$copy"
if render | dashboard_json | pickers_scoped; then fail "an exporter picker without the collector filter passed"; fi
jq '(.templating.list[] | select(.name == "collector") | .definition, .query.query) |= sub("otelcol_process_uptime"; "otelcol_exporter_sent_spans")' \
  "$source_json" > "$copy"
grep -Fq 'label_values(otelcol_exporter_sent_spans{' "$copy" || fail "collector picker mutation was not applied"
if render | dashboard_json | jq -e '[.templating.list[] | select(.name == "collector") | .definition, (.query | if type == "object" then .query else . end)] | unique
    == ["label_values(otelcol_process_uptime{namespace=~\"$namespace\"}, app_kubernetes_io_name)"]' >/dev/null; then
  fail "a collector picker from otelcol_exporter_sent_spans passed"
fi
cp "$source_json" "$copy"

# 6. both template guards report the affected file
render_must_fail() {
  if render >/dev/null 2>"$tmp/err"; then fail "render succeeded with $1"; fi
  grep -Fq "$file: $1" "$tmp/err" || fail "missing render error: $1"
}
printf '{"title":' > "$copy"
render_must_fail "invalid JSON"
jq '.title = "__FOO__"' "$source_json" > "$copy"
render_must_fail "placeholder __FOO__ left after rendering"
cp "$source_json" "$copy"

echo "OK"
