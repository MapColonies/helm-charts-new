#!/usr/bin/env bash
# Render assertions for the provisioning sidecars: image tag, one health port per sidecar, and the
# dashboards LIST init container that writes the dashboard files before Grafana starts.
# Run from charts/grafana: tests/sidecars.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $*" >&2; exit 1; }
out=$(helm template t . --namespace infra --show-only charts/grafana/templates/deployment.yaml)

# containers: name, image and HEALTH_PORT of each sidecar
sidecars=$(yq -r '.spec.template.spec.containers[] | select(.name | test("-sc-")) |
  .name + " " + .image + " " + ((.env // [])[] | select(.name == "HEALTH_PORT") | .value)' <<<"$out")

for sc in sc-alerts sc-dashboard sc-datasources; do
  grep -q -- "-$sc " <<<"$sidecars" || fail "$sc container missing"
done

# 1. every sidecar runs the k8s-sidecar tag pinned in values.yaml
tag=$(yq '.grafana.sidecar.image.tag' values.yaml)
[ "$(grep -c "k8s-sidecar:$tag " <<<"$sidecars")" = 3 ] || fail "all 3 sidecars must use k8s-sidecar:$tag"

# 2. each sidecar has its own health port (8080 dashboards, 8081 alerts, 8082 datasources)
grep -q -- '-sc-dashboard .* 8080$' <<<"$sidecars" || fail "sc-dashboard must use HEALTH_PORT 8080"
grep -q -- '-sc-alerts .* 8081$' <<<"$sidecars" || fail "sc-alerts must use HEALTH_PORT 8081"
grep -q -- '-sc-datasources .* 8082$' <<<"$sidecars" || fail "sc-datasources must use HEALTH_PORT 8082"

# 3. the LIST init container runs the dashboards sidecar's image and resources into its volume
init=$(yq -o json -I0 '.spec.template.spec.initContainers[] | select(.name == "grafana-init-sc-dashboard-list")' <<<"$out")
[ -n "$init" ] || fail "init-sc-dashboard-list init container missing"
sc=$(yq -o json -I0 '.spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard")' <<<"$out")
[ "$(yq -r .image <<<"$init")" = "$(yq -r .image <<<"$sc")" ] || fail "init container image differs from sc-dashboard"
[ "$(yq -o json -I0 .resources <<<"$init")" = "$(yq -o json -I0 .resources <<<"$sc")" ] ||
  fail "init container resources differ from sc-dashboard"
mount='.volumeMounts[] | select(.name == "sc-dashboard-volume") | .mountPath'
[ "$(yq -r "$mount" <<<"$init")" = "$(yq -r "$mount" <<<"$sc")" ] || fail "init container must mount sc-dashboard-volume like sc-dashboard"
[ "$(yq -r '.envFrom[0].configMapRef.name' <<<"$init")" = t-dashboards-list-env ] ||
  fail "init container must take its env from the t-dashboards-list-env ConfigMap"

# 4. the init container's env (the ConfigMap) is the sidecar's whole env, except METHOD (LIST),
# HEALTH_PORT, REQ_* (no reload) and WATCH_*. The sidecar's env is read as the kubelet reads it: the
# later of two entries with the same name wins.
skip='test("^(METHOD|HEALTH_PORT|REQ_.*|WATCH_.*)$") | not'
env_check() { # <case name> [helm args...]
  local name=$1; shift
  local r cm sc_env init_env
  r=$(helm template t . --namespace infra "$@" --show-only charts/grafana/templates/deployment.yaml \
    --show-only templates/dashboards-list-env.yaml) || fail "$name: render failed"
  cm=$(yq 'select(.kind == "ConfigMap") | .data' <<<"$r")
  [ "$(yq -r .METHOD <<<"$cm")" = LIST ] || fail "$name: init container must use METHOD=LIST"
  init_env=$(yq -r "to_entries | map(select(.key | $skip)) | sort_by(.key) | .[] | .key + \"=\" + .value" <<<"$cm")
  sc_env=$(yq -r "select(.kind == \"Deployment\") | .spec.template.spec.containers[] |
    select(.name == \"grafana-sc-dashboard\") | .env | map(select(.valueFrom == null)) |
    (.[] as \$e ireduce ({}; .[\$e.name] = (\$e.value | tostring))) |
    to_entries | map(select(.key | $skip)) | sort_by(.key) | .[] | .key + \"=\" + .value" <<<"$r")
  [ "$init_env" = "$sc_env" ] || fail "$name: init container env differs from sc-dashboard:
$(diff <(echo "$sc_env") <(echo "$init_env"))"
}
d=grafana.sidecar.dashboards
env_check defaults
env_check "dashboards.env" --set "$d.env.UNIQUE_FILENAMES=true" --set "$d.env.FOO=bar" --set "$d.env.REQ_RETRY_TOTAL=3"
env_check "all settings" --set "$d.labelValue=yes" --set "$d.resourceName=a" --set "$d.logLevel=DEBUG" \
  --set "$d.searchNamespace={infra,prod}" --set "$d.defaultFolderName=general" --set "$d.script=/s.sh" \
  --set grafana.sidecar.skipTlsVerify=true --set "$d.ignoreAlreadyProcessed=true" --set "$d.folderAnnotation=null"
env_check "sidecar.logLevel" --set grafana.sidecar.logLevel=WARN
env_check enableUniqueFilenames --set grafana.sidecar.enableUniqueFilenames=true --set "$d.env.UNIQUE_FILENAMES=false" \
  --set grafana.sidecar.alerts.script=null

# envValueFrom can't go into the ConfigMap: render fails rather than leave it out
if helm template t . --set "$d.envValueFrom.X.secretKeyRef.name=s" --set "$d.envValueFrom.X.secretKeyRef.key=k" >/dev/null 2>&1; then
  fail "render must fail when grafana.sidecar.dashboards.envValueFrom is set"
fi

# 5. without the dashboards sidecar the init container (and its volume) would be missing: render fails
if helm template t . --set grafana.sidecar.dashboards.enabled=false >/dev/null 2>&1; then
  fail "render must fail when the dashboards sidecar is off and the init container is kept"
fi

echo PASS
