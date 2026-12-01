#!/usr/bin/env bash
# Tests the rendered Tempo dashboards ConfigMap.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/tempo"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/tempo/"
printf 'apiVersion: v2\nname: tempo\nversion: 0.0.0\n' > "$tmp/tempo/Chart.yaml"
render() { helm template infra-tempo "$tmp/tempo" --namespace infra-x "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
folder() { sed -n 's/^    mapcolonies.io\/grafana-dashboards-folder: "\(.*\)"$/\1/p' <<<"$1"; }
dashboards_cm() { grep -c '^  name: infra-tempo-dashboards$' <<<"$1" || true; }
declare -A uids=([tempo-operational.json]=mib2nq8 [tempo-reads.json]=tempo-reads [tempo-resources.json]=tempo-resources
  [tempo-rollout-progress.json]=tempo-rollout-progress [tempo-tenants.json]=tempo-tenants [tempo-writes.json]=tempo-writes)
file=tempo-resources.json
source_json="$src/files/dashboards/$file"
copy="$tmp/tempo/files/dashboards/$file"
# dashboard_json [file]: one rendered dashboard's JSON (default: $file), read from stdin
dashboard_json() {
  awk -v key="  ${1:-$file}: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'
}
# Every panel and variable query has at least one {...} selector and no bare metric (strings, selectors,
# ranges and by/on label lists are removed; an identifier left that isn't a function call or keyword is a
# bare metric). Every selector is scoped: Tempo series by app and namespace (dev Prometheus also scrapes
# prod), kube-state-metrics series by exporter and the object's namespace (exported_namespace; through
# the Service scrape, namespace is the exporter's) and by a Tempo pod or workload name (they have no app
# label, and Loki runs containers with the same names in the same namespace).
scoped() {
  jq -e '
    def bare_metrics:
      gsub("\"(?:[^\"\\\\]|\\\\.)*\""; "\"\"") | gsub("[{][^}]*[}]"; "{}") | gsub("\\[[^\\]]*\\]"; "[]")
      | gsub("\\b(?:by|without|on|ignoring|group_left|group_right)\\s*\\([^)]*\\)"; " ")
      | [scan("(?<![\\w:.$])[a-zA-Z_:][\\w:]*(?!\\s*[({\\w:])")]
      | map(select(test("^(?:by|without|on|ignoring|group_left|group_right|and|or|unless|bool|offset|atan2|inf|nan|Inf|NaN)$") | not));
    def tempo_scoped: contains("app_kubernetes_io_name=\"tempo\"") and test("[{ ,]namespace=~?\"[$]namespace\"");
    def ksm_scoped: contains("app_kubernetes_io_name=\"kube-state-metrics\"") and contains("exported_namespace=~\"$namespace\"")
      and test("[{ ,](?:pod|deployment|statefulset)=~\"[.][*]tempo-");
    ([.panels[] | (., .panels[]?) | .targets[]?.expr]
      + [.templating.list[] | select(.type == "query" and .name != "namespace") | .definition
         | sub("^label_values[(](?<s>.*),\\s*\\w+[)]$"; "\(.s)")]) as $q
    | ($q | length > 0) and all($q[];
      ([scan("(?<![$\\w])[a-z_]*[{][^}]*[}]")] | length > 0 and all(.[]; if startswith("kube_") then ksm_scoped else tempo_scoped end))
      and (bare_metrics | length == 0))' >/dev/null
}

vars_defined() {
  jq -e '[.templating.list[].name] as $defined
    | [.. | strings | scan("[$][{]?([a-zA-Z_]\\w*)") | .[0] | select(startswith("__") | not)] | unique - $defined | length == 0' >/dev/null
}

# 1. defaults: one ConfigMap with the sidecar label and folder, and every dashboard with its uid,
#    editable: false and every Prometheus datasource pinned
out=$(render)
[ "$(dashboards_cm "$out")" = 1 ] || fail "defaults must render the dashboards ConfigMap"
grep -q '^    mapcolonies.io/grafana-dashboards: "true"$' <<<"$out" || fail "the sidecar label is missing"
[ "$(folder "$out")" = "infra/Tempo" ] || fail "default folder must be infra/Tempo"
grep -q '^  namespace: infra-x$' <<<"$out" || fail "default namespace must be the release namespace"
[ "$(ls "$src"/files/dashboards/*.json | wc -l)" = "${#uids[@]}" ] || fail "a dashboard file has no expected uid in this test"
[ "$(grep -c '^  [a-z0-9-]*\.json: |-$' <<<"$out")" = "${#uids[@]}" ] || fail "every dashboard file must be rendered"
for f in "${!uids[@]}"; do
  json=$(dashboard_json "$f" <<<"$out")
  jq -e --arg uid "${uids[$f]}" '.uid == $uid and .editable == false and .id == null' <<<"$json" >/dev/null \
    || fail "$f: expected uid ${uids[$f]}, editable: false and id: null"
  jq -e '[.. | objects | select(.type? == "prometheus") | .uid] | unique == ["prometheus"]' <<<"$json" >/dev/null \
    || fail "$f: every Prometheus datasource must be pinned to prometheus"
  jq -e '[.. | objects | select(has("datasource")) | .datasource | strings] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: datasources must be objects with a uid, not names"
  jq -e '[.. | objects | select(has("datasource")) | .datasource.type] - ["prometheus", "grafana", "datasource"] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: only the Prometheus datasource is used (no Loki annotations)"
  scoped <<<"$json" || fail "$f: every selector must be scoped to Tempo (or kube-state-metrics) and the namespace"
  # no datasource or ad hoc pickers, no cluster label (we have one cluster), one Tempo namespace at a time
  jq -e '[.templating.list[] | select(.type == "datasource" or .type == "adhoc" or .name == "cluster")] | length == 0' <<<"$json" >/dev/null \
    || fail "$f: datasource, ad hoc and cluster variables are not allowed"
  # same sort everywhere (Z→A), so every dashboard opens on the same namespace when dev sees two Tempos
  jq -e '.templating.list[] | select(.name == "namespace") | .multi == false and .includeAll == false and .sort == 2' <<<"$json" >/dev/null \
    || fail "$f: the namespace variable must be single-select and sorted Z→A (sort: 2)"
  # every variable used is defined (a leftover $cluster after removing the cluster picker matched nothing
  # and emptied the namespace picker); $__ variables are Grafana's
  vars_defined <<<"$json" || fail "$f: a \$variable is used but not defined"
  jq -e '[.templating.list[] | select(.name == "namespace") | .definition, (.query | if type == "object" then .query else . end)] | unique
    == ["label_values(tempo_build_info{app_kubernetes_io_name=\"tempo\"}, namespace)"]' <<<"$json" >/dev/null \
    || fail "$f: the namespace picker must list the namespaces from tempo_build_info{app_kubernetes_io_name=\"tempo\"}"
  # our Tempo series have no pod label (the pod is in instance), and cAdvisor container_* metrics aren't scraped
  if jq -r '[.panels[] | (., .panels[]?) | .targets[]?.expr] | .[]' <<<"$json" | grep -v '^ *kube_\|kube_' | grep -Eq 'pod=~|by \(pod\)|container_(cpu|memory|spec)_'; then
    fail "$f: pod label or cAdvisor metrics on Tempo series"
  fi
  # air-gapped sites: no links to the internet and no grafana.com dashboard id
  if grep -Eq 'https?://' <<<"$json" || jq -e 'has("gnetId") or has("__inputs") or has("__requires")' <<<"$json" >/dev/null; then
    fail "$f: no external links, gnetId, __inputs or __requires"
  fi
  jq -e '[.. | objects | select(has("spanNulls")) | .spanNulls] | all(. == false)' <<<"$json" >/dev/null \
    || fail "$f: spanNulls must be false"
done

# 2. a missing dashboards map uses the defaults (no nil pointer)
out=$(render --set dashboards=null) || fail "dashboards=null must render"
[ "$(dashboards_cm "$out")" = 1 ] && [ "$(folder "$out")" = "infra/Tempo" ] || fail "dashboards=null must use the defaults"

# 3. an explicit enabled=false renders no ConfigMap
out=$(render --set dashboards.enabled=false)
[ "$(dashboards_cm "$out")" = 0 ] || fail "dashboards.enabled=false must render no dashboards ConfigMap"

# 4. folder, namespace and datasource uid are configurable; an empty uid fails
out=$(render --set dashboards.folder=Monitoring/Tempo --set dashboards.namespace=monitoring --set dashboards.prometheusDatasourceUid=prom-x)
[ "$(folder "$out")" = "Monitoring/Tempo" ] || fail "dashboards.folder must set the folder"
grep -q '^  namespace: monitoring$' <<<"$out" || fail "dashboards.namespace must set the namespace"
for f in "${!uids[@]}"; do
  [ "$(dashboard_json "$f" <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
    || fail "$f: dashboards.prometheusDatasourceUid must be pinned everywhere"
done
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 5. the scope check catches a Tempo selector without the app filter, a kube-state-metrics selector on
#    the exporter's namespace instead of the object's or without the Tempo pod name, an empty selector
#    and a bare metric
for pair in 'process_cpu_seconds_total[{][^}]*[}]|process_cpu_seconds_total{namespace=~"$namespace", app_kubernetes_io_component="distributor"}' \
            'exported_namespace=~"[$]namespace"|namespace=~"$namespace"' \
            ', pod=~"[.][*]tempo-distributor-[.][*]"|' \
            'process_cpu_seconds_total[{][^}]*[}]|process_cpu_seconds_total{}' \
            'process_cpu_seconds_total[{][^}]*[}]|process_cpu_seconds_total'; do
  jq --arg from "${pair%%|*}" --arg to "${pair#*|}" '(.panels[] | (., .panels[]?) | select(.title == "CPU (cores)") | .targets[]?.expr) |= sub($from; $to)' \
    "$source_json" > "$copy"
  cmp -s "$source_json" "$copy" && fail "mutation was not applied: $pair"
  if render | dashboard_json | scoped; then fail "an unscoped selector passed: ${pair#*|}"; fi
done
# and a variable that isn't defined in the namespace picker
jq 'def add: sub("[{]"; "{cluster=~\u0027$cluster\u0027, ");
    .templating.list |= map(if .name == "namespace" then (.definition |= add)
      | (if (.query | type) == "object" then .query.query |= add else .query |= add end) else . end)' \
  "$source_json" > "$copy"
grep -Fq "cluster=~'\$cluster'" "$copy" || fail "cluster mutation was not applied"
if render | dashboard_json | vars_defined; then fail "an undefined \$cluster passed"; fi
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
