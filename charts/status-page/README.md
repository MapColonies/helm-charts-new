# status-page

Provisions the MapColonies status page in Grafana: an overview and one dashboard per team, all
driven by mclabels (`mapcolonies_io_owner`, `_part_of`, `_component`, `_criticality` on `up`) and
the `blackbox-exporter-<team>` probes. MAPCO-5786.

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

| Dashboard | UID | Shows |
| --- | --- | --- |
| MapColonies Status | `status-overview` | One status tile per team (click opens the team dashboard), customer endpoints, failing probes, uptime by team and criticality, core infrastructure (TCP probes, TLS certificates), firing alerts |
| `<Team>` Status | `status-<team>` | The team's status, customer/internal uptime, endpoint probes, failing probes, and a row per `partOf` with uptime per component and a status history per service |

Teams: 3d, automation, common, dem, infra, raster, vector (`TEAMS` in `dashboard-builders/build.py`).

**Status** (4 states): Operational (1), Degraded (0.5: a replica or a service without criticality
is down), Internal Outage (0.25: an `internal` service or probe is down), Customer Outage (0: a
`customer` service or probe is down). A probe target labelled `criticality: "internal"` in the
Prometheus scrape config counts as internal; any other probe counts as customer.

**Uptime**: per service (up while any replica is up), averaged over the time range. A service that
disappeared in the last 10 minutes counts as down; a gap with no `up` series at all (Prometheus or
the cluster down) is not counted as downtime.

A service appears on its team's dashboard as soon as its chart sets the mclabels and
`prometheus.enabled: true`; without `mclabels.criticality` it is shown as `unassigned`.

**Never-working scrape targets are ignored**: a service counts (in status, uptime and the service
history) only if one of its replicas was scraped successfully at least once in the 7 days before the
end of the time range (`EVER_UP_WINDOW` in `dashboard-builders/common.py`). A pod annotated for
scraping without a metrics endpoint therefore doesn't show as a down service, while a service that
crashes keeps counting because it was up before. A service that has been down for more than 7 days,
or a new one that never came up, is not shown until it is scraped successfully.

## Changing the dashboards

The JSON is generated; edit the builders, then write the JSON again:

```sh
python3 charts/status-page/dashboard-builders/build.py
```

A new team: add it to `TEAMS` in `build.py`. The overview shows a tile for every owner on its own,
but the tile links to `status-<team>`, which exists only for teams in `TEAMS`.

## Tests

`make test` runs `tests/dashboards.sh` (the ConfigMap and values, every dashboard's UID, datasource
and scoping to its team, and that the JSON is what `build.py` writes), then evaluates the status
and uptime queries with promtool (`tests/dashboard-queries.sh`).
