#!/usr/bin/env bash
# Asserts on the rendered alert rules ConfigMap: alerts.team sets every rule's alert_team label
# and, with alerts.component, the folder <team>/<component>. Every rule carries the external
# alerting fields (service, system, region labels; team, effect, event, message annotations). Grafana's own {{ }} templates in the
# rule files must survive the render, and bad values must fail it.
set -euo pipefail
cd "$(dirname "$0")/.."

render() { helm template infra-alloy . --show-only templates/alerts.yaml "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
files=$(ls files/alerts/*.yaml | wc -l | tr -d ' ')
rules=$(grep -c '__ALERT_TEAM__' files/alerts/*.yaml | awk -F: '{n+=$2} END{print n}')

# 1. defaults: every file in infra/Alloy, every rule alert_team "infra", no placeholder left
out=$(render)
[ "$(grep -c '^        folder: "infra/Alloy"$' <<<"$out")" = "$files" ] || fail "each of the $files files must be in folder infra/Alloy"
[ "$(grep -c '^              alert_team: "infra"$' <<<"$out")" = "$rules" ] || fail "each of the $rules rules must have alert_team \"infra\""
grep -q '__[A-Z_]*__' <<<"$out" && fail "a placeholder was not replaced"
# every metric selector selects only the release namespace's series: namespace= on Alloy's own metrics, and
# exported_namespace= on kube-state-metrics' (there namespace is kube-state-metrics' own). No metric without a selector.
exprs=$(render --namespace infra-dev | sed -nE "s/^ *expr: '(.*)'$/\1/p")
[ "$(wc -l <<<"$exprs" | tr -d ' ')" = "$(grep -c '^ *expr: ' <<<"$out")" ] || fail "each expr must be one single-quoted line"
selectors=$(grep -oE '[a-zA-Z_:][a-zA-Z0-9_:]*[{][^}]*[}]' <<<"$exprs")
while IFS= read -r selector; do
  case $selector in kube_*) label=exported_namespace ;; *) label=namespace ;; esac
  grep -qE "[{ ,]$label=\"infra-dev\"[,}]" <<<"$selector" || fail "selector must have $label=\"infra-dev\": $selector"
done <<<"$selectors"
bare=$(sed -E 's/[a-zA-Z_:][a-zA-Z0-9_:]*[{][^}]*[}]//g; s/"[^"]*"//g; s/[[][^]]*[]]//g; s/(^|[^a-zA-Z0-9_])(by|without|on|ignoring|group_left|group_right) *\([^)]*\)/\1/g' <<<"$exprs" \
  | grep -oE '(^|[^a-zA-Z0-9_:])[a-zA-Z_:][a-zA-Z0-9_:]* *[(]?' | sed -E 's/^[^a-zA-Z_:]//' \
  | grep -vE '[(]$|^(and|or|unless|bool|offset|group_left|group_right) *$' || true)
[ -z "$bare" ] || fail "metrics without a namespace selector: $(xargs <<<"$bare")"

# external alerting fields: service, team and effect on every rule; no system or region label while unset
[ "$(grep -c '^              service: "Alloy"$' <<<"$out")" = "$rules" ] || fail "each rule must have service \"Alloy\""
[ "$(grep -c '^              team: "Infra"$' <<<"$out")" = "$rules" ] || fail "each rule must have team \"Infra\""
[ "$(grep -c '^              effect: "Belongs to Infra"$' <<<"$out")" = "$rules" ] || fail "each rule must have effect \"Belongs to Infra\""
grep -qE '^ *(system|region): ' <<<"$out" && fail "no system or region label while alerts.system and alerts.region are empty"
# event and message are copies of description and summary, in every rule of every file
for f in files/alerts/*.yaml; do
  pairs=$(awk '/^          summary: /{s=substr($0,20)} /^          description: /{d=substr($0,24)}
    /^          event: /{if (substr($0,18) != d) print "event"} /^          message: /{if (substr($0,20) != s) print "message"}' "$f")
  [ -z "$pairs" ] || fail "$f: $(xargs <<<"$pairs") must be a copy of description / summary"
  [ "$(grep -c '^          event: ' "$f")" = "$(grep -c '^          description: ' "$f")" ] || fail "$f: each rule needs an event"
  [ "$(grep -c '^          message: ' "$f")" = "$(grep -c '^          summary: ' "$f")" ] || fail "$f: each rule needs a message"
done
out=$(render --set alerts.system=mapcolonies --set alerts.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "each rule must have system \"mapcolonies\""
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "each rule must have region \"eastus\""
# only global.alerting set, as site-values passes it: both labels come from there
out=$(render --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
# alerts.* wins over global.alerting
out=$(render --set global.alerting.system=other --set global.alerting.region=westeu --set alerts.system=mapcolonies --set alerts.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "alerts.region must win over global.alerting.region"
grep -q '^              effect: "Belongs to Raster"$' <<<"$(render --set alerts.team=raster)" || fail "teamTitle must default to the team with a capital"
out=$(render --set alerts.team=3d --set alerts.teamTitle=3D)
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"

# 2. Grafana templates are passed through, not rendered by Helm
[ "$(grep -c '{{ *\$labels' <<<"$out")" = "$(cat files/alerts/*.yaml | grep -c '{{ *\$labels')" ] \
  || fail "Grafana {{ \$labels }} templates must be kept as written"

# 3. overrides
out=$(render --set alerts.team=raster --set alerts.component=Collector)
grep -q '^        folder: "raster/Collector"$' <<<"$out" || fail "folder must follow alerts.team and alerts.component"
grep -q 'alert_team: "infra"' <<<"$out" && fail "alert_team must follow alerts.team"
render --set 'alerts.component=OpenTelemetry Collector' | grep -q '^        folder: "infra/OpenTelemetry Collector"$' \
  || fail "a component with a space must be allowed"

# 4. a team starting with a digit stays a string
render --set alerts.team=3d | grep -q '^              alert_team: "3d"$' || fail "alert_team 3d must be quoted"

# 5. invalid values fail the render
for args in "--set alerts.team=Infra" "--set alerts.team=" "--set alerts.component=" "--set alerts.component=a/b" \
  "--set alerts.system=a:b" "--set alerts.region=east/us" "--set alerts.teamTitle=a:b"; do
  # shellcheck disable=SC2086
  if render $args >/dev/null 2>&1; then fail "render must fail with $args"; fi
done
# a workload outside the release namespace would go unwatched by the rules; overriding to the release namespace is fine
for workload in alloy alloy-logs; do
  if render --namespace infra-services --set "$workload.namespaceOverride=shippers" >/dev/null 2>&1; then
    fail "render must fail with $workload.namespaceOverride outside the release namespace"
  fi
  render --namespace infra-services --set "$workload.namespaceOverride=infra-services" >/dev/null \
    || fail "$workload.namespaceOverride equal to the release namespace must render"
done
# the component is written inside a quoted YAML string, so a quote or other symbol must fail the render.
# A leading or trailing space would make a second folder that looks like the first one.
for component in 'My "Alloy"' 'a:b' ' Alloy' 'Alloy '; do
  if render --set "alerts.component=$component" >/dev/null 2>&1; then fail "render must fail with alerts.component=$component"; fi
done

echo "OK"
