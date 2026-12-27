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

## Tests

`make test` builds the upstream dependency in a temporary copy of the chart and checks that the
defaults reach the rendered Deployment (`tests/render.sh`).
