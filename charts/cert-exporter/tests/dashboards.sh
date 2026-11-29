#!/usr/bin/env bash
# Tests the rendered cert-exporter dashboard ConfigMap.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/cert-exporter"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/cert-exporter/"
printf 'apiVersion: v2\nname: cert-exporter\nversion: 0.0.0\n' > "$tmp/cert-exporter/Chart.yaml"
render() { helm template infra-cert-exporter "$tmp/cert-exporter" --namespace infra-x "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
folder() { sed -n 's/^    mapcolonies.io\/grafana-dashboards-folder: "\(.*\)"$/\1/p' <<<"$1"; }
dashboards_cm() { grep -c '^  name: infra-cert-exporter-dashboards$' <<<"$1" || true; }
declare -A uids=([certificate-expiration.json]=e080b18c [cert-exporter-overview.json]=cert)
file=certificate-expiration.json
source_json="$src/files/dashboards/$file"
copy="$tmp/cert-exporter/files/dashboards/$file"
# dashboard_json [file]: one rendered dashboard's JSON (default: $file), read from stdin
dashboard_json() {
  awk -v key="  ${1:-$file}: |-" '$0 == key { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'
}
# Every panel query has at least one {...} selector, every selector filters on the exporter namespace
# (dev Prometheus also scrapes the prod exporter), and no metric is used without a selector (strings,
# selectors, ranges and by/on label lists are removed; an identifier left that isn't a function call
# or keyword is a bare metric).
namespace_scoped() {
  jq -e --arg filter 'namespace=~"$namespace"' '
    def bare_metrics:
      gsub("\"(?:[^\"\\\\]|\\\\.)*\""; "\"\"") | gsub("[{][^}]*[}]"; "{}") | gsub("\\[[^\\]]*\\]"; "[]")
      | gsub("\\b(?:by|without|on|ignoring|group_left|group_right)\\s*\\([^)]*\\)"; " ")
      | [scan("(?<![\\w:.])[a-zA-Z_:][\\w:]*(?!\\s*[({\\w:])")]
      | map(select(test("^(?:by|without|on|ignoring|group_left|group_right|and|or|unless|bool|offset|atan2|inf|nan|Inf|NaN)$") | not));
    [.panels[].targets[]?.expr] | length > 0 and all(.[];
      ([scan("[{][^}]*[}]")] | length > 0 and all(.[]; contains($filter))) and (bare_metrics | length == 0))' >/dev/null
}

# 1. defaults: one ConfigMap with the sidecar label and folder, and each dashboard with its uid,
#    editable: false and every Prometheus datasource pinned
out=$(render)
[ "$(dashboards_cm "$out")" = 1 ] || fail "defaults must render the dashboards ConfigMap"
grep -q '^    mapcolonies.io/grafana-dashboards: "true"$' <<<"$out" || fail "the sidecar label is missing"
[ "$(folder "$out")" = "infra/cert-exporter" ] || fail "default folder must be infra/cert-exporter"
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
  namespace_scoped <<<"$json" || fail "$f: every selector must filter on the namespace variable"
  # stats and tables show the current value: instant queries, so a stopped exporter or a deleted
  # secret shows no data instead of its last value in the range
  jq -e '[.panels[] | select(.type == "stat" or .type == "table") | .targets[] | .instant == true and .range == false] | all' <<<"$json" >/dev/null \
    || fail "$f: stat and table queries must be instant"
  # one exporter at a time: exporters in different namespaces can report the same secret
  jq -e '.templating.list[] | select(.name == "namespace") | .multi == false and .includeAll == false' <<<"$json" >/dev/null \
    || fail "$f: the exporter namespace variable must be single-select"
  # same exporter picker in both dashboards (also without reported secrets), kept when following the links
  jq -e '(.templating.list[] | select(.name == "namespace") | .query == "label_values(cert_exporter_build_info, namespace)") and ([.links[].includeVars] | all)' <<<"$json" >/dev/null \
    || fail "$f: the namespace variable must come from cert_exporter_build_info and links must keep variables"
done

# 2. a missing dashboards map uses the defaults (no nil pointer)
out=$(render --set dashboards=null) || fail "dashboards=null must render"
[ "$(dashboards_cm "$out")" = 1 ] && [ "$(folder "$out")" = "infra/cert-exporter" ] || fail "dashboards=null must use the defaults"

# 3. an explicit enabled=false renders no ConfigMap
out=$(render --set dashboards.enabled=false)
[ "$(dashboards_cm "$out")" = 0 ] || fail "dashboards.enabled=false must render no dashboards ConfigMap"

# 4. folder, namespace and datasource uid are configurable; an empty uid fails
out=$(render --set dashboards.folder=Monitoring/Certs --set dashboards.namespace=monitoring --set dashboards.prometheusDatasourceUid=prom-x)
[ "$(folder "$out")" = "Monitoring/Certs" ] || fail "dashboards.folder must set the folder"
grep -q '^  namespace: monitoring$' <<<"$out" || fail "dashboards.namespace must set the namespace"
for f in "${!uids[@]}"; do
  [ "$(dashboard_json "$f" <<<"$out" | jq -c '[.. | objects | select(.type? == "prometheus") | .uid] | unique')" = '["prom-x"]' ] \
    || fail "$f: dashboards.prometheusDatasourceUid must be pinned everywhere"
done
if render --set dashboards.prometheusDatasourceUid= >/dev/null 2>&1; then fail "an empty dashboards.prometheusDatasourceUid must fail"; fi

# 5. the overview's exporter-alive fallback without its namespace filter must fail the scope check:
#    once with an empty selector left behind, once as a bare metric next to the scoped first selector
overview="$src/files/dashboards/cert-exporter-overview.json"
for mutation in "cert_exporter_build_info{}" "cert_exporter_build_info"; do
  jq --arg to "$mutation" '(.panels[] | select(.title == "Expire after 1 year") | .targets[0].expr) |=
    sub("cert_exporter_build_info[{][^}]*[}]"; $to)' "$overview" > "$tmp/cert-exporter/files/dashboards/cert-exporter-overview.json"
  grep -Fq "$mutation)" "$tmp/cert-exporter/files/dashboards/cert-exporter-overview.json" || fail "mutation $mutation was not applied"
  if render | dashboard_json cert-exporter-overview.json | namespace_scoped; then fail "unscoped fallback passed: $mutation"; fi
done
cp "$overview" "$tmp/cert-exporter/files/dashboards/cert-exporter-overview.json"
# and removing it from one detail query
jq '(.panels[] | select(.type == "table") | .targets[0].expr) |= sub("namespace=~\"[$]namespace\", "; "")' "$source_json" > "$copy"
if render | dashboard_json | namespace_scoped; then fail "an unscoped table query passed"; fi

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
