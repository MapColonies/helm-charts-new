#!/usr/bin/env bash
# Renders the chart with its upstream dependency and checks that the MapColonies defaults reach it.
set -euo pipefail
src="$(cd "$(dirname "$0")/.." && pwd)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cp -r "$src" "$tmp/postgres-exporter"
rm -rf "$tmp/postgres-exporter/charts" "$tmp/postgres-exporter/Chart.lock"
helm dependency build "$tmp/postgres-exporter" >/dev/null
render() { helm template infra-postgres-exporter "$tmp/postgres-exporter" --namespace infra-x "$@"; }

# check <name> <python expression on d = the Deployment, kinds = rendered kinds> <manifests on stdin>
check() {
  python3 -c '
import sys, yaml
docs = [d for d in yaml.safe_load_all(sys.stdin) if d]
kinds = sorted(d["kind"] for d in docs)
d = next(x for x in docs if x["kind"] == "Deployment")
pod = d["spec"]["template"]
if not eval(sys.argv[2]):
    sys.exit("FAIL: " + sys.argv[1])
' "$1" "$2"
}

std='{"app_kubernetes_io_name": "postgres-exporter", "mapcolonies.io/component": "infrastructure", "mapcolonies.io/part-of": "monitoring", "mapcolonies.io/owner": "infra", "mapcolonies.io/criticality": "internal", "mapcolonies.io/alloy-api-logs": "true"}'
res='{"requests": {"cpu": "100m", "memory": "50Mi"}, "limits": {"cpu": "400m", "memory": "500Mi"}}'

# 1. defaults: no ServiceAccount or RBAC objects, the monitoring ServiceAccount, the standard pod
#    labels, the scrape annotations, the default resources and log level
out=$(render)
check "no ServiceAccount, Role or RoleBinding must be rendered" \
  'not {"ServiceAccount", "Role", "RoleBinding"} & set(kinds)' <<<"$out"
check "the pod must use the monitoring ServiceAccount" \
  'pod["spec"]["serviceAccountName"] == "monitoring"' <<<"$out"
check "the pod must have the standard labels" \
  "$std.items() <= pod['metadata']['labels'].items()" <<<"$out"
check "the pod must have the Prometheus scrape annotations on port 9187" \
  '{"prometheus.io/scrape": "true", "prometheus.io/port": "9187"}.items() <= pod["metadata"]["annotations"].items()' <<<"$out"
check "the exporter must have the default resources" \
  "pod['spec']['containers'][0]['resources'] == $res" <<<"$out"
check "the exporter must log at info" \
  '"--log.level=info" in pod["spec"]["containers"][0]["args"]' <<<"$out"

# 2. site values: a pod label is added to the standard ones, resources and fullnameOverride are
#    taken as given
out=$(render --set-string 'prometheus-postgres-exporter.podLabels.mapcolonies\.io/environment=dev' \
  --set prometheus-postgres-exporter.resources.limits.memory=1Gi \
  --set prometheus-postgres-exporter.fullnameOverride=infra-postgres-exporter)
check "a site pod label must be added to the standard labels" \
  "$std.items() <= pod['metadata']['labels'].items() and pod['metadata']['labels']['mapcolonies.io/environment'] == 'dev'" <<<"$out"
check "a site resources value must override the default" \
  'pod["spec"]["containers"][0]["resources"]["limits"] == {"cpu": "400m", "memory": "1Gi"}' <<<"$out"
check "fullnameOverride must name the Deployment" \
  'd["metadata"]["name"] == "infra-postgres-exporter"' <<<"$out"

echo "postgres-exporter render tests passed"
