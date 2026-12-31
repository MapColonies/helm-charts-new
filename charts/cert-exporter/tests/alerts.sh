#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). It renders a copy of the chart
# without its dependencies, so no registry access or helm dependency build is needed. Needs python3
# with PyYAML to parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/cert-exporter"
cp -R "$src/templates" "$src/files" "$src/values.yaml" "$tmp/cert-exporter/"
printf 'apiVersion: v2\nname: cert-exporter\nversion: 0.0.0\n' > "$tmp/cert-exporter/Chart.yaml"
render() { helm template infra-cert-exporter "$tmp/cert-exporter" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(grep -c '^      - uid: ' "$src/files/alerts/cert-exporter.yaml")
# rule_file: the rendered cert-exporter.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  cert-exporter.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }
# count <regex> <text>: how many lines match
count() { grep -c "$1" <<<"$2" || true; }

# 1. off by default
grep -q 'could not find template' <<<"$(render)" || fail "the alerts ConfigMap must not render by default"

# 2. on: one ConfigMap with the sidecar label, every rule in infra/cert-exporter with alert_team "infra"
#    and a UID infra-<title>, evaluated every 30s, the external fields, no placeholder left. The rule
#    file is decoded by PyYAML, so event / message are compared as the strings Grafana gets.
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-cert-exporter-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 1 ] || fail "expected the 1 certificate rule, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$rules" "$tmp/rules.yaml" <<'EOF' || fail "the rule file is not what Grafana expects"
import re, sys, yaml
f = yaml.safe_load(open(sys.argv[2]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/cert-exporter", "30s", "cert-exporter"), g
rules = g["rules"]
assert len(rules) == int(sys.argv[1])
for r in rules:
    assert r["uid"] == "infra-" + r["title"], r["uid"]
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "Certificate expiration", r["labels"]
    # SSLCertExpiringSoon templates its severity like the Prometheus rule; Grafana gets $values
    if r["title"] == "SSLCertExpiringSoon":
        assert r["labels"]["severity"] == "{{ if and $$values.A (lt $$values.A.Value 604800.0) }}critical{{ else }}warning{{ end }}", r["labels"]
    else:
        assert r["labels"]["severity"] in ("critical", "warning", "info"), r["labels"]
    assert not any(re.search(r"\$value\b(?!s)", v) for v in list(r["annotations"].values()) + list(r["labels"].values())), \
        "Grafana has no $value number: use $values.A.Value"
    assert "system" not in r["labels"] and "region" not in r["labels"], "no system/region while unset"
    a = r["annotations"]
    assert a["team"] == "Infra" and a["effect"] == "Belongs to Infra", a
    assert a.get("summary") and a.get("description"), r["title"] + ": summary and description must not be empty"
    assert a["event"] == a["description"] and a["message"] == a["summary"], r["title"] + ": event / message must be copies"
    assert "service_name" not in a, "Grafana rules carry no service_name"
    (q, c) = r["data"]
    assert q["datasourceUid"] == "prometheus" and q["model"]["instant"] is True, q
    # a recording rule (name with ":") goes away with the Prometheus rules at cutover; with
    # noDataState OK the copy would then go silent, so its expression must be inlined
    assert not re.search(r"[A-Za-z_]+:[A-Za-z_:]+", q["model"]["expr"]), r["title"] + " reads a recording rule"
    assert c["model"] == {"refId": "C", "type": "math", "expression": "is_number($A)"}, c
    assert r["condition"] == "C" and r["noDataState"] == "OK" and r["execErrState"] == "Error"
EOF
grep -q '__[A-Z][A-Z_]*__' <<<"$file" && fail "a placeholder was not replaced"
# Grafana expands $ everywhere except annotations and query models; the guard rejects it elsewhere
# ($$ is a literal $, used by the templated severity)
# shellcheck disable=SC2016
bad=$(grep -n '\$' <<<"$file" | grep -vE '^[0-9]+: *(#|summary: |description: |event: |message: )|^[0-9]+: *expression: is_number\(\$A\)$' \
  | grep -vF "severity: '{{ if and \$\$values.A (lt \$\$values.A.Value 604800.0) }}critical{{ else }}warning{{ end }}'" || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from alerts.*, else global.alerting.* (as site-values passes it); alerts.* wins;
#    an empty or null alerts.* falls back; an explicit 0 is a value and is kept
for args in "--set global.alerting.system=mapcolonies --set global.alerting.region=eastus" \
  "--set global.alerting.system=other --set global.alerting.region=westeu --set alerts.system=mapcolonies --set alerts.region=eastus" \
  "--set alerts.system=,alerts.region=null --set global.alerting.system=mapcolonies --set global.alerting.region=eastus"; do
  # shellcheck disable=SC2086
  out=$(render --set alerts.enabled=true $args)
  [ "$(count '^              system: "mapcolonies"$' "$out")" = "$rules" ] || fail "system must be \"mapcolonies\" with $args"
  [ "$(count '^              region: "eastus"$' "$out")" = "$rules" ] || fail "region must be \"eastus\" with $args"
done
out=$(render --set alerts.enabled=true --set alerts.system=0,global.alerting.system=central,alerts.region=0)
[ "$(count '^              system: "0"$' "$out")" = "$rules" ] || fail "alerts.system=0 must be kept"
[ "$(count '^              region: "0"$' "$out")" = "$rules" ] || fail "alerts.region=0 must be kept"

# 4. team, title, service and datasource follow the values
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-SSLCertExpiringSoon"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/cert-exporter"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(count '^              team: "3D"$' "$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(count '^              effect: "Belongs to 3D"$' "$out")" = "$rules" ] || fail "effect must follow alerts.teamTitle"
[ "$(count '^                datasourceUid: "prom-2"$' "$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"
grep -q '^              effect: "Belongs to Raster"$' <<<"$(render --set alerts.enabled=true --set alerts.team=raster)" \
  || fail "teamTitle must default to the team with a capital"
grep -q '^              effect: "Belongs to _platform"$' <<<"$(render --set alerts.enabled=true --set alerts.team=_platform)" \
  || fail "team _platform must render with team title _platform"
grep -q '^              service: "Certs"$' <<<"$(render --set alerts.enabled=true --set alerts.service=Certs)" \
  || fail "service must follow alerts.service"
out=$(render --set alerts.enabled=true --set alerts.service= --set alerts.component=Certificates)
grep -q '^              service: "Certificates"$' <<<"$out" || fail "an empty alerts.service must fall back to alerts.component"
grep -q '^        folder: "infra/Certificates"$' <<<"$out" || fail "the folder must follow alerts.component"
# an explicit 0 is a value, not unset: --set gives a number, which must not fall back to the default
grep -q '^              effect: "Belongs to 0"$' <<<"$(render --set alerts.enabled=true --set alerts.teamTitle=0)" \
  || fail "alerts.teamTitle=0 must be kept"
grep -q '^              service: "0"$' <<<"$(render --set alerts.enabled=true --set alerts.service=0)" \
  || fail "alerts.service=0 must be kept"

# 5. bad values fail the render (a value holding a placeholder name would be replaced again by a later one)
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.service=a:b" "alerts.teamTitle=a:b" \
           "alerts.prometheusDatasourceUid=a b" "alerts.system=a\"b" "alerts.region=east/us" \
           "global.alerting.system=a:b" "alerts.team=a-team-name-that-is-far-too-long" \
           "alerts.region=__SYSTEM__" "global.alerting.system=__REGION__" "alerts.teamTitle=__SERVICE__" \
           "alerts.service=a__SYSTEM__" "alerts.component=a__TEAM_TITLE__" "alerts.prometheusDatasourceUid=__FOLDER__"; do
  render --set alerts.enabled=true --set-string "$bad" >/dev/null && fail "--set-string $bad must fail the render"
done
render --set alerts.enabled=true --set-string 'alerts.teamTitle= x' >/dev/null && fail "a team title starting with a space must fail"
echo "alerts.sh: OK"
