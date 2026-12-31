#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). Needs python3 with PyYAML to
# parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
render() { helm template infra-minio-monitoring "$src" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
rules=$(grep -c '^      - uid: ' "$src/files/alerts/minio.yaml")
# rule_file: the rendered minio.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  minio.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }

# 1. off by default: the same ConfigMap and key hold only deleteRules for the rules' UIDs (Grafana
#    keeps a provisioned rule whose file is gone), following alerts.team
uids=$(sed -n 's/^      - uid: "__ALERT_TEAM__-\(.*\)"$/\1/p' "$src/files/alerts/minio.yaml")
for team in infra 3d; do
  out=$(render --set alerts.team=$team)
  grep -q '^  name: infra-minio-monitoring-alerts$' <<<"$out" || fail "alerts off must render <release>-alerts"
  grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "alerts off: the sidecar label is missing"
  expected=$(printf 'apiVersion: 1\ndeleteRules:\n'; while read -r u; do printf '  - orgId: 1\n    uid: "%s-%s"\n' "$team" "$u"; done <<<"$uids")
  [ "$(rule_file <<<"$out")" = "$expected" ] || fail "alerts off (team $team) must render only deleteRules for the $rules UIDs"
done

# 2. on: one ConfigMap with the sidecar label, every rule in infra/MinIO with alert_team "infra"
#    and a UID infra-<title>-<target>, evaluated every 30s, no placeholder left
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-minio-monitoring-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 3 ] || fail "expected the 2 Minio rules and the S3 TCP rule, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$tmp/rules.yaml" <<'PY' || fail "the rule file is not what Grafana expects"
import re, sys, yaml
f = yaml.safe_load(open(sys.argv[1]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/MinIO", "30s", "minio"), g
rules = g["rules"]
# UIDs are stable: changing one leaves the old rule running in Grafana
assert [(r["uid"], r["title"]) for r in rules] == [
    ("infra-Minio-nodes", "Minio"),
    ("infra-Minio-capacity", "Minio"),
    ("infra-TcpServiceUnavailableAzure-s3", "TcpServiceUnavailableAzure"),
], [r["uid"] for r in rules]
# when MinIO is down its scrape fails and the node count is missing, not 0: the rule must also fire then
assert rules[0]["data"][0]["model"]["expr"].endswith(' or (up{job="minio-app"} == 0)'), rules[0]["data"][0]["model"]["expr"]
for r in rules:
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "MinIO", r["labels"]
    # the capacity rule templates its severity like the Prometheus rule; Grafana gets $values
    templated = "{{ if and $$values.A (gt $$values.A.Value 90.0) }}critical{{ else }}warning{{ end }}"
    if r["uid"] == "infra-Minio-capacity":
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
    expr = re.sub(r'"[^"]*"', '""', q["model"]["expr"])
    assert not re.search(r"[A-Za-z_]+:[A-Za-z_:]+", expr), r["title"] + " reads a recording rule"
    assert c["model"] == {"refId": "C", "type": "math", "expression": "is_number($A)"}, c
    assert r["condition"] == "C" and r["noDataState"] == "OK" and r["execErrState"] == "Error"
PY
grep -q '__[A-Z][A-Z_]*__' <<<"$file" && fail "a placeholder was not replaced"
# Grafana expands $ everywhere except annotations and query models; the guard rejects it elsewhere
# ($$ is a literal $, used by the templated severity)
bad=$(grep -n '\$' <<<"$file" | grep -vE '^[0-9]+: *(#|summary: |description: |event: |message: |summary_he: )|^[0-9]+: *expression: is_number\(\$A\)$' | grep -vF "severity: '{{ if and \$\$values.A (gt \$\$values.A.Value 90.0) }}critical{{ else }}warning{{ end }}'" || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from global.alerting, as site-values passes it; alerts.* wins
out=$(render --set alerts.enabled=true --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
out=$(render --set alerts.enabled=true --set global.alerting.system=other --set alerts.system=mapcolonies)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"

# 4. team, title and datasource follow the values
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-Minio-nodes"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/MinIO"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"

# 5. bad values fail the render
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.prometheusDatasourceUid=a b" "alerts.system=a\"b" \
           "alerts.team=a-longer-team-name"; do
  render --set alerts.enabled=true --set "$bad" >/dev/null && fail "--set $bad must fail the render"
done
echo "alerts.sh: OK"
