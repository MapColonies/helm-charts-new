# minio-monitoring

Grafana alert rules for MinIO and the S3 endpoint. The chart has no workload: MinIO runs outside
the cluster, and Prometheus scrapes it (job `minio-app`) and the S3 TCP probe (job
`blackbox-exporter-tcp`).

## Alerts

`templates/alerts.yaml` renders `files/alerts/*.yaml` into the `<release>-alerts` ConfigMap with the
`mapcolonies.io/grafana-alerts: "true"` label, for Grafana's alerts sidecar. It's off by default.
The rules are Grafana copies of the Prometheus rules (MAPCO-10866 parallel run): same expression,
`for` and texts, with `$value` written as `$values.A.Value`.

| UID | Alert | Fires when |
| --- | --- | --- |
| `<team>-Minio-nodes` | `Minio` | No MinIO node is online, or Prometheus can't scrape MinIO, for 3m. The only `minio-app` target is MinIO itself, so when MinIO is down the node count is missing, not 0 |
| `<team>-Minio-capacity` | `Minio` | MinIO usable capacity is over 85% used for 3m: critical over 90%, else warning |
| `<team>-TcpServiceUnavailableAzure-s3` | `TcpServiceUnavailableAzure` | The S3 TCP probe isn't scraped for 180s |

Both `Minio` rules share an alert name, and the S3 TCP rule shares its name with the SFTP probe
rule, so each UID ends in a target. A UID must not change: Grafana keeps the old rule running.

Grafana keeps a provisioned rule after its file is gone. So with `alerts.enabled: false` the
ConfigMap holds only `deleteRules` for the rules' UIDs, under the same keys:

- **Turning the alerts off:** set `alerts.enabled: false` and deploy. Removing the ConfigMap alone
  (or uninstalling the release) leaves the rules firing in Grafana; deploy with `false` first.
- **Changing `alerts.team`:** it changes the UIDs and the folder, and the old rules stay. Deploy
  with `alerts.enabled: false` and the old team first, then change the team and turn the alerts on.

| Value | Default | Description |
| --- | --- | --- |
| `alerts.enabled` | `false` | Render the rules; `false` renders `deleteRules` for their UIDs |
| `alerts.team` | `infra` | `alert_team` label, top-level folder and UID prefix (at most 40 characters in all) |
| `alerts.component` | `MinIO` | Folder under the team folder (`<team>/<component>`) and `service` label |
| `alerts.teamTitle` | team with a capital first letter | `team` and `effect` annotations |
| `alerts.system`, `alerts.region` | `global.alerting.system`, `global.alerting.region` | External alerting labels; no label while empty |
| `alerts.prometheusDatasourceUid` | `prometheus` | Prometheus datasource the rules query |

## Tests

`make test` runs `tests/alerts.sh`, which renders the alerts ConfigMap and checks the rules.
