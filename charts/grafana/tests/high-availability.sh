#!/usr/bin/env bash
# Render assertions for high availability: replicas, the Alertmanager cluster settings in
# grafana.ini, the headless Service, the PDB and the anti-affinity.
# Run from charts/grafana: tests/high-availability.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $*" >&2; exit 1; }
render() { helm template infra-grafana . --namespace infra-ns --set grafana.fullnameOverride=infra-grafana "$@"; }
ini() { yq 'select(.kind == "ConfigMap" and .metadata.name == "infra-grafana") | .data["grafana.ini"]' <<<"$1" |
  sed -n '/^\[unified_alerting\]/,/^\[/p'; }

# 1. default: 2 replicas, clustered through the headless Service, Recreate kept
out=$(render)
[ "$(yq 'select(.kind == "Deployment") | .spec.replicas' <<<"$out")" = 2 ] || fail "default replicas must be 2"
[ "$(yq 'select(.kind == "Deployment") | .spec.strategy.type' <<<"$out")" = Recreate ] || fail "strategy must stay Recreate"
a=$(ini "$out")
grep -qx 'ha_peers = infra-grafana-headless.infra-ns.svc:9094' <<<"$a" || fail "ha_peers must point at the headless Service: $a"
grep -qx 'ha_listen_address = ${POD_IP}:9094' <<<"$a" || fail "ha_listen_address must be \${POD_IP}:9094"
grep -qx 'ha_advertise_address = ${POD_IP}:9094' <<<"$a" || fail "ha_advertise_address must be \${POD_IP}:9094"
grep -qx 'ha_reconnect_timeout = 2m' <<<"$a" || fail "ha_reconnect_timeout must be 2m"
grep -qx 'ha_label = infra-ns-infra-grafana' <<<"$a" || fail "ha_label must be <namespace>-<fullname>: $a"
[ "$(yq 'select(.kind == "Service" and .metadata.name == "infra-grafana-headless") | .spec.ports[0].port' <<<"$out")" = 9094 ] ||
  fail "headless Service with port 9094 missing"
[ "$(yq 'select(.kind == "PodDisruptionBudget") | .spec.maxUnavailable' <<<"$out")" = 1 ] || fail "PDB must allow 1 unavailable"

# 2. the anti-affinity selects this release's Grafana pods
sel=$(yq 'select(.kind == "Deployment") | .spec.template.spec.affinity.podAntiAffinity.preferredDuringSchedulingIgnoredDuringExecution[0].podAffinityTerm.labelSelector.matchLabels | to_entries | .[] | .key + "=" + .value' <<<"$out" | sort | tr '\n' ' ')
[ "$sel" = "app.kubernetes.io/instance=infra-grafana app.kubernetes.io/name=grafana " ] || fail "anti-affinity selector: $sel"

# 3. replicas 1: no peers (no cluster), the rest still renders
out=$(render --set grafana.replicas=1)
[ "$(yq 'select(.kind == "Deployment") | .spec.replicas' <<<"$out")" = 1 ] || fail "replicas=1 not applied"
grep -qx 'ha_peers = ' <<<"$(ini "$out")" || fail "ha_peers must be empty with 1 replica"

# 4. replicas 3 is clustered too
grep -q '^ha_peers = infra-grafana-headless' <<<"$(ini "$(render --set grafana.replicas=3)")" || fail "replicas=3 must cluster"

echo PASS
