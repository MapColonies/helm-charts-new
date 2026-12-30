# grafana

Wraps the community Grafana chart and provisions alerting for the teams in
`grafana.alertingTeamsWebhooks` (webhook setup: see the comments in `values.yaml`).

## Alert notifications

Per team, three contact points on the same webhook (`${<TEAM>_WEBHOOK}`), and a route under
`alert_team = "<team>"` that picks one of them. The first matching child route wins:

| Alert labels | Contact point | Messages |
| --- | --- | --- |
| `notify_resolved="false"` and any `alert_group` | `<team>-alerts-digest` | one digest per team and `alert_group`: grouped by `[alert_team, alert_group]`, first after 1m, follow-ups at most every 5m, repeated after 12h; no "resolved" message |
| `notify_resolved="false"` | `<team>-alerts-no-resolve` | one message per alert (`group_by: ['...']`); no "resolved" message |
| anything else | `<team>-alerts` | Grafana's default layout with the summary first and without the external alerting fields (`team_notification`), with "resolved" messages |

Alerts labelled `silent: "true"` never reach these routes: see [Silent alerts](#silent-alerts).

Message layouts (`files/notification-templates.yaml`, set on Slack and Teams receivers only):

- `team_notification`: Grafana's default message, minus the fields for the external alerting
  system (labels `system`, `region`, `service`; annotations `team`, `effect`, `event`,
  `message`) and the `Value: A=…, C=…` line, whose numbers have no unit: write a number that
  matters in the rule's text. Each alert starts with its `summary`, or says that the
  query failed (`DatasourceError`). The title is Grafana's default title without those three
  labels and `impact`.
- `no_resolve_notification`: per alert, `description`, then every other annotation as
  `Name: value` (except `digest_*` and `team`, `effect`, `event`, `message`), and its Silence link.
- `digest_notification`: title from the first alert's `digest_title` annotation (else its
  alertname) and the alert count; one line per firing alert from `digest_line` (else
  `summary`), at most 25 with a "showing the first 25 of N" note; the first alert's
  `digest_footer` once; one Silence link prefilled with the group labels (narrow it before
  saving).

To send a rule's alerts as a digest, give it the labels `alert_team`, `notify_resolved: "false"`
and `alert_group: <name>`, and the `digest_*` annotations. Example: the Gatekeeper deploy
alerts (`gatekeeper-constraints`, `alert_group=gatekeeper-deploy`).

Alertmanager resends the whole group when alerts join it: a digest that comes after the first
one lists the alerts already sent too.

### Silent alerts

To watch a new rule before it notifies anyone, give it the label `silent: "true"`. The rule is
evaluated and shown in Grafana, but sends no firing or resolved messages. Adding the label to a rule
that is already firing can send one last "resolved" message for the alert without it.

- It wins over `severity`, `notify_resolved` and `alert_group`, and covers teams that are not in
  the list too.
- Only the exact value `"true"` is silent.
- The route (first in the policy tree) and the always-active mute timing `silent-alerts` come from
  this chart. They are only rendered when `alertingTeamsWebhooks` is set, so on an install that never
  had teams the label does nothing.
- Limit: a rule with `notification_settings` (its own receiver) bypasses the notification policy
  tree, so the label has no effect on it.

## Provisioning sidecars

Three kiwigrid `k8s-sidecar` containers load Grafana resources from labelled ConfigMaps and Secrets:
alerts (`mapcolonies.io/grafana-alerts`), dashboards (`mapcolonies.io/grafana-dashboards`) and
datasources (`mapcolonies.io/grafana-datasources`).

- **Image:** `grafana.sidecar.image.tag`, pulled from our registry (`infra/kiwigrid/k8s-sidecar`). To
  bump it, first mirror the new tag from `quay.io/kiwigrid/k8s-sidecar`, as `linux/amd64` because the
  cluster nodes are amd64:
  `docker pull --platform linux/amd64 quay.io/kiwigrid/k8s-sidecar:<tag>`, then `docker tag` and
  `docker push` to `<registry>/infra/kiwigrid/k8s-sidecar:<tag>`.
- **Health ports:** each sidecar has its own `HEALTH_PORT`: dashboards 8080, alerts 8081, datasources
  8082. The upstream chart sets it only on the init containers. If two sidecars share a port, every
  start logs `OSError: [Errno 98] Address in use` from the one that loses.
- **Dashboards before Grafana starts:** Grafana provisions dashboards once at startup, before the
  dashboards sidecar has written any file, and the provider (`disableDelete: false`) deletes a
  provisioned dashboard whose file is missing. So every pod start deleted all sidecar dashboards from
  the shared database until the sidecar wrote them back, about 30 s later: with 2 replicas they were
  gone from both pods, and their version history and stars were lost. The init container
  `grafana-init-sc-dashboard-list` (`grafana.extraInitContainers`) runs the same k8s-sidecar once
  with `METHOD=LIST` into the dashboards volume, with the sidecar's image, resources and env, then
  exits; the watching sidecar takes over from there. Its env is the ConfigMap
  `<release>-dashboards-list-env` (`templates/dashboards-list-env.yaml`): the sidecar's env as the
  upstream chart builds it, `grafana.sidecar.dashboards.env` included, minus `REQ_*` (Grafana isn't
  running yet) and `WATCH_*`. `grafana.sidecar.dashboards.envValueFrom` can't go into a ConfigMap,
  so the render fails if it is set. Upstream's `sidecar.dashboards.initDashboards` doesn't fit: it replaces the watching
  sidecar, which needs native sidecar containers (Kubernetes 1.29+). Helm replaces lists, so an
  override of `extraInitContainers` must keep this entry, and turning the dashboards sidecar off
  means removing it (the render fails until then).

## High availability

Grafana runs `grafana.replicas` pods (default 2). Set it per environment; 1 turns clustering off.

- **How it works:** all pods share the database and evaluate every rule. With more than one
  replica, their built-in Alertmanagers form a cluster (memberlist gossip on port 9094, TCP and
  UDP), found through the headless Service `<fullname>-headless` (`unified_alerting.ha_peers`). They
  share silences and the notification log, so one pod sends each notification and the others skip
  it. If gossip breaks, each pod sends its own copy: duplicates, never a lost notification.
- **Needs a shared database** (Postgres). With the default SQLite each pod has its own data.
- **Upgrades still stop every pod** for about a minute: the strategy stays `Recreate`, so two
  Grafana versions never migrate the database at once. HA covers a pod crash or a node drain.
- **Scheduling:** a preferred pod anti-affinity puts the pods on different nodes when it can. The
  PDB (`maxUnavailable: 1`) lets a drain evict one pod at a time; with 1 replica it doesn't block
  the drain.
- **Check the cluster:** each pod's `/metrics` (scraped through the `prometheus.io` annotations)
  has `grafana_alertmanager_cluster_members` (should equal the replicas),
  `grafana_alertmanager_cluster_health_score` (0 is healthy) and `grafana_alertmanager_peer_position`
  (0 sends first).
- **Port 9094** is only used between Grafana's own pods; the headless Service has no cluster IP.
  A NetworkPolicy in Grafana's namespace must allow it.
- **One cluster per release:** `ha_label` (`<namespace>-<fullname>`) tags every gossip message, so
  two Grafanas on the same Kubernetes cluster never join each other, even if a pod IP is reused.

## Alerting provisioning guard

The alerts sidecar copies every ConfigMap labelled `mapcolonies.io/grafana-alerts` in its namespaces
into one folder, and Grafana reads that whole folder on each reload. Without a check, any team that
can create a ConfigMap there could:

- replace the notification policy tree for everyone (`policies`; the last file read wins), reset it
  (`resetPolicies`), or change contact points, templates and mute timings;
- stop the reload for every team with one file that fails to parse or a rule that fails Grafana's
  checks (for example an interval that isn't a multiple of 10s, or a UID longer than 40 characters);
- show secrets in a rule title or label: Grafana expands `$VAR`, `${VAR}`, `$__env{...}` and
  `$__file{...}` in every provisioned string except rule annotations and query models, so
  `${INFRA_WEBHOOK}` or `$__file{/var/run/secrets/kubernetes.io/serviceaccount/token}` would be
  shown in the UI and in notifications.

So the alerts sidecar runs `files/alerting-provisioning-guard.py` (k8s-sidecar `SCRIPT`) after it
writes files and before it calls the reload:

- **Trusted:** only this chart's own files (`<release>-alerting-provisioning` in the release
  namespace), listed exactly in the `trusted-files` key of `<release>-alerting-provisioning-guard`.
  Anyone who can create ConfigMaps in the release namespace is trusted the same way.
- **Every other file** may only hold `apiVersion` (1), `groups` and `deleteRules`, must parse as
  Grafana parses it (no duplicate keys; no anchors or aliases, which can hide an alias bomb that
  would stop the reload and hang the sidecar), must pass the checks Grafana does when it maps and stores
  rules (name, folder `<a>/<b>`, interval, UID, title, queries, condition, states, durations,
  `orgId` 1), and may not use `$` outside annotations and query models (`$$` is a literal `$`). A
  file that doesn't is **removed**. Files without a `.yaml`, `.yml` or `.json` suffix are left
  alone, since Grafana skips them.
- **Unique file names:** the alerts sidecar names files `namespace_<ns>.configmap_<name>.<key>`
  (`UNIQUE_FILENAMES`, set on that sidecar only), so two ConfigMaps with the same key no longer
  overwrite each other, and the guard can tell the chart's files apart. The dashboards keep their
  names (`grafana.sidecar.enableUniqueFilenames` would rename them too, so the chart refuses it).
- **Removed files stay removed** until their ConfigMap changes (`ignoreAlreadyProcessed`); then the
  guard checks the new version.
- **Logs:** one line per removed file with the reason (field paths, never contents), an `ERROR` line
  for a file it could not remove (it goes on with the others), a warning when two files define the
  same rule UID, and a summary per run:
  `kubectl logs <grafana pod> -c grafana-sc-alerts | grep provisioning-guard`.
- **Turning it off:** `grafana.sidecar.alerts.script: ""`.

Not covered:

- A team file can still use any folder, labels or `notification_settings.receiver`, so it can route
  its alerts to another team's contact point, and its `deleteRules` can delete any file-provisioned
  rule by UID.
- A rule whose UID already belongs to a rule made in the UI still fails the reload (provenance
  mismatch); the guard can't see Grafana's database.
- When the pod starts, Grafana reads the folder once on its own. A file written in the moment
  between the sidecar writing it and the guard removing it would be read; the reload that follows
  re-applies the chart's files.

## Tests

No CI; run by hand from `charts/grafana` (after `helm dependency build`):
`for t in tests/*.sh; do bash "$t"; done`. `tests/provisioning-guard.sh` also needs Python 3 with
PyYAML (`PYTHON=/path/to/python` to pick one).
