#!/usr/bin/env bash
# Tests the external alerting fields on the rendered alert rules ConfigMap: the service, system and
# region labels and the team, effect, event and message annotations. event and message must be
# copies of description and summary in the rule file, and bad values must fail the render.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/cert-exporter"
cp -R "$src/templates" "$src/files" "$src/values.yaml" "$tmp/cert-exporter/"
printf 'apiVersion: v2\nname: cert-exporter\nversion: 0.0.0\n' > "$tmp/cert-exporter/Chart.yaml"
render() { helm template infra-cert-exporter "$tmp/cert-exporter" --namespace infra-x --show-only templates/alerts.yaml "$@"; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(cat "$src"/files/alerts/*.yaml | grep -c '__ALERT_TEAM__')
# count <regex> <text>: how many lines match
count() { grep -c "$1" <<<"$2" || true; }

# 1. defaults: service from alerts.component, team and effect from the team name, no system or
#    region label, no placeholder left
out=$(render)
[ "$(count '^              service: "cert-exporter"$' "$out")" = "$rules" ] || fail "each rule must have service \"cert-exporter\""
[ "$(count '^              team: "Infra"$' "$out")" = "$rules" ] || fail "each rule must have team \"Infra\""
[ "$(count '^              effect: "Belongs to Infra"$' "$out")" = "$rules" ] || fail "each rule must have effect \"Belongs to Infra\""
grep -qE '^ *(system|region): ' <<<"$out" && fail "no system or region label while alerts.system and alerts.region are empty"
grep -q '__[A-Z_]*__' <<<"$out" && fail "a placeholder was not replaced"

# 2. event and message are copies of description and summary, in every rule of every file
for f in "$src"/files/alerts/*.yaml; do
  # field <name>: each rule's value of the annotation, one rule per line (folded lines joined)
  field() {
    awk -v key="          $1:" '
      index($0, key) == 1 { if (on) print v; v = substr($0, length(key) + 2); on = 1; next }
      on && /^            / { v = v " " substr($0, 13); next }
      on { print v; on = 0 }
      END { if (on) print v }' "$f"
  }
  [ -n "$(field description)" ] || fail "$f: no description found"
  [ "$(field event)" = "$(field description)" ] || fail "$f: event must be a copy of description"
  [ "$(field message)" = "$(field summary)" ] || fail "$f: message must be a copy of summary"
done

# 3. system and region from alerts.*, else global.alerting.* (as site-values passes them); alerts.* wins
for args in "--set alerts.system=mapcolonies --set alerts.region=eastus" \
  "--set global.alerting.system=mapcolonies --set global.alerting.region=eastus" \
  "--set global.alerting.system=other --set global.alerting.region=westeu --set alerts.system=mapcolonies --set alerts.region=eastus"; do
  # shellcheck disable=SC2086
  out=$(render $args)
  [ "$(count '^              system: "mapcolonies"$' "$out")" = "$rules" ] || fail "system must be \"mapcolonies\" with $args"
  [ "$(count '^              region: "eastus"$' "$out")" = "$rules" ] || fail "region must be \"eastus\" with $args"
done

# 4. overrides: the team title follows the team, or alerts.teamTitle; service follows alerts.component
out=$(render --set alerts.team=raster)
grep -q '^              effect: "Belongs to Raster"$' <<<"$out" || fail "teamTitle must default to the team with a capital"
out=$(render --set alerts.team=3d --set alerts.teamTitle=3D)
[ "$(count '^              team: "3D"$' "$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
grep -q '^              effect: "Belongs to 3D"$' <<<"$out" || fail "effect must follow alerts.teamTitle"
grep -q '^              service: "Certificates"$' <<<"$(render --set alerts.component=Certificates)" \
  || fail "service must follow alerts.component"

# 5. Grafana templates are passed through, not rendered by Helm
# shellcheck disable=SC2016
[ "$(count '{{ *\$labels' "$(render)")" = "$(cat "$src"/files/alerts/*.yaml | grep -c '{{ *\$labels')" ] \
  || fail "Grafana {{ \$labels }} templates must be kept as written"

# 6. invalid values fail the render
for args in "--set alerts.system=a:b" "--set alerts.region=east/us" "--set global.alerting.system=a:b" \
  "--set alerts.teamTitle=a:b" "--set alerts.teamTitle=-x"; do
  # shellcheck disable=SC2086
  if render $args >/dev/null 2>&1; then fail "render must fail with $args"; fi
done
echo "OK"
