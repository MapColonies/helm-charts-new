# kube-state-metrics

Wraps the upstream [kube-state-metrics](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-state-metrics)
chart (7.2.2) and provisions its Grafana dashboard. Values for the upstream chart go under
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

## Tests

`make test` renders the chart without its dependency and checks the ConfigMap and the dashboard
(`tests/dashboards.sh`), then evaluates the main queries with promtool (`tests/dashboard-queries.sh`).
