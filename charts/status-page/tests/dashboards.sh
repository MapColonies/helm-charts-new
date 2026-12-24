#!/usr/bin/env bash
# Tests the rendered status page dashboards ConfigMap and the dashboards in it.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/status-page"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$src/Chart.yaml" "$tmp/status-page/"
render() { helm template infra-status-page "$tmp/status-page" --namespace infra-x "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
folder() { sed -n 's/^    mapcolonies.io\/grafana-dashboards-folder: "\(.*\)"$/\1/p' <<<"$1"; }
dashboards_cm() { grep -c '^  name: infra-status-page-dashboards$' <<<"$1" || true; }
# dashboard_json <file>: one rendered dashboard's JSON, read from stdin
dashboard_json() {
  awk -v key="  $1: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'
}
# up selectors, with ${var} references inside them kept whole
up_selectors() { grep -oE 'up\{([^{}]|\$\{[A-Za-z_:]+\})*\}' || true; }
exprs() { jq -r '[.panels[] | (., .panels[]?) | .targets[]?.expr] + [.templating.list[].definition] | .[]'; }

# 0. the JSON is what the builders write (edit dashboard-builders/, then run build.py)
"${PYTHON:-python3}" -B "$src/dashboard-builders/build.py" "$tmp/built"
diff -r "$tmp/built" "$src/files/dashboards" >/dev/null \
  || fail "files/dashboards/ is not what dashboard-builders/build.py writes; run dashboard-builders/build.py"
[ "$(cd "$src/files/dashboards" && ls *.json | tr '\n' ' ')" = "status-overview.json status-team.json " ] \
  || fail "expected exactly the overview and the team dashboard"

# 1. defaults: one ConfigMap with the sidecar label and folder
out=$(render)
[ "$(dashboards_cm "$out")" = 1 ] || fail "defaults must render the dashboards ConfigMap"
grep -q '^    mapcolonies.io/grafana-dashboards: "true"$' <<<"$out" || fail "the sidecar label is missing"
[ "$(folder "$out")" = "Status Page" ] || fail "default folder must be Status Page"
grep -q '^  namespace: infra-x$' <<<"$out" || fail "default namespace must be the release namespace"

# 2. every dashboard: uid = file name, not editable, datasources pinned, current values only
for f in "$src"/files/dashboards/*.json; do
  file=$(basename "$f"); uid=${file%.json}
  json=$(dashboard_json "$file" <<<"$out")
  [ -n "$json" ] || fail "$file is missing from the ConfigMap"
  jq -e --arg uid "$uid" '.uid == $uid and .editable == false and .id == null' <<<"$json" >/dev/null \
    || fail "$file: expected uid $uid, editable: false and id: null"
  jq -e '[.. | objects | select(.type? == "prometheus") | .uid] | unique == ["prometheus"]' <<<"$json" >/dev/null \
    || fail "$file: every Prometheus datasource must be pinned to prometheus"
  jq -e '[.. | objects | select(has("datasource")) | .datasource | strings] | length == 0' <<<"$json" >/dev/null \
    || fail "$file: datasources must be objects with a uid, not names"
  jq -e '[.templating.list[] | select(.type == "datasource" or .type == "adhoc")] | length == 0' <<<"$json" >/dev/null \
    || fail "$file: datasource and ad hoc variables are not allowed"
  if jq -e 'has("gnetId")' <<<"$json" >/dev/null; then fail "$file: no grafana.com dashboard id"; fi
  # air-gapped sites: links stay inside Grafana
  jq -e '[.. | objects | .url? | strings | select(startswith("/") | not)] | length == 0' <<<"$json" >/dev/null \
    || fail "$file: links must be relative Grafana paths"
  jq -e '[.panels[] | (., .panels[]?) | select(.type == "stat" or .type == "gauge" or .type == "table")
    | .targets[] | .instant == true and .range == false] | all' <<<"$json" >/dev/null \
    || fail "$file: stat, gauge and table queries must be instant"
  jq -e '[.panels[] | (., .panels[]?) | .fieldConfig.defaults? | select(.unit == "percentunit" and has("max")) | .max == 1] | all' <<<"$json" >/dev/null \
    || fail "$file: percentunit panels must have max 1"
  # every status value maps to exactly one status (range mappings), on the status panels and the issues tables
  jq -e '[.panels[] | select(.title == "Status" or .title == "Team status") | .fieldConfig.defaults.mappings]
    + [.panels[] | select(.title == "Service issues" or .title == "Endpoint issues") | .fieldConfig.overrides[]
       | select(.matcher.options == "Status") | .properties[] | select(.id == "mappings") | .value]
    | length >= 2 and all(. as $m | [0, 0.1, 0.3, 0.4, 0.6, 0.7, 0.95, 1]
        | all(. as $v | [$m[] | select(.type == "range" and .options.from <= $v and $v <= .options.to)] | length == 1))' \
    <<<"$json" >/dev/null || fail "$file: status mappings must map each status value once"
  # colour by impact: red only for a major outage of customers
  jq -e '[.panels[] | select(.title == "Status" or .title == "Team status") | .fieldConfig.defaults.mappings[]
    | select(.type == "range") | .options.result | select(.color == "red") | .text] == ["Major outage · customers"]' \
    <<<"$json" >/dev/null || fail "$file: only Major outage · customers may be red"
done

# 3. the team dashboard shows only the selected team: every up selector filters on owner="${team}"
#    (a bare up only in the count by (namespace) (up) gap check), every probe selector on its blackbox
#    jobs (except the team list). The team list comes from the labels on up and the probe jobs (no
#    hardcoded team), and it links to the overview.
file=status-team.json; json=$(dashboard_json "$file" <<<"$out")
e=$(exprs <<<"$json")
ups=$(up_selectors <<<"$e" | grep -vF 'up{mapcolonies_io_owner!="", namespace=~".*"}' || true)
[ -n "$ups" ] || fail "$file: no up selector"
[ -z "$(grep -vF 'mapcolonies_io_owner="${team}"' <<<"$ups" || true)" ] || fail "$file: an up selector without owner=\${team}"
bare=$(sed 's/count by (namespace) (up)//g' <<<"$e" | grep -oE '(^|[^a-z_])up([^a-z_{]|$)' || true)
[ -z "$bare" ] || fail "$file: up without a selector outside the gap check"
probes=$(grep -v '^query_result(' <<<"$e" | grep -oE 'probe_[a-z_]+\{([^{}]|\$\{[A-Za-z_:]+\})*\}|probe_[a-z_]+[^a-z_{]' || true)
[ -z "$(grep -vF 'job=~"blackbox-exporter-${team}(-.*)?"' <<<"$probes" || true)" ] || fail "$file: a probe selector without the team's jobs"
[ -z "$(grep -oE 'mapcolonies_io_owner="[^"]*"' <<<"$e" | grep -vF 'mapcolonies_io_owner="${team}"' || true)" ] || fail "$file: a hardcoded team"
jq -e '.templating.list[] | select(.name == "team") | .type == "query" and .multi == false
  and (.definition | startswith("query_result(group by (mapcolonies_io_owner) ((label_replace(up{mapcolonies_io_owner!=\"\", namespace=~\".*\"}, \"status_env\", \"All\", \"namespace\", \".*\") and on (status_env) ")
       and contains("probe_success{job=~\"blackbox-exporter-.*\""))
  and .regex == "/mapcolonies_io_owner=\"([^\"]+)\"/"' <<<"$json" >/dev/null \
  || fail "$file: the team variable must list the mclabels owners and the probe teams"
jq -e '[.panels[] | select(.title == "Uptime" or .title == "Uptime by component")
  | .fieldConfig.defaults.mappings | any(.options.result.text? == "No services")]
  | length == 2 and all' <<<"$json" >/dev/null || fail "$file: the uptime panels must read No services for a team without services"
jq -e '[.panels[] | select(.title == "Services with downtime") | .fieldConfig.defaults.noValue == "No services with downtime"]
  | length == 1 and all' <<<"$json" >/dev/null || fail "$file: Services with downtime must read No services with downtime when empty"
jq -e '[.links[] | select(.url? == "/d/status-overview")] | length == 1' <<<"$json" >/dev/null || fail "$file: no link to the overview"

# 4. the overview: every up selector keeps the environments' namespaces, and every query with one
#    keeps the selected environment (status_env); team tiles and endpoints open the team dashboard
#    with the team, environment and time range; it shows the current state, so no time picker
json=$(dashboard_json status-overview.json <<<"$out")
e=$(exprs <<<"$json")
[ -z "$(up_selectors <<<"$e" | grep -vF 'namespace=~".*"' || true)" ] \
  || fail "overview: an up selector without the environments' namespaces"
[ -z "$(grep -F 'up{mapcolonies_io_owner' <<<"$e" | grep -vF 'and on (status_env) label_replace(vector(1), "status_env", "${environment:text}", "", "")' || true)" ] \
  || fail "overview: a query with an up selector without the Environment filter"
jq -e '[.. | objects | .url? | strings | select(startswith("/d/status-team?var-team=$")
  and contains("${environment:queryparam}") and contains("${__url_time_range}"))] | length >= 2' <<<"$json" >/dev/null \
  || fail "overview: team tiles and endpoints must link to the team dashboard"
jq -e '.timepicker.hidden == true and ([.panels[] | select(.title | test("[Uu]ptime"))] | length == 0)' <<<"$json" >/dev/null \
  || fail "overview: shows the current state only (no time picker, no uptime; uptime is on the team page)"
jq -e '[.. | objects | .url? | strings | select(startswith("/d/") and (startswith("/d/status-team") | not))] | length == 0' <<<"$json" >/dev/null \
  || fail "overview: unexpected dashboard link"

# 4b. the Environment variable: without dashboards.environments one "All" environment with every
#     namespace and probe; with them, one option per environment (name : namespaces regex), the default
#     from dashboards.defaultEnvironment (else the first), and every probe gets an environment from its
#     target (the last environment without probeTargets otherwise). Bad values fail.
env_var() { dashboard_json "$1" <<<"$2" | jq -c '.templating.list[] | select(.name == "environment") | {type, query, current, multi, includeAll}'; }
probe_env() { dashboard_json "$1" <<<"$2" | jq -r '[.panels[] | .targets[]?.expr | select(contains("probe_success{job=~"))][0]'; }
for f in status-overview.json status-team.json; do
  [ "$(env_var $f "$out")" = '{"type":"custom","query":"All : .*","current":{"text":"All","value":".*"},"multi":false,"includeAll":false}' ] \
    || fail "$f: without dashboards.environments the Environment must be All"
  grep -qF 'label_replace(max_over_time(probe_success{' <<<"$(probe_env $f "$out")" && grep -qF ', "environment", "All", "", "")' <<<"$(probe_env $f "$out")" \
    || fail "$f: without dashboards.environments every probe must be in All"
done
envs=(--set-json 'dashboards.environments=[{"name":"prod","namespaces":["prod","infra-services"]},{"name":"dev","namespaces":["infra-dev","raster-dev"],"probeTargets":".*-dev([.:/].*)?","releases":".*-dev"}]')
out_env=$(render "${envs[@]}" --set dashboards.defaultEnvironment=dev)
for f in status-overview.json status-team.json; do
  [ "$(env_var $f "$out_env")" = '{"type":"custom","query":"prod : prod|infra-services,dev : infra-dev|raster-dev","current":{"text":"dev","value":"infra-dev|raster-dev"},"multi":false,"includeAll":false}' ] \
    || fail "$f: dashboards.environments must set the Environment options and default"
  grep -qF 'label_replace(label_replace(max_over_time(probe_success{' <<<"$(probe_env $f "$out_env")" \
    && grep -qF ', "environment", "prod", "", ""), "environment", "dev", "instance", ".*-dev([.:/].*)?")' <<<"$(probe_env $f "$out_env")" \
    || fail "$f: probes must get their environment from their target"
done
# workloads: the environment by namespace, then by release (releases, then excludeReleases), from the
# namespaces of every environment
svc_env_q=$(dashboard_json status-team.json <<<"$(render "${envs[@]}" --set 'dashboards.excludeReleases=.*-(qa|int)')" \
  | jq -r '[.panels[] | select(.title == "Status") | .targets[0].expr][0]')
grep -qF 'label_replace(label_replace(label_replace(label_replace(max_over_time(up{mapcolonies_io_owner="${team}", namespace=~"prod|infra-services|infra-dev|raster-dev"' <<<"$svc_env_q" \
  && grep -qF '"status_env", "prod", "namespace", "prod|infra-services"), "status_env", "dev", "namespace", "infra-dev|raster-dev"), "status_env", "dev", "app_kubernetes_io_instance", ".*-dev"), "status_env", "", "app_kubernetes_io_instance", ".*-(qa|int)")' <<<"$svc_env_q" \
  || fail "workloads must get their environment from their namespace and release"
[ "$(env_var status-team.json "$(render "${envs[@]}")" | jq -r .current.text)" = prod ] || fail "the first environment must be the default"
for bad in 'dashboards.environments=prod' 'dashboards.defaultEnvironment=qa' 'dashboards.environments[0].namespaces=null' \
           'dashboards.environments[0].name=pr od' 'dashboards.environments[1].name=prod' 'dashboards.environments[0].namespaces[0]=a\,b'; do
  if render "${envs[@]}" --set "$bad" >/dev/null 2>&1; then fail "$bad must fail"; fi
done
if render "${envs[@]}" --set-json 'dashboards.environments[1].probeTargets="a\\.b"' >/dev/null 2>&1; then fail "a backslash in probeTargets must fail"; fi
if render "${envs[@]}" --set-json 'dashboards.environments[1].releases="a\\.b"' >/dev/null 2>&1; then fail "a backslash in releases must fail"; fi
if render "${envs[@]}" --set-json 'dashboards.excludeReleases="a\"b"' >/dev/null 2>&1; then fail "a quote in excludeReleases must fail"; fi

# 5. a missing dashboards map uses the defaults (no nil pointer)
out=$(render --set dashboards=null) || fail "dashboards=null must render"
[ "$(dashboards_cm "$out")" = 1 ] && [ "$(folder "$out")" = "Status Page" ] || fail "dashboards=null must use the defaults"

# 6. an explicit enabled=false renders no ConfigMap
out=$(render --set dashboards.enabled=false)
[ "$(dashboards_cm "$out")" = 0 ] || fail "dashboards.enabled=false must render no dashboards ConfigMap"

# 7. folder, namespace and datasource uid are configurable; an empty uid fails
out=$(render --set dashboards.folder=Monitoring/Status --set dashboards.namespace=monitoring --set dashboards.prometheusDatasourceUid=prom-x)
[ "$(folder "$out")" = "Monitoring/Status" ] || fail "dashboards.folder must set the folder"
grep -q '^  namespace: monitoring$' <<<"$out" || fail "dashboards.namespace must set the namespace"
[ "$(dashboard_json status-team.json <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
  || fail "dashboards.prometheusDatasourceUid must be pinned everywhere"
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 8. the scope check catches a hardcoded team
copy="$tmp/status-page/files/dashboards/status-team.json"
jq '(.panels[] | select(.title == "Status") | .targets[0].expr) |= sub("mapcolonies_io_owner=\"\\$\\{team\\}\""; "mapcolonies_io_owner=\"raster\"")' \
  "$src/files/dashboards/status-team.json" > "$copy"
rendered=$(render)
e=$(dashboard_json status-team.json <<<"$rendered" | exprs)
[ -n "$(grep -oE 'mapcolonies_io_owner="[^"]*"' <<<"$e" | grep -vF 'mapcolonies_io_owner="${team}"' || true)" ] || fail "the scope check missed a hardcoded team"
cp "$src/files/dashboards/status-team.json" "$copy"

# 9. both template guards report the affected file
render_must_fail() {
  if render >/dev/null 2>"$tmp/err"; then fail "render succeeded with $1"; fi
  grep -Fq "status-team.json: $1" "$tmp/err" || fail "missing render error: $1"
}
printf '{"title":' > "$copy"
render_must_fail "invalid JSON"
jq '.title = "__FOO__"' "$src/files/dashboards/status-team.json" > "$copy"
render_must_fail "placeholder __FOO__ left after rendering"
cp "$src/files/dashboards/status-team.json" "$copy"

echo "OK"
