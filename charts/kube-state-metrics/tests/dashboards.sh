#!/usr/bin/env bash
# Tests the rendered kube-state-metrics dashboard ConfigMap.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/kube-state-metrics"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/kube-state-metrics/"
printf 'apiVersion: v2\nname: kube-state-metrics\nversion: 0.0.0\n' > "$tmp/kube-state-metrics/Chart.yaml"
render() { helm template infra-ksm "$tmp/kube-state-metrics" --namespace infra-x "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
folder() { sed -n 's/^    mapcolonies.io\/grafana-dashboards-folder: "\(.*\)"$/\1/p' <<<"$1"; }
dashboards_cm() { grep -c '^  name: infra-ksm-dashboards$' <<<"$1" || true; }
declare -A uids=([kube-state-metrics.json]=garysdevil-kube-state-metrics-v2-test)
file=kube-state-metrics.json
source_json="$src/files/dashboards/$file"
copy="$tmp/kube-state-metrics/files/dashboards/$file"
# dashboard_json [file]: one rendered dashboard's JSON (default: $file), read from stdin
dashboard_json() {
  awk -v key="  ${1:-$file}: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'
}
# Every panel query has at least one {...} selector, every selector filters on the exporter (dev and
# prod Prometheus both scrape both exporters, and dev has a second scrape job without the app label),
# and no metric is used without a selector (strings, selectors, ranges and by/on label lists are
# removed; an identifier left that isn't a function call or keyword is a bare metric).
scoped() {
  jq -e '
    def bare_metrics:
      gsub("\"(?:[^\"\\\\]|\\\\.)*\""; "\"\"") | gsub("[{][^}]*[}]"; "{}") | gsub("\\[[^\\]]*\\]"; "[]")
      | gsub("\\b(?:by|without|on|ignoring|group_left|group_right)\\s*\\([^)]*\\)"; " ")
      | [scan("(?<![\\w:.$])[a-zA-Z_:][\\w:]*(?!\\s*[({\\w:])")]
      | map(select(test("^(?:by|without|on|ignoring|group_left|group_right|and|or|unless|bool|offset|atan2|inf|nan|Inf|NaN)$") | not));
    [.panels[] | (., .panels[]?) | .targets[]?.expr] | length > 0 and all(.[];
      ([scan("[{][^}]*[}]")] | length > 0 and all(.[];
        contains("app_kubernetes_io_name=\"kube-state-metrics\", namespace=\"$exporter\"")))
      and (bare_metrics | length == 0))' >/dev/null
}

# 1. defaults: one ConfigMap with the sidecar label and folder, and the dashboard with its uid,
#    editable: false and every Prometheus datasource pinned
out=$(render)
[ "$(dashboards_cm "$out")" = 1 ] || fail "defaults must render the dashboards ConfigMap"
grep -q '^    mapcolonies.io/grafana-dashboards: "true"$' <<<"$out" || fail "the sidecar label is missing"
[ "$(folder "$out")" = "infra/kube-state-metrics" ] || fail "default folder must be infra/kube-state-metrics"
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
  scoped <<<"$json" || fail "$f: every selector must filter on the exporter"
  # no datasource or ad hoc pickers; one exporter at a time
  jq -e '[.templating.list[] | select(.type == "datasource" or .type == "adhoc")] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: datasource and ad hoc variables are not allowed"
  jq -e '.templating.list[] | select(.name == "exporter") | .multi == false and .includeAll == false' <<<"$json" >/dev/null \
    || fail "$f: the exporter variable must be single-select"
  # both Prometheus servers scrape both exporters and the picker sorts A-Z, so without a default the
  # dashboard opens on infra-dev (no nodes or quotas), also in prod; Grafana keeps the default when the
  # list has it and picks the first exporter otherwise
  jq -e '.templating.list[] | select(.name == "exporter") | .current == {"text": "infra-services", "value": "infra-services"}' <<<"$json" >/dev/null \
    || fail "$f: the exporter variable must default to infra-services"
  # air-gapped sites: no links to the internet and no grafana.com dashboard id
  if grep -Eq 'https?://' <<<"$json" || jq -e 'has("gnetId")' <<<"$json" >/dev/null; then fail "$f: no external links or gnetId"; fi
  jq -e '[.. | objects | select(has("spanNulls")) | .spanNulls] | all(. == false)' <<<"$json" >/dev/null \
    || fail "$f: spanNulls must be false"
  # stats, gauges and tables show the current value
  jq -e '[.panels[] | (., .panels[]?) | select(.type == "stat" or .type == "gauge" or .type == "table") | .targets[] | .instant == true and .range == false] | all' <<<"$json" >/dev/null \
    || fail "$f: stat, gauge and table queries must be instant"
  # ratios are 0-1 with percentunit, not 0-100
  jq -e '[.panels[] | (., .panels[]?) | .fieldConfig.defaults? | select(.unit == "percentunit" and has("max")) | .max == 1] | all' <<<"$json" >/dev/null \
    || fail "$f: percentunit panels must have max 1"
  # kube-state-metrics v1 metric names don't exist anymore, and Prometheus drops kube_replicaset_*
  if grep -Eq 'kube_pod_container_resource_requests_(cpu_cores|memory_bytes)|kube_hpa_|kube_replicaset_' <<<"$json"; then
    fail "$f: removed or dropped metric names"
  fi
  # requests of completed pods don't count: every requests/limits query joins the active pods
  jq -e '[.panels[] | (., .panels[]?) | .targets[]?.expr | select(test("kube_pod_container_resource_(requests|limits)")) | test("phase=~\"Pending\\|Running\"")] | all' <<<"$json" >/dev/null \
    || fail "$f: requests and limits must count active pods only"
  # node capacity: pods not yet scheduled (node="") don't occupy a node, also with Node = All
  jq -e '[.panels[] | (., .panels[]?) | .targets[]?.expr | scan("[a-z_]+[{][^}]*node=~\"[$]node\"[^}]*[}]")
    | select(test("kube_node_") | not)] as $s | ($s | length > 0) and ($s | all(contains("node!=\"\"")))' <<<"$json" >/dev/null \
    || fail "$f: node-capacity selectors must exclude unscheduled pods (node!=\"\")"
  # the Namespace picker covers every namespaced kind the panels use (kube_<kind>_...), so a namespace
  # whose only objects are of one kind can be picked; nodes are cluster-scoped, namespaces are not watched
  jq -e '([.panels[] | (., .panels[]?) | .targets[]?.expr | scan("\\bkube_([a-z]+)_") | .[0]] | unique - ["node", "namespace"])
    - ([.templating.list[] | select(.name == "namespace") | .definition | scan("\\bkube_([a-z]+)_") | .[0]] | unique)
    | length == 0' <<<"$json" >/dev/null \
    || fail "$f: the namespace variable must cover every namespaced kind used by the panels"
done

# 2. a missing dashboards map uses the defaults (no nil pointer)
out=$(render --set dashboards=null) || fail "dashboards=null must render"
[ "$(dashboards_cm "$out")" = 1 ] && [ "$(folder "$out")" = "infra/kube-state-metrics" ] || fail "dashboards=null must use the defaults"

# 3. an explicit enabled=false renders no ConfigMap
out=$(render --set dashboards.enabled=false)
[ "$(dashboards_cm "$out")" = 0 ] || fail "dashboards.enabled=false must render no dashboards ConfigMap"

# 4. folder, namespace and datasource uid are configurable; an empty uid fails
out=$(render --set dashboards.folder=Monitoring/KSM --set dashboards.namespace=monitoring --set dashboards.prometheusDatasourceUid=prom-x)
[ "$(folder "$out")" = "Monitoring/KSM" ] || fail "dashboards.folder must set the folder"
grep -q '^  namespace: monitoring$' <<<"$out" || fail "dashboards.namespace must set the namespace"
[ "$(dashboard_json <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
  || fail "dashboards.prometheusDatasourceUid must be pinned everywhere"
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 5. the scope check catches a selector without the exporter filter, an empty selector and a bare metric
for mutation in 'kube_node_status_allocatable{resource="cpu"}' 'kube_node_status_allocatable{}' 'kube_node_status_allocatable'; do
  jq --arg to "$mutation" '(.panels[] | (., .panels[]?) | select(.title == "CPU requested / allocatable") | .targets[0].expr) |=
    sub("kube_node_status_allocatable[{][^}]*[}]"; $to)' "$source_json" > "$copy"
  grep -Fq "$(jq -Rr @json <<<"$mutation" | sed 's/^"//; s/"$//')" "$copy" || fail "mutation was not applied: $mutation"
  if render | dashboard_json | scoped; then fail "an unscoped selector passed: $mutation"; fi
done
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
