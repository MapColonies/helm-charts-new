# status-page

Provisions the MapColonies status page in Grafana: an overview and a team dashboard, all driven by
mclabels (`mapcolonies_io_owner`, `_part_of`, `_component`, `_criticality` on `up`) and the
`blackbox-exporter-<team>` probes. MAPCO-5786.

Nothing in the chart names a team, service or namespace. Teams are the `mapcolonies_io_owner` values
on `up`, namespaces are read from `up` too, and the datasource is a value, so a new team, service or
site (air-gapped included) needs no chart change. The dashboards use only core Grafana panels and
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
| `dashboards.defaultNamespaces` | `[]` | Namespaces the status and uptime cover by default (the Namespace variable's default). Empty = all, for a site that runs only production. On a cluster that also runs dev, list the production namespaces |

| Dashboard | UID | Shows |
| --- | --- | --- |
| MapColonies Status | `status-overview` | One status tile per team (click opens the team dashboard), customer endpoints, failing probes, uptime by team and criticality, core infrastructure (TCP probes, a table of TLS certificate days left), firing alerts |
| Team Status | `status-team` | The selected team's status, customer/internal uptime, endpoint probes, failing probes, and a row per `partOf` with uptime per component and a status history of the services with downtime |

Both dashboards have a **Namespace** variable (default: `dashboards.defaultNamespaces`). The team
dashboard has a **Team** variable listing every `mapcolonies_io_owner` and every team with
`blackbox-exporter-<team>` probes; a team's page is `/d/status-team?var-team=<owner>`. A new owner
gets a tile and a team page as soon as its services carry the label. A team with only probes shows
its probe uptime.

**Status** (4 states): Operational (1, green), Degraded (0.5, orange: a replica or a service without
criticality is down), Internal Outage (0.25, purple: an `internal` service or probe is down), Customer
Outage (0, red: a `customer` service or probe is down). A probe target labelled `criticality: "internal"` in the
Prometheus scrape config counts as internal; any other probe counts as customer. A probe target with
a `namespace` label follows the Namespace variable; probes without one always count, so label the
probe targets of a dev environment that shares a Prometheus with production. A team with no
probe and no service that was up in the last 7 days has no usable signal: it gets no status (no
tile on the overview, no value on its page) instead of Operational.

A service is identified by namespace, part-of, component, name and criticality: the same service in
two selected namespaces is two deployments, so a healthy one never hides the other one being down.
The **Services with downtime** status history shows one line per service and namespace, only for
the services that weren't fully up at some point of the time range, so a part with dozens of services
stays readable.

**Uptime**: per service (up while any replica is up), averaged over the time range. A service that
disappeared in the last 10 minutes counts as down, in the status as in the uptime (`GONE_WINDOW` in
`dashboard-builders/common.py`). It is gone only when no series with its namespace and name is
left, so a rollout that changes its labels (e.g. its criticality) is not an outage. A gap with no
`up` series in the service's namespace (Prometheus down, or the namespace shut down as a whole) is
not counted as downtime.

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
