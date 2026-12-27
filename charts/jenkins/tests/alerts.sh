#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). It renders a copy of the chart
# without its dependencies, so no registry access or helm dependency build is needed. Needs python3
# with PyYAML to parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/jenkins"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/jenkins/"
printf 'apiVersion: v2\nname: jenkins\nversion: 0.0.0\n' > "$tmp/jenkins/Chart.yaml"
render() { helm template infra-jenkins "$tmp/jenkins" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(grep -c '^      - uid: ' "$src/files/alerts/jenkins.yaml")
# rule_file: the rendered jenkins.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  jenkins.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }

# 1. off by default
grep -q 'could not find template' <<<"$(render)" || fail "the alerts ConfigMap must not render by default"

# 2. on: one ConfigMap with the sidecar label, every rule in infra/Jenkins with alert_team "infra"
#    and a UID infra-<title>, evaluated every 30s, no placeholder left
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-jenkins-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 7 ] || fail "expected the 7 Jenkins rules, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$rules" "$tmp/rules.yaml" <<'EOF' || fail "the rule file is not what Grafana expects"
import sys, yaml
f = yaml.safe_load(open(sys.argv[2]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/Jenkins", "30s", "jenkins"), g
rules = g["rules"]
assert len(rules) == int(sys.argv[1])
for r in rules:
    assert r["uid"] == "infra-" + r["title"], r["uid"]
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "Jenkins", r["labels"]
    assert r["labels"]["severity"] in ("critical", "warning", "info"), r["labels"]
    assert "system" not in r["labels"] and "region" not in r["labels"], "no system/region while unset"
    a = r["annotations"]
    assert a["team"] == "Infra" and a["effect"] == "Belongs to Infra", a
    assert a["event"] == a["description"] and a["message"] == a["summary"], r["title"]
    assert "service_name" not in a, "Grafana rules carry no service_name"
    (q, c) = r["data"]
    assert q["datasourceUid"] == "prometheus" and q["model"]["instant"] is True, q
    assert c["model"] == {"refId": "C", "type": "math", "expression": "is_number($A)"}, c
    assert r["condition"] == "C" and r["noDataState"] == "OK" and r["execErrState"] == "Error"
EOF
grep -q '__[A-Z][A-Z_]*__' <<<"$file" && fail "a placeholder was not replaced"
# Grafana expands $ everywhere except annotations and query models; the guard rejects it elsewhere
bad=$(grep -n '\$' <<<"$file" | grep -vE '^[0-9]+: *(#|description: |event: )|^[0-9]+: *expression: is_number\(\$A\)$' || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from global.alerting, as site-values passes it; alerts.* wins
out=$(render --set alerts.enabled=true --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
out=$(render --set alerts.enabled=true --set global.alerting.system=other --set alerts.system=mapcolonies)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"

# 4. team, title and datasource follow the values
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-JenkinsInstanceDown"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/Jenkins"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"

# 5. bad values fail the render
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.prometheusDatasourceUid=a b" "alerts.system=a\"b" \
           "alerts.team=a-team-name-that-is-far-too-long"; do
  render --set alerts.enabled=true --set "$bad" >/dev/null && fail "--set $bad must fail the render"
done
echo "alerts.sh: OK"
