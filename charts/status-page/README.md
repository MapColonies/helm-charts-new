# status-page

Provisions the MapColonies status page in Grafana: an overview and a team dashboard, all driven by
mclabels (`mapcolonies_io_owner`, `_part_of`, `_component`, `_criticality` on `up`) and the
`blackbox-exporter-<team>` probes. MAPCO-5786.

Nothing in the chart names a team, service or namespace. Teams are the `mapcolonies_io_owner` values
on `up`, the environments and the datasource are values, so a new team, service or site (air-gapped
included) needs no chart change. The dashboards use only core Grafana panels and
relative links.

## Dashboards

`templates/dashboards.yaml` renders `files/dashboards/*.json` into the `<release>-dashboards`
ConfigMap with the `mapcolonies.io/grafana-dashboards: "true"` label. The Grafana sidecar loads it
into the `dashboards.folder` folder (default `Status Page`).

| Value | Default | Description |
| --- | --- | --- |
| `dashboards.enabled` | `true` | Render the dashboards ConfigMap |
| `dashboards.folder` | `Status Page` | Grafana folder |
| `dashboards.namespace` | release namespace | Namespace of the ConfigMap (one the sidecar watches) |
| `dashboards.prometheusDatasourceUid` | `prometheus` | Prometheus datasource UID, required |
| `dashboards.environments` | `[]` | The Environment variable's options: `name`, `namespaces` (its workloads), optional `releases` (a regex on the Helm release, `app.kubernetes.io/instance`, of its workloads in other environments' namespaces) and optional `probeTargets` (a regex on the probe target). Empty = one `All` environment, for a site that runs only production |
| `dashboards.excludeReleases` | `""` | A regex on the Helm release of workloads in no environment (e.g. qa releases in a shared namespace) |
| `dashboards.defaultEnvironment` | first environment | The selected environment by default |

```yaml
dashboards:
  environments:
    - name: prod
      namespaces: [prod, infra-services]
    - name: dev
      namespaces: [infra-dev, raster-dev, 3d-dev, dem-dev, vector-dev]
      probeTargets: '.*-dev([.:/].*)?'
      releases: '.*-dev'        # e.g. opa-dev in infra-services
  excludeReleases: '.*-(qa|int)'  # opa-qa, opa-int in infra-services
  defaultEnvironment: prod
```

| Dashboard | UID | Shows |
| --- | --- | --- |
| MapColonies Status | `status-overview` | The current state only (no time picker; uptime and history are on the team dashboard): one status tile per team (click opens the team dashboard), customer endpoints, service issues, endpoint issues, core infrastructure (TCP probes, a table of TLS certificate days left), firing alerts with their impact (the rule's `impact` label), team, service and target |
| Team Status | `status-team` | The selected team's status, uptime per criticality, uptime by service (every service with its criticality, lowest uptime first), endpoint probes, endpoint issues, service issues, and a row per `partOf` with uptime per component and a status history of the services with downtime |

Both dashboards have an **Environment** variable, one environment at a time. A service belongs to the
environment that lists its namespace, unless its release matches an environment's `releases` (then
that environment) or `excludeReleases` (then none); a service in a namespace no environment lists
isn't shown. A
probe has no namespace: it belongs to the first environment whose `probeTargets` matches its target
(`instance`), else to the last environment without `probeTargets`. TLS certificates follow their
probe; alerts follow their namespace, and alerts without one show in every environment. The core
infrastructure (TCP) probes are shared and always show. The team
dashboard has a **Team** variable listing every `mapcolonies_io_owner` and every team with
`blackbox-exporter-<team>` probes; a team's page is `/d/status-team?var-team=<owner>`. A new owner
gets a tile and a team page as soon as its services carry the label. A team with only probes shows
its probe uptime.

**Status**, as on public status pages (Atlassian Statuspage, GitHub): from what users notice, the
worst of the team's services and endpoints. A failure counts after 2 minutes.

| Status | When | Customers | Internal |
| --- | --- | --- | --- |
| Major outage | a service has no replica up, or an endpoint probe fails | red | orange |
| Partial outage | a service has fewer than half its replicas up | orange | yellow |
| Degraded performance | an endpoint probe passes but takes over 2s | yellow | yellow |
| Operational | otherwise, also with replicas down while the others serve | green | green |

Each status says who is affected: *customers* or *internal* (`mclabels.criticality`; services without
it count as internal, probes without a `criticality` label in the scrape config as customer). The
colour is by impact: red only when customers are hit by a major outage. At the same severity,
customers rank before internal.

**Service issues** lists every service with a replica down now, also when it's still Operational:
its release, status, replicas up, the last time all replicas were up, and the reason from the pod
(kube-state-metrics: a waiting reason such as `CrashLoopBackOff`, a ready pod whose metrics endpoint
doesn't answer, or a pod not ready; "scrape failing" where kube-state-metrics doesn't watch the
namespace). **Endpoint issues** lists the failing or slow probes with their status, HTTP status,
last success and failed share. A team with no
probe and no service that was up in the last 7 days has no usable signal: it gets no status (no
tile on the overview, no value on its page) instead of Operational.

A service is identified by namespace, release (`app.kubernetes.io/instance`, else its name),
part-of, component, name and criticality: the same service in two namespaces, or two releases of one
chart in a namespace (e.g. `opa-dev` and `opa-qa`), are separate deployments, so a healthy one never
hides the other one being down.
The **Services with downtime** status history shows one line per service, release and namespace, only for
the services that weren't fully up at some point of the time range, so a part with dozens of services
stays readable.

**Uptime**: per service (up while any replica is up), averaged over the time range. A service that
disappeared in the last 10 minutes counts as down, in the status as in the uptime (`GONE_WINDOW` in
`dashboard-builders/common.py`). It is gone only when no series with its namespace, name and release is
left, so a rollout that changes its labels (e.g. its criticality) is not an outage. A gap with no
`up` series in the service's namespace (Prometheus down, or the namespace shut down as a whole) is
not counted as downtime. Uptime is green from 99% and red below it.

**Firing alerts**: the Impact column is the alert rule's `impact` label (what stops working and for whom).
Each team adds it to its own rules in site-values; see `infra/prometheus/README.md` there for how to write it.

**Firing alerts**: *Active since* comes from `ALERTS_FOR_STATE`, so it is when the alert's condition
first became true, including its pending (`for:`) period.

A service appears on its team's dashboard as soon as its chart sets the mclabels and
`prometheus.enabled: true`; without `mclabels.criticality` it is shown as `unassigned`.

**Never-working scrape targets are ignored**: a service counts (in status, uptime and the service
history) only if one of its replicas was scraped successfully at least once in the 7 days before the
end of the time range (`EVER_UP_WINDOW` in `dashboard-builders/common.py`). A pod annotated for
scraping without a metrics endpoint therefore doesn't show as a down service, while a service that
crashes keeps counting because it was up before. A service that has been down for more than 7 days,
or a new one that never came up, is not shown until it is scraped successfully.

## Changing the dashboards

The JSON is generated by `dashboard-builders/` with the
[Grafana Foundation SDK](https://grafana.com/docs/grafana/latest/observability-as-code/foundation-sdk/):
panels, variables and links are SDK builders, and the PromQL is built by the helpers in
`common.py`. Edit the builders, then write the JSON again (Python 3.11+):

```sh
python3 -m venv .venv && .venv/bin/pip install -r charts/status-page/dashboard-builders/requirements.txt
.venv/bin/python charts/status-page/dashboard-builders/build.py
```

There is no team list to maintain: teams, namespaces and services all come from the labels.

## Tests

`make test` runs `tests/dashboards.sh` (the ConfigMap and values, every dashboard's UID, datasource
and scoping to its team, and that the JSON is what `build.py` writes, in a virtualenv with the pinned SDK), then evaluates the status
and uptime queries with promtool (`tests/dashboard-queries.sh`).
