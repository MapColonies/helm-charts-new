#!/usr/bin/env bash
# Alerting provisioning guard: how it is wired into the alerts sidecar, the render-time checks,
# and the script itself on sample files (real Alloy rule files plus one variant per check).
# Needs helm, yq (v4) and Python 3 with PyYAML; set PYTHON=/path/to/python if python3 has none.
# Run from charts/grafana: tests/provisioning-guard.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $*" >&2; exit 1; }
PY=${PYTHON:-python3}
"$PY" -c 'import yaml' 2>/dev/null || fail "$PY has no PyYAML: pip install pyyaml, or set PYTHON"

render() { helm template t . --namespace infra --set 'grafana.alertingTeamsWebhooks[0].team=infra' "$@"; }
out=$(render)
container() { N=$1 yq 'select(.kind == "Deployment") | .spec.template.spec.containers[] | select(.name == env(N))' <<<"$out"; }
env_of() { N=$2 yq '.env[] | select(.name == env(N)) | .value' <<<"$1"; }
configmap() { N=$1 yq 'select(.kind == "ConfigMap" and .metadata.name == env(N))' <<<"$out"; }

# 1. wiring: only the alerts sidecar gets unique file names, the script and the mount
alerts=$(container grafana-sc-alerts)
[ "$(env_of "$alerts" UNIQUE_FILENAMES)" = true ] || fail "sc-alerts must set UNIQUE_FILENAMES=true"
[ "$(env_of "$alerts" IGNORE_ALREADY_PROCESSED)" = true ] || fail "sc-alerts must set IGNORE_ALREADY_PROCESSED=true"
[ "$(env_of "$alerts" SCRIPT)" = /opt/alerting-provisioning-guard/guard.py ] || fail "sc-alerts must run the guard"
[ "$(yq '.volumeMounts[] | select(.name == "alerting-provisioning-guard") | .mountPath + " " + (.readOnly | tostring)' <<<"$alerts")" \
  = "/opt/alerting-provisioning-guard true" ] || fail "sc-alerts must mount the guard read-only"
[ "$(yq 'select(.kind == "Deployment") | .spec.template.spec.volumes[] | select(.name == "alerting-provisioning-guard") |
  .configMap.name + " " + (.configMap.defaultMode | tostring)' <<<"$out")" = "t-alerting-provisioning-guard 365" ] \
  || fail "the guard volume must be ConfigMap t-alerting-provisioning-guard with mode 0555"
for sc in grafana-sc-dashboard grafana-sc-datasources; do
  c=$(container $sc)
  [ -z "$(env_of "$c" UNIQUE_FILENAMES)$(env_of "$c" SCRIPT)" ] || fail "$sc must not get UNIQUE_FILENAMES or SCRIPT"
done

guard=$(configmap t-alerting-provisioning-guard)
[ -n "$guard" ] || fail "ConfigMap t-alerting-provisioning-guard missing"
[ "$(yq '.metadata.labels | has("mapcolonies.io/grafana-alerts")' <<<"$guard")" = false ] \
  || fail "the guard ConfigMap must not carry the alerts label (the sidecar would load it)"
# (compared without trailing newlines: yq prints one more)
[ "$(yq '.data["guard.py"]' <<<"$guard")" = "$(cat files/alerting-provisioning-guard.py)" ] \
  || fail "guard.py in the ConfigMap must be files/alerting-provisioning-guard.py"
trusted=$(yq '.data["trusted-files"]' <<<"$guard")
expected=$(configmap t-alerting-provisioning | yq '.data | keys | .[] | "namespace_infra.configmap_t-alerting-provisioning." + .')
[ "$(sort <<<"$trusted")" = "$(sort <<<"$expected")" ] \
  || fail "trusted-files must list exactly the chart's own files: got [$trusted], want [$expected]"
none=$(helm template t . --namespace infra | N=t-alerting-provisioning-guard yq 'select(.metadata.name == env(N)) | .data["trusted-files"]')
grep -q notification-templates <<<"$none" && fail "no teams: trusted-files must not list notification-templates.yaml"

# 2. render-time checks
expect_render_failure() { if render "$@" >/dev/null 2>&1; then fail "render must fail with $*"; fi; }
expect_render_failure --set grafana.sidecar.enableUniqueFilenames=true
expect_render_failure --set grafana.sidecar.alerts.env.UNIQUE_FILENAMES=false
expect_render_failure --set grafana.sidecar.alerts.ignoreAlreadyProcessed=false
off=$(render --set grafana.sidecar.alerts.script= --set grafana.sidecar.alerts.env.UNIQUE_FILENAMES=false \
  --set grafana.sidecar.alerts.ignoreAlreadyProcessed=false) || fail "the guard must be optional (script: \"\")"
[ -z "$(N=grafana-sc-alerts yq 'select(.kind == "Deployment") | .spec.template.spec.containers[] |
  select(.name == env(N)) | .env[] | select(.name == "SCRIPT") | .value' <<<"$off")" ] || fail "script: \"\" must drop SCRIPT"

# 3. the script on sample files
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dir=$work/alerting
mkdir "$dir"
printf '%s\n' "$trusted" >"$work/trusted"
keep=() drop=()
# Trusted: the chart's own files, as the sidecar names them (they hold contactPoints, ${..._WEBHOOK}, policies)
for key in $(configmap t-alerting-provisioning | yq '.data | keys | .[]'); do
  K=$key yq '.data[env(K)]' <<<"$(configmap t-alerting-provisioning)" >"$dir/namespace_infra.configmap_t-alerting-provisioning.$key"
  keep+=("namespace_infra.configmap_t-alerting-provisioning.$key")
done
# The same file from another namespace is not trusted
cp "$dir/namespace_infra.configmap_t-alerting-provisioning.notification-policy.yaml" \
  "$dir/namespace_prod.configmap_t-alerting-provisioning.notification-policy.yaml"
drop+=(namespace_prod.configmap_t-alerting-provisioning.notification-policy.yaml)
# Real rule files: the Alloy chart's, with its placeholders filled as its alerts.yaml does
for f in ../alloy/files/alerts/*.yaml; do
  name=namespace_infra.configmap_infra-alloy-alerts.$(basename "$f")
  sed -e 's/__ALERT_TEAM__/infra/g' -e 's#__FOLDER__#infra/Alloy#g' -e 's/__ALLOY_LOGS_STATEFULSET__/infra-alloy-logs/g' \
    "$f" >"$dir/$name"
  keep+=("$name")
done
[ "${#keep[@]}" -gt 4 ] || fail "expected the Alloy rule files as samples"

cat >"$work/base.yaml" <<'EOF'
apiVersion: 1
groups:
  - orgId: 1
    name: sample
    folder: infra/Sample
    interval: 1m
    rules:
      - uid: infra-sample
        title: Sample down
        condition: B
        data:
          - refId: A
            relativeTimeRange: {from: 600, to: 0}
            datasourceUid: prometheus
            model: {refId: A, expr: 'up{job="sample"} == 0', interval: '$__interval'}
          - refId: B
            datasourceUid: __expr__
            model: {refId: B, type: math, expression: '$A > 0'}
        for: 5m
        noDataState: OK
        execErrState: Error
        labels: {alert_team: infra}
        annotations:
          summary: '{{ $labels.instance }} is down'
EOF
n=0
# sample keep|drop <yq expression applied to base.yaml> [file suffix]: one variant, with its own uid
sample() {
  n=$((n + 1))
  local name="namespace_team.configmap_sample-$n.rules${3:-.yaml}" out=(-o yaml)
  [ "${3:-}" = .json ] && out=(-o json)
  yq "${out[@]}" ".groups[0].rules[0].uid = \"t-$n\" | $2" "$work/base.yaml" >"$dir/$name"
  if [ "$1" = keep ]; then keep+=("$name"); else drop+=("$name"); fi
}
raw() { # raw keep|drop <name>: file content from stdin
  cat >"$dir/$2"
  if [ "$1" = keep ]; then keep+=("$2"); else drop+=("$2"); fi
}

sample keep '.'                                                   # a valid rule file
sample keep '.' .json                                             # the same as JSON
sample keep '.groups[0].rules[0].title = "Costs over $$5"'        # $$ is a literal $
sample keep '.groups[0].rules[0].record = {"metric": "sample_up", "from": "A"} | del(.groups[0].rules[0].condition)'
sample keep '.deleteRules = [{"orgId": 1, "uid": "old-rule"}]'
sample drop '.policies = [{"orgId": 1, "receiver": "evil"}]'
sample drop '.resetPolicies = [1]'
sample drop '.contactPoints = [{"orgId": 1, "name": "evil", "receivers": []}]'
sample drop '.deleteContactPoints = [{"orgId": 1, "uid": "infra-alerts"}]'
sample drop '.templates = [{"orgId": 1, "name": "evil", "template": "x"}]'
sample drop '.muteTimes = [{"orgId": 1, "name": "always"}]'
sample drop '.groups[0].rules[0].title = "${INFRA_WEBHOOK} SECRET-MARKER"'
sample drop '.groups[0].rules[0].labels.token = "$__file{/var/run/secrets/kubernetes.io/serviceaccount/token}"'
sample drop '.groups[0].folder = "$HOSTNAME"'
sample drop '.groups[0].rules[0].notification_settings = {"receiver": "$__env{GF_SECURITY_ADMIN_PASSWORD}"}'
sample drop '.groups[0].rules[0].uid = "a-uid-that-is-longer-than-forty-characters"'
sample drop '.groups[0].rules[0].uid = "infra.sample"'
sample drop 'del(.groups[0].rules[0].uid)'
sample drop '.groups[0].interval = "15s"'
sample drop 'del(.groups[0].interval)'
sample drop '.groups[0].folder = "infra//Sample"'
sample drop 'del(.groups[0].name)'
sample drop '.groups[0].orgId = 2'
sample drop '.groups[0].rules[0].title = ""'
sample drop '.groups[0].rules[0].condition = "C"'
sample drop 'del(.groups[0].rules[0].condition)'
sample drop '.groups[0].rules[0].data = []'
sample drop '.groups[0].rules[0].data[0].model = "up == 0"'
sample drop '.groups[0].rules[0].for = "5 minutes"'
sample drop '.groups[0].rules[0].execErrState = "Errors"'
sample drop '.groups[0].rules[0].noDataState = "Normal"'
sample drop '.groups[0].rules[0].labels.nested = {"a": "b"}'
sample drop '.groups[0].rules[0].notification_settings = {"receiver": ""}'
sample drop '.groups[0].rules[0].missing_series_evals_to_resolve = -1'
sample drop '.deleteRules = [{"uid": "bad uid"}]'
sample drop '.apiVersion = 2'
raw keep namespace_team.configmap_empty.rules.yaml </dev/null
raw keep namespace_team.configmap_docs.README.md <<<'policies: Grafana skips files without .yaml, .yml or .json'
raw drop namespace_team.configmap_bad.list.yaml <<<'- groups: []'
raw drop namespace_team.configmap_bad.invalid.yaml <<<'groups: [ {name: x'
raw drop namespace_team.configmap_bad.duplicate.yaml < <(printf 'apiVersion: 1\ngroups: []\ngroups: []\n')
# YAML anchors and aliases: an alias bomb in a query model (Grafana's yaml.v3 rejects it, and loading
# it would hang the guard), and a harmless-looking alias in labels
raw drop namespace_team.configmap_bad.alias-bomb.yaml <<'EOF'
apiVersion: 1
groups:
  - orgId: 1
    name: bomb
    folder: infra/Sample
    interval: 1m
    rules:
      - uid: infra-bomb
        title: Bomb
        condition: A
        data:
          - refId: A
            datasourceUid: prometheus
            model:
              refId: A
              a: &a [x, x, x, x, x, x, x, x, x]
              b: &b [*a, *a, *a, *a, *a, *a, *a, *a, *a]
              c: &c [*b, *b, *b, *b, *b, *b, *b, *b, *b]
              d: &d [*c, *c, *c, *c, *c, *c, *c, *c, *c]
              e: &e [*d, *d, *d, *d, *d, *d, *d, *d, *d]
              f: &f [*e, *e, *e, *e, *e, *e, *e, *e, *e]
              g: &g [*f, *f, *f, *f, *f, *f, *f, *f, *f]
              h: &h [*g, *g, *g, *g, *g, *g, *g, *g, *g]
              i: [*h, *h, *h, *h, *h, *h, *h, *h, *h]
EOF
raw drop namespace_team.configmap_bad.alias.yaml < <(yq '.groups[0].rules[0].uid = "t-alias" |
  .groups[0].rules[0].labels anchor = "l" | .groups[0].rules[0].annotations.team alias = "l"' "$work/base.yaml")
grep -q '\*l' "$dir/namespace_team.configmap_bad.alias.yaml" || fail "the alias sample has no alias"
raw drop namespace_team.configmap_bad.binary.yaml < <(printf '\xff\xfe\x00')
mkdir "$dir/namespace_team.configmap_bad.folder.yaml" && touch "$dir/namespace_team.configmap_bad.folder.yaml/x"
drop+=(namespace_team.configmap_bad.folder.yaml)
# Two files with the same rule uid are kept, with a warning
yq '.groups[0].rules[0].uid = "shared-uid"' "$work/base.yaml" >"$dir/namespace_a.configmap_x.rules.yaml"
yq '.groups[0].rules[0].uid = "shared-uid"' "$work/base.yaml" >"$dir/namespace_b.configmap_y.rules.yaml"
keep+=(namespace_a.configmap_x.rules.yaml namespace_b.configmap_y.rules.yaml)

guard() { FOLDER=$dir GUARD_TRUSTED_FILES=${GUARD_TRUSTED_FILES:-$work/trusted} GUARD_LOG=$work/log "$PY" files/alerting-provisioning-guard.py; }
# Safe modes first: without unique file names, or without the trusted list, nothing is removed
before=$(ls "$dir" | wc -l)
if UNIQUE_FILENAMES=false guard; then fail "the guard must exit 1 without UNIQUE_FILENAMES=true"; fi
if UNIQUE_FILENAMES=true GUARD_TRUSTED_FILES=$work/missing guard; then fail "the guard must exit 1 without the trusted list"; fi
[ "$(ls "$dir" | wc -l)" = "$before" ] || fail "the guard must not remove anything when it can't run safely"

: >"$work/log"
UNIQUE_FILENAMES=true guard || fail "the guard must exit 0"
for f in "${keep[@]}"; do [ -f "$dir/$f" ] || fail "kept file removed: $f"; done
for f in "${drop[@]}"; do
  [ ! -e "$dir/$f" ] || fail "file not removed: $f"
  grep -qF "removed $f: " "$work/log" || fail "no log line for removed $f"
done
grep -q "rule uid 'shared-uid' is in 2 files" "$work/log" || fail "a uid in two files must be logged"
grep -q 'SECRET-MARKER' "$work/log" && fail "the log must not contain file contents"
"$PY" -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1])]' "$work/log" || fail "every log line must be JSON"
grep -q "kept $(( ${#keep[@]} - 4 )), removed ${#drop[@]}\"" "$work/log" \
  || fail "summary must count the team files (not the 3 trusted files or README.md): $(tail -1 "$work/log")"
grep -qF 'removed namespace_team.configmap_bad.alias-bomb.yaml: line 16: YAML anchors and aliases are not allowed' "$work/log" \
  || fail "the alias bomb must be removed for its anchor"

# A file that can't be removed is logged, and the other files are still checked
if [ "$(id -u)" != 0 ]; then # root can remove files from a read-only folder
  ro=$work/read-only
  mkdir "$ro"
  printf 'policies: []\n' >"$ro/namespace_team.configmap_a.rules.yaml"
  printf 'policies: []\n' >"$ro/namespace_team.configmap_b.rules.yaml"
  chmod 555 "$ro"
  : >"$work/log"
  FOLDER=$ro UNIQUE_FILENAMES=true GUARD_TRUSTED_FILES=$work/trusted GUARD_LOG=$work/log "$PY" files/alerting-provisioning-guard.py \
    || { chmod 755 "$ro"; fail "the guard must exit 0 when a file can't be removed"; }
  chmod 755 "$ro"
  [ "$(grep -c '"ERROR".*could not remove namespace_team.configmap_[ab].rules.yaml' "$work/log")" = 2 ] \
    || fail "both files must be checked and logged as not removed: $(cat "$work/log")"
  grep -q 'checked 2 team files, kept 0, removed 0, could not remove 2"' "$work/log" \
    || fail "summary must count the files that couldn't be removed: $(tail -1 "$work/log")"
fi

echo PASS
