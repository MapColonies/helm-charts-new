#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). It renders a copy of the chart
# without its dependencies, so no registry access or helm dependency build is needed. Needs python3
# with PyYAML to parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/postgres-exporter"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/postgres-exporter/"
printf 'apiVersion: v2\nname: postgres-exporter\nversion: 0.0.0\n' > "$tmp/postgres-exporter/Chart.yaml"
render() { helm template infra-postgres-exporter "$tmp/postgres-exporter" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(grep -c '^      - uid: ' "$src/files/alerts/postgresql.yaml")
# rule_file: the rendered postgresql.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  postgresql.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }

# 1. off by default: the same ConfigMap and key hold only deleteRules for the rules' UIDs (Grafana
#    keeps a provisioned rule whose file is gone), following alerts.team
uids=$(sed -n 's/^      - uid: "__ALERT_TEAM__-\(.*\)"$/\1/p' "$src/files/alerts/postgresql.yaml")
for team in infra 3d; do
  out=$(render --set alerts.team=$team)
  grep -q '^  name: infra-postgres-exporter-alerts$' <<<"$out" || fail "alerts off must render <release>-alerts"
  grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "alerts off: the sidecar label is missing"
  expected=$(printf 'apiVersion: 1\ndeleteRules:\n'; while read -r u; do printf '  - orgId: 1\n    uid: "%s-%s"\n' "$team" "$u"; done <<<"$uids")
  [ "$(rule_file <<<"$out")" = "$expected" ] || fail "alerts off (team $team) must render only deleteRules for the $rules UIDs"
done

# 2. on: one ConfigMap with the sidecar label, every rule in infra/PostgreSQL with alert_team "infra"
#    and a UID infra-<title>, evaluated every 30s, no placeholder left
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-postgres-exporter-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 5 ] || fail "expected the 5 PostgreSQL rules, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$rules" "$tmp/rules.yaml" <<'EOF' || fail "the rule file is not what Grafana expects"
import re, sys, yaml
f = yaml.safe_load(open(sys.argv[2]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/PostgreSQL", "30s", "postgresql"), g
rules = g["rules"]
assert len(rules) == int(sys.argv[1])
for r in rules:
    assert r["uid"] == "infra-" + r["title"], r["uid"]
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "PostgreSQL", r["labels"]
    # PostgreSQLHighConnectionsAzure templates its severity like the Prometheus rule; Grafana gets $values
    templated = "{{ if and $$values.A (ge $$values.A.Value 100.0) }}critical{{ else }}warning{{ end }}"
    if r["title"] == "PostgreSQLHighConnectionsAzure":
        assert r["labels"]["severity"] == templated, r["labels"]
    else:
        assert r["labels"]["severity"] in ("critical", "warning", "info"), r["labels"]
    assert not any("$value " in v or v.endswith("$value") or "$value}" in v for v in list(r["annotations"].values()) + list(r["labels"].values())), "Grafana has no $value number: use $values.A.Value"
    assert "system" not in r["labels"] and "region" not in r["labels"], "no system/region while unset"
    a = r["annotations"]
    assert a["team"] == "Infra" and a["effect"] == "Belongs to Infra", a
    assert a["event"] == a["description"] and a["message"] == a["summary"], r["title"]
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
bad=$(grep -n '\$' <<<"$file" | grep -vE '^[0-9]+: *(#|summary: |description: |event: |message: |summary_he: )|^[0-9]+: *expression: is_number\(\$A\)$' | grep -vF "severity: '{{ if and \$\$values.A (ge \$\$values.A.Value 100.0) }}critical{{ else }}warning{{ end }}'" || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from global.alerting, as site-values passes it; alerts.* wins
out=$(render --set alerts.enabled=true --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
out=$(render --set alerts.enabled=true --set global.alerting.system=other --set alerts.system=mapcolonies)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"

# 4. team, title and datasource follow the values
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-PostgreSQLDownAzure"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/PostgreSQL"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"

# 5. bad values fail the render
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.prometheusDatasourceUid=a b" "alerts.system=a\"b" \
           "alerts.team=a-team-name-that-is-far-too-long"; do
  render --set alerts.enabled=true --set "$bad" >/dev/null && fail "--set $bad must fail the render"
done
echo "alerts.sh: OK"
