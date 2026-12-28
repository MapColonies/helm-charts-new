# kube-state-metrics

Wraps the upstream [kube-state-metrics](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-state-metrics)
chart (7.2.2) and provisions its Grafana dashboard and alert rules. Values for the upstream chart go under
`kube-state-metrics:`; keep `fullnameOverride` there so resource names don't change.

## Dashboards

`templates/dashboards.yaml` renders `files/dashboards/*.json` into the `<release>-dashboards`
ConfigMap with the `mapcolonies.io/grafana-dashboards: "true"` label. The Grafana sidecar loads it
into the `dashboards.folder` folder (default `infra/kube-state-metrics`).

| Value | Default | Description |
| --- | --- | --- |
| `dashboards.enabled` | `true` | Render the dashboards ConfigMap |
| `dashboards.folder` | `infra/kube-state-metrics` | Grafana folder |
| `dashboards.namespace` | release namespace | Namespace of the ConfigMap |
| `dashboards.prometheusDatasourceUid` | `prometheus` | Prometheus datasource UID, required |

**Kube State Metrics** (UID `garysdevil-kube-state-metrics-v2-test`) shows one exporter at a
time (**Exporter namespace**): each exporter reports only the namespaces and kinds it collects.
Dev and prod Prometheus both scrape both exporters. The picker opens on `infra-services`, the prod
exporter (the dev one has no nodes or quotas); on sites without it, Grafana picks the first exporter.
Through the Prometheus Service scrape, `namespace` is the exporter's namespace and
`exported_namespace` the object's; every query filters on both.

## Alerts

`templates/alerts.yaml` renders `files/alerts/*.yaml` into the `<release>-alerts` ConfigMap with the
`mapcolonies.io/grafana-alerts: "true"` label, for Grafana's alerts sidecar. It's off by default.
The rules are Grafana copies of the three Prometheus `KubeStateMetricsProd` rules (MAPCO-10866
parallel run): same expression, `for` and texts. They share the alert name, so each UID ends in its
target:

| UID | Fires when | `for` |
| --- | --- | --- |
| `infra-KubeStateMetricsProd-restarts` | a prod or integration container restarted more than 3 times in 30 minutes | 1m |
| `infra-KubeStateMetricsProd-jobs` | a prod or integration Job has failed pods | 1m |
| `infra-KubeStateMetricsProd-pvc` | a prod or integration PVC isn't `Bound` | 24h |

The rules select `exported_namespace`, so they match only through the Prometheus Service scrape
and only where the exporter watches `prod` and `integration`.

Grafana keeps a provisioned rule after its file is gone. So with `alerts.enabled: false` the
ConfigMap holds only `deleteRules` for the rules' UIDs, under the same keys:

- **Turning the alerts off:** set `alerts.enabled: false` and deploy. Removing the ConfigMap alone
  (or uninstalling the release) leaves the rules firing in Grafana; deploy with `false` first.
- **Changing `alerts.team`:** it changes the UIDs and the folder, and the old rules stay. Deploy
  with `alerts.enabled: false` and the old team first, then change the team and turn the alerts on.

| Value | Default | Description |
| --- | --- | --- |
| `alerts.enabled` | `false` | Render the rules; `false` renders `deleteRules` for their UIDs |
| `alerts.team` | `infra` | `alert_team` label, top-level folder and UID prefix (`<team>-<AlertName>-<target>`, at most 40 characters) |
| `alerts.component` | `kube-state-metrics` | Folder under the team folder (`<team>/<component>`) and `service` label |
| `alerts.teamTitle` | team with a capital first letter | `team` and `effect` annotations |
| `alerts.system`, `alerts.region` | `global.alerting.system`, `global.alerting.region` | External alerting labels; no label while empty |
| `alerts.prometheusDatasourceUid` | `prometheus` | Prometheus datasource the rules query |

## Tests

`make test` renders the chart without its dependency and checks the alerts ConfigMap
(`tests/alerts.sh`, needs python3 with PyYAML), the dashboards ConfigMap and the dashboard
(`tests/dashboards.sh`), then evaluates the main dashboard queries with promtool
(`tests/dashboard-queries.sh`).
