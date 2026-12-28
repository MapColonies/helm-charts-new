# postgres-exporter

Wraps the upstream [prometheus-postgres-exporter](https://github.com/prometheus-community/helm-charts/tree/main/charts/prometheus-postgres-exporter)
chart (7.5.2) with MapColonies defaults. Values for the upstream chart go under
`prometheus-postgres-exporter:`; keep `fullnameOverride` there so resource names don't change.

## Defaults

| Value (under `prometheus-postgres-exporter:`) | Default |
| --- | --- |
| `rbac.create`, `serviceAccount.create` | `false` |
| `serviceAccount.name` | `monitoring` |
| `podLabels` | MapColonies standard labels: `mapcolonies.io/component`, `part-of`, `owner`, `criticality`, `alloy-api-logs`, and `app_kubernetes_io_name: postgres-exporter` |
| `annotations` (pod) | `prometheus.io/scrape: "true"`, `prometheus.io/port: "9187"` |
| `resources` | requests `100m`/`50Mi`, limits `400m`/`500Mi` |
| `config.logLevel` | `info` |

Maps are merged, so site-values adds labels such as `mapcolonies.io/environment` to the standard
ones. Site-values sets the full `image` mapping (`image.registry`, `image.repository`, for
example `infra/prometheuscommunity/postgres-exporter` for the bundle's copy, and
`image.pullSecrets`), `config.datasource` (host, port, database and the Secret with the username
and password) and `podSecurityContext`. The chart doesn't set an image: without
`image.repository`, the upstream default `prometheuscommunity/postgres-exporter` is used under the
site's registry.

## Alerts

`templates/alerts.yaml` renders `files/alerts/*.yaml` into the `<release>-alerts` ConfigMap with the
`mapcolonies.io/grafana-alerts: "true"` label, for Grafana's alerts sidecar. It's off by default.
The rules are Grafana copies of the Prometheus PostgreSQL rules (MAPCO-10866 parallel run): same
expression, `for` and texts, with `$value` written as `$values.A.Value`.
`PostgreSQLHighConnectionsAzure` has the expression of Prometheus's recording rule
`pg:connection_usage_percent` inlined, so it keeps working when the cutover removes the Prometheus
rules, and templates its severity (critical from 100%, else warning) like the Prometheus rule. No
rule may read a recording rule (`tests/alerts.sh` checks it).

Grafana keeps a provisioned rule after its file is gone. So with `alerts.enabled: false` the
ConfigMap holds only `deleteRules` for the rules' UIDs, under the same keys:

- **Turning the alerts off:** set `alerts.enabled: false` and deploy. Removing the ConfigMap alone
  (or uninstalling the release) leaves the rules firing in Grafana; deploy with `false` first.
- **Changing `alerts.team`:** it changes the UIDs and the folder, and the old rules stay. Deploy
  with `alerts.enabled: false` and the old team first, then change the team and turn the alerts on.

| Value | Default | Description |
| --- | --- | --- |
| `alerts.enabled` | `false` | Render the rules; `false` renders `deleteRules` for their UIDs |
| `alerts.team` | `infra` | `alert_team` label, top-level folder and UID prefix (`<team>-<AlertName>`, at most 40 characters) |
| `alerts.component` | `PostgreSQL` | Folder under the team folder (`<team>/<component>`) and `service` label |
| `alerts.teamTitle` | team with a capital first letter | `team` and `effect` annotations |
| `alerts.system`, `alerts.region` | `global.alerting.system`, `global.alerting.region` | External alerting labels; no label while empty |
| `alerts.prometheusDatasourceUid` | `prometheus` | Prometheus datasource the rules query |

## Tests

`make test` runs `tests/alerts.sh`, which renders the alerts ConfigMap from a copy of the chart
without its dependency, and `tests/render.sh`, which builds the upstream dependency in a temporary
copy of the chart and checks that the defaults reach the rendered Deployment.
