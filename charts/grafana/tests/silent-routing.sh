#!/usr/bin/env bash
# Render assertions for silent alerts (label silent="true"): the first route of the
# notification-policy tree mutes them with an always-active mute timing, so they are evaluated
# and shown but notify nobody, and the other routes are unchanged.
# Needs helm and yq (v4).
# Run from charts/grafana: tests/silent-routing.sh
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "FAIL: $*" >&2; exit 1; }
render() {
  helm template t . --namespace infra --set grafana.alertingReceiverType=msteams \
    --set 'grafana.alertingTeamsWebhooks[0].team=infra' \
    --set 'grafana.alertingTeamsWebhooks[1].team=raster' "$@"
}
configmap() { N=$1 yq 'select(.kind == "ConfigMap" and .metadata.name == env(N))' <<<"$2"; }
# policy_file <rendered>: the chart's notification-policy.yaml
policy_file() { configmap t-alerting-provisioning "$1" | yq '.data["notification-policy.yaml"]'; }
# json <expression> <yaml>: compact, with sorted keys (list order is kept)
json() { yq -o=json -I=0 "$1 | sort_keys(..)" <<<"$2"; }

out=$(render)
np=$(policy_file "$out")

# 1. the silent route is the first child of the root, so no team route can take the alert first;
#    it has no continue, child routes or receiver
silent=$(json '.policies[0].routes[0]' "$np")
[ "$(yq '.matchers | length' <<<"$silent")" = 1 ] && [ "$(yq '.matchers[0]' <<<"$silent")" = 'silent = "true"' ] \
  || fail "the first root route must match exactly silent = \"true\", got $silent"
[ "$(yq -o=json -I=0 'keys' <<<"$silent")" = '["matchers","mute_time_intervals"]' ] \
  || fail "the silent route may only hold matchers and mute_time_intervals, got $silent"

# 2. it names one mute timing, defined in the same file and always active (Grafana rejects the
#    whole tree if a route names a missing one)
[ "$(yq '.mute_time_intervals | length' <<<"$silent")" = 1 ] || fail "the silent route must have one mute timing"
name=$(yq '.mute_time_intervals[0]' <<<"$silent")
[ "$name" = silent-alerts ] || fail "the mute timing must be silent-alerts, got $name"
timing=$(N=$name json '[.muteTimes[] | select(.name == env(N))]' "$np")
[ "$(yq 'length' <<<"$timing")" = 1 ] || fail "muteTimes must define $name once in notification-policy.yaml"
[ "$(yq '.[0].orgId' <<<"$timing")" = 1 ] || fail "$name must be in orgId 1"
# one interval, all day, without weekdays, months, days_of_month or years
[ "$(yq -o=json -I=0 '.[0].time_intervals' <<<"$timing")" = '[{"times":[{"end_time":"24:00","start_time":"00:00"}]}]' ] \
  || fail "$name must always be active, got $timing"

# 3. the root and the other routes are as they were before the silent route
expected=$(cat <<'YAML'
- orgId: 1
  receiver: infra-alerts
  group_by: [alert_team, severity, alertname]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers: ['alert_team = "infra"']
      receiver: infra-alerts
      routes:
        - matchers: ['notify_resolved = "false"', 'alert_group =~ ".+"']
          receiver: infra-alerts-digest
          group_by: [alert_team, alert_group]
          group_wait: 1m
          group_interval: 5m
          repeat_interval: 12h
        - matchers: ['notify_resolved = "false"']
          receiver: infra-alerts-no-resolve
          group_by: ['...']
          repeat_interval: 12h
        - matchers: ['severity =~ "warning|info"']
          repeat_interval: 12h
    - matchers: ['alert_team = "raster"']
      receiver: raster-alerts
      routes:
        - matchers: ['notify_resolved = "false"', 'alert_group =~ ".+"']
          receiver: raster-alerts-digest
          group_by: [alert_team, alert_group]
          group_wait: 1m
          group_interval: 5m
          repeat_interval: 12h
        - matchers: ['notify_resolved = "false"']
          receiver: raster-alerts-no-resolve
          group_by: ['...']
          repeat_interval: 12h
        - matchers: ['severity =~ "warning|info"']
          repeat_interval: 12h
YAML
)
got=$(json '.policies | del(.[0].routes[0])' "$np")
[ "$got" = "$(json . "$expected")" ] || fail "the root or another route changed: $got"

# 4. the alerting provisioning guard trusts the file that holds the route and the timing
trusted=$(configmap t-alerting-provisioning-guard "$out" | yq '.data["trusted-files"]')
grep -qxF namespace_infra.configmap_t-alerting-provisioning.notification-policy.yaml <<<"$trusted" \
  || fail "the guard must trust notification-policy.yaml"

# 5. no teams: no policy tree, so no silent route and no mute timing
np=$(policy_file "$(helm template t . --namespace infra)")
[ "$(json . "$np")" = '{"apiVersion":1}' ] || fail "no teams: only apiVersion expected, got $np"

echo PASS
