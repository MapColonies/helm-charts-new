#!/usr/bin/env bash
# Tests the external alerting fields on the rendered alert rules ConfigMap: the service, system and
# region labels and the team, effect, event and message annotations. event and message must be
# copies of description and summary as Grafana reads them, and bad values must fail the render.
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

# 2. event and message are copies of description and summary, compared as Grafana gets them: the
#    rendered ConfigMap and the rule file inside it are decoded by Helm's own YAML parser (a tiny chart
#    with fromYaml), so folded lines, blank lines and indented paragraphs count as YAML defines them.
mkdir -p "$tmp/decode/templates" "$tmp/decode/files"
printf 'apiVersion: v2\nname: decode\nversion: 0.0.0\n' > "$tmp/decode/Chart.yaml"
cat > "$tmp/decode/templates/rules.yaml" <<'EOF'
{{- $cm := .Files.Get "files/rendered.yaml" | fromYaml }}
{{- if hasKey $cm "Error" }}{{ fail $cm.Error }}{{ end }}
{{- range $file, $text := $cm.data }}
{{- $doc := fromYaml $text }}
{{- if hasKey $doc "Error" }}{{ fail (printf "%s: %s" $file $doc.Error) }}{{ end }}
{{- range $doc.groups }}{{ range .rules }}
{{ toJson (dict "file" $file "title" .title "annotations" .annotations) }}
{{- end }}{{ end }}
{{- end }}
EOF
# annotations <chart dir>: each rendered rule's file, title and annotations, one JSON object per line
annotations() {
  helm template infra-cert-exporter "$1" --namespace infra-x --show-only templates/alerts.yaml > "$tmp/decode/files/rendered.yaml"
  helm template decode "$tmp/decode" | grep '^{'
}
# copies_differ <chart dir>: the rules whose event or message isn't an exact copy of description / summary
copies_differ() {
  annotations "$1" | jq -r 'select((.annotations.description // "") == "" or .annotations.event != .annotations.description
    or .annotations.message != .annotations.summary) | .file + ": " + .title'
}
[ "$(annotations "$tmp/cert-exporter" | wc -l | tr -d ' ')" = "$rules" ] || fail "each of the $rules rules must be decoded"
bad=$(copies_differ "$tmp/cert-exporter")
[ -z "$bad" ] || fail "event / message must be copies of description / summary: $bad"
# a blank line and an indented paragraph added to the folded event only: Grafana gets a different event
cp -R "$tmp/cert-exporter" "$tmp/drifted"
awk '/^          message: / && !done { print ""; print "              extra indented paragraph"; done = 1 } { print }' \
  "$src/files/alerts/certificate-expiry.yaml" > "$tmp/drifted/files/alerts/certificate-expiry.yaml"
[ -n "$(copies_differ "$tmp/drifted")" ] || fail "an event with an extra paragraph must not count as a copy"

# 3. system and region from alerts.*, else global.alerting.* (as site-values passes them); alerts.* wins
for args in "--set alerts.system=mapcolonies --set alerts.region=eastus" \
  "--set global.alerting.system=mapcolonies --set global.alerting.region=eastus" \
  "--set global.alerting.system=other --set global.alerting.region=westeu --set alerts.system=mapcolonies --set alerts.region=eastus" \
  "--set alerts.system=,alerts.region=null --set global.alerting.system=mapcolonies --set global.alerting.region=eastus"; do
  # shellcheck disable=SC2086
  out=$(render $args)
  [ "$(count '^              system: "mapcolonies"$' "$out")" = "$rules" ] || fail "system must be \"mapcolonies\" with $args"
  [ "$(count '^              region: "eastus"$' "$out")" = "$rules" ] || fail "region must be \"eastus\" with $args"
done

# an explicit 0 is a value, not unset: it must not fall back to global.alerting or drop the label
out=$(render --set alerts.system=0,global.alerting.system=central,alerts.region=0)
[ "$(count '^              system: "0"$' "$out")" = "$rules" ] || fail "alerts.system=0 must be kept"
[ "$(count '^              region: "0"$' "$out")" = "$rules" ] || fail "alerts.region=0 must be kept"

# 4. overrides: the team title follows the team, or alerts.teamTitle; service follows alerts.component
out=$(render --set alerts.team=raster)
grep -q '^              effect: "Belongs to Raster"$' <<<"$out" || fail "teamTitle must default to the team with a capital"
out=$(render --set alerts.team=3d --set alerts.teamTitle=3D)
[ "$(count '^              team: "3D"$' "$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
grep -q '^              effect: "Belongs to 3D"$' <<<"$out" || fail "effect must follow alerts.teamTitle"
# the title keeps a team slug starting with _ or - as it is
grep -q '^              effect: "Belongs to _platform"$' <<<"$(render --set alerts.team=_platform)" \
  || fail "team _platform must render with team title _platform"
grep -q '^              service: "Certificates"$' <<<"$(render --set alerts.component=Certificates)" \
  || fail "service must follow alerts.component"

# 5. Grafana templates are passed through, not rendered by Helm
# shellcheck disable=SC2016
[ "$(count '{{ *\$labels' "$(render)")" = "$(cat "$src"/files/alerts/*.yaml | grep -c '{{ *\$labels')" ] \
  || fail "Grafana {{ \$labels }} templates must be kept as written"

# 6. invalid values fail the render
# (a value holding a placeholder name would be replaced again by a later placeholder)
for args in "--set alerts.system=a:b" "--set alerts.region=east/us" "--set global.alerting.system=a:b" \
  "--set alerts.teamTitle=a:b" \
  "--set-string alerts.region=__SYSTEM__,alerts.system=west" "--set-string global.alerting.system=__REGION__" \
  "--set alerts.teamTitle=__SERVICE__" "--set alerts.component=a__TEAM_TITLE__" \
  "--set alerts.prometheusDatasourceUid=__FOR__"; do
  # shellcheck disable=SC2086
  if render $args >/dev/null 2>&1; then fail "render must fail with $args"; fi
done
if render --set-string 'alerts.teamTitle= x' >/dev/null 2>&1; then fail "a team title starting with a space must fail"; fi
echo "OK"
