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

# 3. the LIST init container runs the dashboards sidecar's image and settings into its volume
init=$(yq -o json -I0 '.spec.template.spec.initContainers[] | select(.name == "grafana-init-sc-dashboard-list")' <<<"$out")
[ -n "$init" ] || fail "init-sc-dashboard-list init container missing"
sc=$(yq -o json -I0 '.spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard")' <<<"$out")
env() { yq -r ".env[] | select(.name == \"$2\") | .value" <<<"$1"; }
[ "$(env "$init" METHOD)" = LIST ] || fail "init container must use METHOD=LIST"
for v in LABEL FOLDER RESOURCE FOLDER_ANNOTATION; do
  [ "$(env "$init" $v)" = "$(env "$sc" $v)" ] || fail "init container $v differs from sc-dashboard"
done
[ "$(yq -r .image <<<"$init")" = "$(yq -r .image <<<"$sc")" ] || fail "init container image differs from sc-dashboard"
[ "$(yq -o json -I0 .resources <<<"$init")" = "$(yq -o json -I0 .resources <<<"$sc")" ] ||
  fail "init container resources differ from sc-dashboard"
mount='.volumeMounts[] | select(.name == "sc-dashboard-volume") | .mountPath'
[ "$(yq -r "$mount" <<<"$init")" = "$(yq -r "$mount" <<<"$sc")" ] || fail "init container must mount sc-dashboard-volume like sc-dashboard"
[ "$(env "$init" NAMESPACE)" = infra ] || fail "init container NAMESPACE must default to the release namespace"
[ "$(env "$init" REQ_URL)" = "" ] || fail "init container must not reload Grafana (it isn't running yet)"

# 4. with searchNamespace, both list the same namespaces
ns=$(helm template t . --namespace infra --show-only charts/grafana/templates/deployment.yaml \
  --set 'grafana.sidecar.dashboards.searchNamespace={infra,prod}' |
  yq -r '.spec.template.spec | (.initContainers[] | select(.name == "grafana-init-sc-dashboard-list") | .env[] | select(.name == "NAMESPACE") | .value) + " " + (.containers[] | select(.name == "grafana-sc-dashboard") | .env[] | select(.name == "NAMESPACE") | .value)')
[ "$ns" = "infra,prod infra,prod" ] || fail "init container and sc-dashboard NAMESPACE differ: $ns"

# 5. without the dashboards sidecar the init container (and its volume) would be missing: render fails
if helm template t . --set grafana.sidecar.dashboards.enabled=false >/dev/null 2>&1; then
  fail "render must fail when the dashboards sidecar is off and the init container is kept"
fi

echo PASS
