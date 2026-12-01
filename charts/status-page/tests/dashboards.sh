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
exprs() { jq -r '[.panels[] | (., .panels[]?) | .targets[]?.expr] + [.templating.list[].definition] | .[]'; }

# 0. the JSON is what the builders write (edit dashboard-builders/, then run build.py)
python3 -B "$src/dashboard-builders/build.py" "$tmp/built"
diff -r "$tmp/built" "$src/files/dashboards" >/dev/null \
  || fail "files/dashboards/ is not what dashboard-builders/build.py writes; run python3 dashboard-builders/build.py"
teams=$(cd "$src/dashboard-builders" && python3 -B -c 'from build import TEAMS; print(" ".join(TEAMS))')
[ "$(ls "$src"/files/dashboards/*.json | wc -l)" = "$(( $(wc -w <<<"$teams") + 1 ))" ] \
  || fail "expected the overview and one dashboard per team"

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
  # the 4-state status values must all be mapped
  jq -e '[.panels[] | select(.title == "Status" or .title == "Team status") | .fieldConfig.defaults.mappings[0].options | keys]
    | all(. == ["0", "0.25", "0.5", "1"])' <<<"$json" >/dev/null || fail "$file: status mappings must cover 0, 0.25, 0.5 and 1"
done

# 3. a team dashboard shows only its team: every up selector filters on its owner (a bare up only
#    in the count(up) gap check), every probe selector on its blackbox jobs; it links to the overview
#    and is tagged for the Teams dropdown
for team in $teams; do
  file="status-$team.json"; json=$(dashboard_json "$file" <<<"$out")
  e=$(exprs <<<"$json")
  ups=$(grep -o 'up{[^}]*}' <<<"$e" || true)
  [ -n "$ups" ] || fail "$file: no up selector"
  [ -z "$(grep -v "mapcolonies_io_owner=\"$team\"" <<<"$ups" || true)" ] || fail "$file: an up selector without owner=$team"
  bare=$(sed 's/count(up)//g' <<<"$e" | grep -oE '(^|[^a-z_])up([^a-z_{]|$)' || true)
  [ -z "$bare" ] || fail "$file: up without a selector outside count(up)"
  probes=$(grep -oE 'probe_[a-z_]+\{[^}]*\}|probe_[a-z_]+[^a-z_{]' <<<"$e" || true)
  [ -z "$(grep -vF "job=~\"blackbox-exporter-$team(-.*)?\"" <<<"$probes" || true)" ] || fail "$file: a probe selector without the $team jobs"
  [ -z "$(grep -oE 'mapcolonies_io_owner="[^"]*"' <<<"$e" | grep -vF "mapcolonies_io_owner=\"$team\"" || true)" ] || fail "$file: another team's owner"
  jq -e '[.links[] | select(.url? == "/d/status-overview")] | length == 1' <<<"$json" >/dev/null || fail "$file: no link to the overview"
  jq -e '.tags | index("status-page-team")' <<<"$json" >/dev/null || fail "$file: missing the status-page-team tag"
done

# 4. the overview links each team tile and row to status-<team>; every team has that dashboard
json=$(dashboard_json status-overview.json <<<"$out")
jq -e '[.. | objects | .url? | strings | select(startswith("/d/status-$"))] | length >= 3' <<<"$json" >/dev/null \
  || fail "overview: team tiles, endpoints and the uptime table must link to /d/status-<team>"
jq -e '[.. | objects | .url? | strings | select(startswith("/d/") and (startswith("/d/status-$") | not))] | length == 0' <<<"$json" >/dev/null \
  || fail "overview: unexpected dashboard link"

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
[ "$(dashboard_json status-infra.json <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
  || fail "dashboards.prometheusDatasourceUid must be pinned everywhere"
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 8. the scope check catches another team's selector
copy="$tmp/status-page/files/dashboards/status-infra.json"
jq '(.panels[] | select(.title == "Status") | .targets[0].expr) |= sub("mapcolonies_io_owner=\"infra\""; "mapcolonies_io_owner=\"raster\"")' \
  "$src/files/dashboards/status-infra.json" > "$copy"
rendered=$(render)
e=$(dashboard_json status-infra.json <<<"$rendered" | exprs)
[ -n "$(grep -o 'up{[^}]*}' <<<"$e" | grep -v 'mapcolonies_io_owner="infra"' || true)" ] || fail "the scope check missed another team's selector"
cp "$src/files/dashboards/status-infra.json" "$copy"

# 9. both template guards report the affected file
render_must_fail() {
  if render >/dev/null 2>"$tmp/err"; then fail "render succeeded with $1"; fi
  grep -Fq "status-infra.json: $1" "$tmp/err" || fail "missing render error: $1"
}
printf '{"title":' > "$copy"
render_must_fail "invalid JSON"
jq '.title = "__FOO__"' "$src/files/dashboards/status-infra.json" > "$copy"
render_must_fail "placeholder __FOO__ left after rendering"
cp "$src/files/dashboards/status-infra.json" "$copy"

echo "OK"
