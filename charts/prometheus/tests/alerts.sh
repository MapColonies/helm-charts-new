#!/usr/bin/env bash
# Tests the rendered alert rules ConfigMap (templates/alerts.yaml). It renders a copy of the chart
# without its dependencies, so no registry access or helm dependency build is needed. Needs python3
# with PyYAML to parse the rule file.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/prometheus"
cp -r "$src/templates" "$src/files" "$src/values.yaml" "$tmp/prometheus/"
printf 'apiVersion: v2\nname: prometheus\nversion: 0.0.0\n' > "$tmp/prometheus/Chart.yaml"
render() { helm template infra-prometheus "$tmp/prometheus" --namespace infra-x --show-only templates/alerts.yaml "$@" 2>&1; }
fail() { echo "FAIL: $1" >&2; exit 1; }
rules=$(grep -c '^      - uid: ' "$src/files/alerts/prometheus.yaml")
# rule_file: the rendered prometheus.yaml from a ConfigMap on stdin
rule_file() { awk '$0 == "  prometheus.yaml: |" { on = 1; next } on && /^  [^ ]/ { exit } on { print substr($0, 5) }'; }

# 1. off by default: the same ConfigMap and key hold only deleteRules for the rules' UIDs (Grafana
#    keeps a provisioned rule whose file is gone), following alerts.team; the dashboards ConfigMap
#    doesn't change when alerts are on
uids=$(sed -n 's/^      - uid: "__ALERT_TEAM__-\(.*\)"$/\1/p' "$src/files/alerts/prometheus.yaml")
for team in infra 3d; do
  out=$(render --set alerts.team=$team)
  grep -q '^  name: infra-prometheus-alerts$' <<<"$out" || fail "alerts off must render <release>-alerts"
  grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "alerts off: the sidecar label is missing"
  expected=$(printf 'apiVersion: 1\ndeleteRules:\n'; while read -r u; do printf '  - orgId: 1\n    uid: "%s-%s"\n' "$team" "$u"; done <<<"$uids")
  [ "$(rule_file <<<"$out")" = "$expected" ] || fail "alerts off (team $team) must render only deleteRules for the $rules UIDs"
done
dashboards() { helm template infra-prometheus "$tmp/prometheus" --namespace infra-x --show-only templates/dashboards.yaml "$@"; }
[ "$(dashboards)" = "$(dashboards --set alerts.enabled=true)" ] || fail "alerts.enabled must not change the dashboards"

# 2. on: one ConfigMap with the sidecar label, the eight Prometheus rules in infra/Prometheus
#    with alert_team "infra", evaluated every 30s, no placeholder left
out=$(render --set alerts.enabled=true)
grep -q '^  name: infra-prometheus-alerts$' <<<"$out" || fail "the ConfigMap must be <release>-alerts"
grep -q '^    mapcolonies.io/grafana-alerts: "true"$' <<<"$out" || fail "the sidecar label is missing"
file=$(rule_file <<<"$out")
[ "$rules" = 8 ] || fail "expected the 8 Prometheus rules, found $rules"
printf '%s\n' "$file" > "$tmp/rules.yaml"
python3 - "$tmp/rules.yaml" <<'EOF' || fail "the rule file is not what Grafana expects"
import re, sys, yaml
f = yaml.safe_load(open(sys.argv[1]))
assert set(f) == {"apiVersion", "groups"}, f"only apiVersion and groups allowed (provisioning guard), got {set(f)}"
(g,) = f["groups"]
assert (g["folder"], g["interval"], g["name"]) == ("infra/Prometheus", "30s", "prometheus"), g
rules = g["rules"]
# ServiceUnavailableAzure is used by several Prometheus rules, so its UID ends in -prometheus (ADR 5.4)
titles = ["ServiceUnavailableAzure", "PrometheusWALCorruption", "PrometheusStorageFull", "PrometheusTargetDown",
          "PrometheusConfigReloadFailed", "PrometheusRuleEvaluationSlow", "PrometheusTSDBCompactionFailed", "PrometheusSlowScrape"]
assert [r["uid"] for r in rules] == ["infra-ServiceUnavailableAzure-prometheus"] + ["infra-" + t for t in titles[1:]], [r["uid"] for r in rules]
assert [r["title"] for r in rules] == titles, [r["title"] for r in rules]
assert [r["for"] for r in rules] == ["90s", "90s", "10m", "5m", "2m", "5m", "0s", "5m"], [r["for"] for r in rules]
sev = {"PrometheusTargetDown", "PrometheusRuleEvaluationSlow", "PrometheusSlowScrape"}
# each rule keeps the annotations it has in Prometheus: only the first three have process and the rest
process = {"ServiceUnavailableAzure": "Prometheus", "PrometheusWALCorruption": "Prometheus", "PrometheusStorageFull": "Infra"}
for r in rules:
    assert len(r["uid"]) <= 40
    assert r["labels"]["alert_team"] == "infra" and r["labels"]["service"] == "Prometheus", r["labels"]
    assert r["labels"]["severity"] == ("warning" if r["title"] in sev else "critical"), r["labels"]
    assert "system" not in r["labels"] and "region" not in r["labels"], "no system/region while unset"
    a = r["annotations"]
    assert not any(re.search(r"\$value\b", v) for v in list(a.values()) + list(r["labels"].values())), "Grafana has no $value number: use $values.A.Value"
    assert a["team"] == "Infra" and a["effect"] == "Belongs to Infra", a
    assert a["message"] == a["summary"] and a["event"] == a.get("description", a["summary"]), r["uid"]
    assert "service_name" not in a, "Grafana rules carry no service_name"
    if r["title"] == "PrometheusSlowScrape":
        assert '{{ with $values.A }}took {{ printf "%.1f" .Value }}s{{ else }}not measured{{ end }}' in a["summary"], "the text must give the measured seconds (none when the query fails): the Slack message has no value line"
    if r["title"] in process:
        assert a["process"] == process[r["title"]] and a["site_name"] == "Azure" and a["summary_he"], a
    else:
        assert not {"process", "site_name", "summary_he", "description"} & set(a), a
    (q, c) = r["data"]
    assert q["datasourceUid"] == "prometheus" and q["model"]["instant"] is True, q
    e = q["model"]["expr"]
    # PrometheusStorageFull watches the chart's PVC in the release namespace, and its texts name it
    if r["title"] == "PrometheusStorageFull":
        assert 'persistentvolumeclaim="infra-prometheus-storage", job="k8s-svc-scrape", exported_namespace="infra-x"' in e, e
        assert all("infra-prometheus-storage" in a[k] for k in ("summary", "description", "summary_he")), a
    else:
        assert "namespace=" not in e and "infra-prometheus-storage" not in e, e
    # a recording rule (name with ":") goes away with the Prometheus rules at cutover; with
    # noDataState OK the copy would then go silent, so its expression must be inlined
    assert not re.search(r"[A-Za-z_]+:[A-Za-z_:]+", q["model"]["expr"]), r["uid"] + " reads a recording rule"
    assert c["model"] == {"refId": "C", "type": "math", "expression": "is_number($A)"}, c
    assert r["condition"] == "C" and r["noDataState"] == "OK", r
    # with for 0s, Error would alert on a single failed evaluation (a Prometheus restart)
    assert r["execErrState"] == ("KeepLast" if r["for"] == "0s" else "Error"), (r["uid"], r["execErrState"])
EOF
grep -q '__[A-Z][A-Z_]*__' <<<"$file" && fail "a placeholder was not replaced"
# Grafana expands $ everywhere except annotations and query models; the guard rejects it elsewhere
bad=$(grep -n '\$' <<<"$file" | grep -vE '^[0-9]+: *(#|summary: |description: |event: |message: |summary_he: )|^[0-9]+: *expression: is_number\(\$A\)$' || true)
[ -z "$bad" ] || fail "\$ outside annotations and query models: $bad"

# 3. system and region from global.alerting, as site-values passes it; alerts.* wins
out=$(render --set alerts.enabled=true --set global.alerting.system=mapcolonies --set global.alerting.region=eastus)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "system must fall back to global.alerting.system"
[ "$(grep -c '^              region: "eastus"$' <<<"$out")" = "$rules" ] || fail "region must fall back to global.alerting.region"
out=$(render --set alerts.enabled=true --set global.alerting.system=other --set alerts.system=mapcolonies)
[ "$(grep -c '^              system: "mapcolonies"$' <<<"$out")" = "$rules" ] || fail "alerts.system must win over global.alerting.system"

# 4. team, title and datasource follow the values
out=$(render --set alerts.enabled=true --set alerts.team=3d --set alerts.teamTitle=3D --set alerts.prometheusDatasourceUid=prom-2)
grep -q '^          - uid: "3d-ServiceUnavailableAzure-prometheus"$' <<<"$out" || fail "the UID prefix must follow alerts.team"
grep -q '^        folder: "3d/Prometheus"$' <<<"$out" || fail "the folder must follow alerts.team"
[ "$(grep -c '^              team: "3D"$' <<<"$out")" = "$rules" ] || fail "team must follow alerts.teamTitle"
[ "$(grep -c '^                datasourceUid: "prom-2"$' <<<"$out")" = "$rules" ] || fail "datasourceUid must follow alerts.prometheusDatasourceUid"

# 4b. PrometheusStorageFull follows the release namespace and the chart's PVC; the PVC is needed only
#     with alerts on
out=$(helm template prom-2 "$tmp/prometheus" --namespace mon --show-only templates/alerts.yaml --set alerts.enabled=true \
  --set prometheus.server.persistentVolume.existingClaim=prom-data)
grep -q 'persistentvolumeclaim="prom-data", job="k8s-svc-scrape", exported_namespace="mon"' <<<"$out" || fail "PrometheusStorageFull must follow the release namespace and existingClaim"
[ "$(grep -c 'prom-data' <<<"$out")" = 6 ] || fail "the PVC name must be in the expression and in the 5 texts that name it"
grep -q 'infra-x\|infra-prometheus-storage' <<<"$out" && fail "the default namespace or PVC is left in the rules"
render --set alerts.enabled=true --set prometheus.server.persistentVolume.existingClaim= >/dev/null && fail "alerts on without existingClaim must fail the render"
[ "$(render --set prometheus.server.persistentVolume.existingClaim= | rule_file | grep -c '^    uid: ')" = "$rules" ] || fail "alerts off must render the deleteRules without existingClaim"

# 5. bad values fail the render
for bad in "alerts.team=Infra" "alerts.component=a/b" "alerts.prometheusDatasourceUid=a b" "alerts.system=a\"b" \
           "alerts.team=a-team-name-that-is-far-too-long"; do
  render --set alerts.enabled=true --set "$bad" >/dev/null && fail "--set $bad must fail the render"
done
echo "alerts.sh: OK"
