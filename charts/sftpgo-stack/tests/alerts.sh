#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). It renders a copy of the chart
# without its dependencies, so no registry access or helm dependency build is needed. Needs python3
# with PyYAML to parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/sftpgo-stack"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/sftpgo-stack/"
rm "$tmp/sftpgo-stack/templates/credentials-secret.yaml"  # needs credentials, not tested here
printf 'apiVersion: v2\nname: sftpgo-stack\nversion: 0.0.0\n' > "$tmp/sftpgo-stack/Chart.yaml"
render() { helm template infra-sftpgo "$tmp/sftpgo-stack" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(grep -c '^      - uid: ' "$src/files/alerts/sftpgo.yaml")
# rule_file: the rendered sftpgo.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  sftpgo.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }

# 1. off by default: the same ConfigMap and key hold only deleteRules for the rules' UIDs (Grafana
#    keeps a provisioned rule whose file is gone), following alerts.team; the dashboards ConfigMap
#    doesn't change when alerts are on
uids=$(sed -n 's/^      - uid: "__ALERT_TEAM__-\(.*\)"$/\1/p' "$src/files/alerts/sftpgo.yaml")
for team in infra 3d; do
  out=$(render --set alerts.team=$team)
  grep -q '^  name: infra-sftpgo-alerts$' <<<"$out" || fail "alerts off must render <release>-alerts"
  grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "alerts off: the sidecar label is missing"
  expected=$(printf 'apiVersion: 1\ndeleteRules:\n'; while read -r u; do printf '  - orgId: 1\n    uid: "%s-%s"\n' "$team" "$u"; done <<<"$uids")
  [ "$(rule_file <<<"$out")" = "$expected" ] || fail "alerts off (team $team) must render only deleteRules for the $rules UIDs"
done
dashboards() { helm template infra-sftpgo "$tmp/sftpgo-stack" --namespace infra-x --show-only templates/dashboards.yaml "$@"; }
[ "$(dashboards)" = "$(dashboards --set alerts.enabled=true)" ] || fail "alerts.enabled must not change the dashboards"

# 2. on: one ConfigMap with the sidecar label, the two SFTP storage rules in infra/SFTPGo with
#    alert_team "infra", evaluated every 30s, no placeholder left
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-sftpgo-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 2 ] || fail "expected the 2 SFTP storage rules, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$tmp/rules.yaml" <<'EOF' || fail "the rule file is not what Grafana expects"
import re, sys, yaml
f = yaml.safe_load(open(sys.argv[1]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/SFTPGo", "30s", "sftpgo"), g
rules = g["rules"]
titles = ["LowStorageAzure", "SftpStorageUnmonitored"]
assert [r["uid"] for r in rules] == ["infra-" + t for t in titles], [r["uid"] for r in rules]
assert [r["title"] for r in rules] == titles, [r["title"] for r in rules]
assert [r["for"] for r in rules] == ["3m", "30m"], [r["for"] for r in rules]
s = '{mountpoint="/mnt", namespace="infra-x"}'
size, avail = "node_filesystem_size_bytes" + s, "node_filesystem_avail_bytes" + s
exprs = [f"round(({size} - {avail}) / {size} * 100, 0.1) > 80",
         f"max by (namespace, mountpoint, device_error) (node_filesystem_device_error{s}) == 1 or on (namespace, mountpoint) absent({size})"]
# "and $$values.A": a failed query has no A, and the label would be the raw template text
severities = ["{{ if and $$values.A (gt $$values.A.Value 95.0) }}critical{{ else }}warning{{ end }}", "critical"]
for r, expr, severity in zip(rules, exprs, severities):
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "SFTPGo" and r["labels"]["impact"], r["labels"]
    assert r["labels"]["severity"] == severity, r["labels"]
    assert "system" not in r["labels"] and "region" not in r["labels"], "no system/region while unset"
    a = r["annotations"]
    assert not any(re.search(r"\$value\b", v) for v in list(a.values()) + list(r["labels"].values())), "Grafana has no $value number: use $values.A.Value"
    assert a["team"] == "Infra" and a["effect"] == "Belongs to Infra", a
    assert a["message"] == a["summary"] and a["event"] == a["description"], r["uid"]
    assert a["process"] == "File Storage" and a["site_name"] == "Azure" and a["summary_he"], a
    assert "/mnt" in a["summary"] and "/mnt" in a["summary_he"], a
    assert "service_name" not in a, "Grafana rules carry no service_name"
    (q, c) = r["data"]
    assert q["datasourceUid"] == "prometheus" and q["model"]["instant"] is True, q
    assert q["model"]["expr"] == expr, q["model"]["expr"]
    assert c["model"] == {"refId": "C", "type": "math", "expression": "is_number($A)"}, c
    assert r["condition"] == "C" and r["noDataState"] == "OK" and r["execErrState"] == "Error", r
assert "restart deploy/infra-sftpgo-node-exporter in infra-x" in rules[1]["annotations"]["summary"], rules[1]["annotations"]
EOF
grep -q '__[A-Z][A-Z_]*__' <<<"$file" && fail "a placeholder was not replaced"
# Grafana expands $ everywhere except annotations and query models; the guard rejects it elsewhere
# ($$ is a literal $)
bad=$(sed 's/\$\$//g' <<<"$file" | grep -n '\$' | grep -vE '^[0-9]+: *(#|summary: |description: |event: |message: |summary_he: )|^[0-9]+: *expression: is_number\(\$A\)$' || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from global.alerting, as site-values passes it; alerts.* wins
out=$(render --set alerts.enabled=true --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
out=$(render --set alerts.enabled=true --set global.alerting.system=other --set alerts.system=mapcolonies)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"

# 4. team, title and datasource follow the values; the rules follow the release and the mountpoint
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-LowStorageAzure"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/SFTPGo"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"
out=$(render --set alerts.enabled=true --set dashboards.prometheusDatasourceUid=prom-3)
[ "$(grep -c '^                datasourceUid: "prom-3"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must fall back to dashboards.prometheusDatasourceUid"
out=$(render --set alerts.enabled=true --set dashboards.prometheusDatasourceUid=prom-3 --set alerts.prometheusDatasourceUid=prom-2)
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "alerts.prometheusDatasourceUid must win over dashboards.prometheusDatasourceUid"
out=$(helm template sftp-2 "$tmp/sftpgo-stack" --namespace files --show-only templates/alerts.yaml --set alerts.enabled=true --set dashboards.mountpoint=/data)
[ "$(grep -o '{mountpoint="/data", namespace="files"}' <<<"$out" | wc -l | tr -d ' ')" = 5 ] || fail "every selector must follow the release namespace and dashboards.mountpoint"
grep -q 'restart deploy/sftp-2-node-exporter in files' <<<"$out" || fail "the restart hint must follow the release"
grep -q '/mnt\|infra-x\|infra-sftpgo' <<<"$out" && fail "the default mountpoint, namespace or release is left in the rules"

# 5. bad values fail the render
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.prometheusDatasourceUid=a b" "dashboards.prometheusDatasourceUid=" "alerts.system=a\"b" \
           "dashboards.mountpoint=mnt" "alerts.team=a-team-name-that-is-far-too-long"; do
  render --set alerts.enabled=true --set "$bad" >/dev/null && fail "--set $bad must fail the render"
done
echo "alerts.sh: OK"
