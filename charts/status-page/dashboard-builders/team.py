"""The team status dashboard: one dashboard for every team, picked with the `team` variable.

The teams are the mclabels owners found on `up`, so a new team appears without a chart change."""
from common import (CRIT, COMP, DS, EVER_UP_WINDOW, GONE_WINDOW, OVERVIEW_LINK, OWN, PART,
                    STATUS_MAPPINGS, STATUS_THRESHOLDS, SVC, TCP_JOB, TEAM_UID, UPDOWN_MAPPINGS,
                    UPTIME_THRESHOLDS, dashboard, namespace_var, probe_team, probes, query_var, row,
                    stat, svc_up, target, team_status, valid)
from failing_probes import failing_probes_panel

LEGEND = """#### Status
- 🟢 **Operational** – all services and replicas up
- 🟠 **Degraded** – a replica, or a service without criticality, is down
- **No data** – the team has no probe and no service that was up in the last """ + EVER_UP_WINDOW + """
- 🔴 **Internal Outage** – an `internal` service or probe is down
- 🔴 **Customer Outage** – a `customer` service or probe is down

#### Criticality (`mclabels.criticality`)
- `customer` – external users notice within minutes if it is down
- `internal` – blocks our teams/pipelines, customers not directly affected

#### Uptime %
Per service (any replica up = up), averaged over the selected time range, split by `criticality`.
**unassigned** = services whose chart does not set `mclabels.criticality` yet.
Only services with `prometheus.enabled: true` appear, and only if one of their replicas was scraped
successfully in the last """ + EVER_UP_WINDOW + """ (a scrape target that never worked is not counted as down).
A service that disappears (pods deleted or not ready) counts as down for """ + GONE_WINDOW + """, in the status and the uptime.
A team with only probes shows its probe uptime instead.
Probes without a `criticality` label count as customer; probes with a `namespace` label follow the Namespace filter."""


TEAM = "${team}"
PROBE_JOBS = f"blackbox-exporter-{TEAM}(-.*)?"


def team_dashboard():
    scope = f'{OWN}="{TEAM}", namespace=~"$Namespace"'

    def sel(extra=""):
        return "up{" + scope + (", " + extra if extra else "") + "}"

    # namespace is part of a service's identity: the same service in two selected namespaces is two
    # deployments, so a healthy one doesn't hide the other one being down
    by = f"namespace, {CRIT}, {PART}, {COMP}, {SVC}"

    def svc(crit=None, extra=""):
        """Per-service up of a criticality (None = all), see common.svc_up."""
        parts = [p for p in (extra, crit and f'{CRIT}="{crit}"') if p]
        return svc_up(sel(", ".join(parts)), by, present=sel(extra))

    def probe(crit=None):
        return probes(PROBE_JOBS, crit)

    def uptime(group, extra=""):
        # subquery step = $__interval (panel interval 1m, maxDataPoints 1440): 1m at 24h, ~30m at 30d
        return f"avg by ({group}) (avg_over_time({svc(extra=extra)}[$__range:$__interval])) * 100"

    # a team with no service (only probes): its probe uptime, labelled "<criticality> (probes)"
    probe_uptime = (f'avg by ({CRIT}) (label_replace(label_replace(avg_over_time({probe()}[$__range]) * 100, '
                    f'"criticality", "customer", "criticality", ""), "{CRIT}", "$1 (probes)", "criticality", "(.+)"))')
    status = team_status("", svc, probe, valid(sel(), sel(), by))
    no_services = [{"type": "special", "options": {"match": "null", "result": {
        "text": "No services", "color": "transparent", "index": 0}}}]

    endpoints = stat(
        8, "Endpoints (blackbox probes)", {"h": 5, "w": 24, "x": 0, "y": 8},
        [target(f'label_replace(label_replace({probe()}, "url", "$1", "instance", "https?://([^?]+).*"), '
                '"criticality", "customer", "criticality", "")', "{{url}} ({{criticality}})")],
        mappings=UPDOWN_MAPPINGS,
        desc=f"URLs probed by blackbox-exporter-{TEAM}. Down on a customer probe = Customer Outage, "
             "on an internal probe = Internal Outage. Probes without a criticality label count as customer.")
    endpoints["options"]["text"] = {"titleSize": 11, "valueSize": 26}

    uptime_panel = stat(3, "Uptime", {"h": 7, "w": 10, "x": 7, "y": 1},
                        [target(f"({uptime(CRIT)}) or on () {probe_uptime}", "{{" + CRIT + "}}")],
                        unit="percent", thresholds=UPTIME_THRESHOLDS, mappings=no_services,
                        desc="Customer-facing and internal uptime % over the dashboard time range "
                             "(probe uptime for a team with no services).")
    by_component = stat(6, "Uptime by component", {"h": 8, "w": 8, "x": 0, "y": 20},
                        [target(uptime(f"{COMP}, {CRIT}", f'{PART}=~"$part_of"'),
                                "{{" + COMP + "}} ({{" + CRIT + "}})")],
                        unit="percent", thresholds=UPTIME_THRESHOLDS, mappings=no_services)
    for p in (uptime_panel, by_component):
        p["interval"], p["maxDataPoints"] = "1m", 1440

    panels = [
        row(1, "Overview", 0),
        stat(2, "Status", {"h": 7, "w": 7, "x": 0, "y": 1}, [target(status)],
             mappings=STATUS_MAPPINGS, thresholds=STATUS_THRESHOLDS, text_mode="value",
             desc="Current state. Customer > Internal > Degraded > Operational."),
        uptime_panel,
        {"id": 4, "type": "text", "title": "Status Legend", "gridPos": {"h": 7, "w": 7, "x": 17, "y": 1},
         "options": {"mode": "markdown", "content": LEGEND}},
        endpoints,
        failing_probes_panel(9, {"h": 6, "w": 24, "x": 0, "y": 13}, PROBE_JOBS),
        row(5, "$part_of", 19, repeat="part_of"),
        by_component,
        {
            "id": 7, "type": "status-history", "title": "Services", "datasource": DS,
            "gridPos": {"h": 8, "w": 16, "x": 8, "y": 20}, "interval": "1m", "maxDataPoints": 120,
            "targets": [target(f"avg by (namespace, {SVC}) ("
                               + valid("avg_over_time(" + sel(f'{PART}=~"$part_of"') + "[$__interval])",
                                       sel(f'{PART}=~"$part_of"'), by)
                               + ")", "{{" + SVC + "}} ({{namespace}})", instant=False)],
            "fieldConfig": {"defaults": {
                "unit": "percentunit", "min": 0, "max": 1, "color": {"mode": "thresholds"},
                "noValue": "No services",
                "thresholds": {"mode": "absolute", "steps": [{"color": "red", "value": None},
                                                              {"color": "orange", "value": 0.01},
                                                              {"color": "green", "value": 1}]},
                "custom": {"fillOpacity": 80, "lineWidth": 0}}, "overrides": []},
            "options": {"showValue": "never", "rowHeight": 0.9, "legend": {"showLegend": False},
                        "tooltip": {"mode": "multi", "sort": "none"}},
            "description": "Share of replicas up per service. Orange = some replicas down.",
        },
    ]

    # teams: the owners on `up` and the probe-only teams (from the probe job)
    probe_teams = probe_team(f'probe_success{{job=~"blackbox-exporter-.*", job!="{TCP_JOB}"}}', OWN)
    team_query = f'query_result(group by ({OWN}) (up{{{OWN}!=""}}) or group by ({OWN}) ({probe_teams}))'
    templating = [
        query_var("team", "Team", team_query, current={}, qry_type=3, multi=False,
                  regex=f'/{OWN}="([^"]+)"/'),
        namespace_var(f'label_values(up{{{OWN}="{TEAM}"}}, namespace)'),
        query_var("part_of", "Part of", f"label_values({sel()}, {PART})"),
    ]
    return dashboard(
        TEAM_UID, "Team Status",
        "Status of one team's services and endpoints (pick the team at the top), from mclabels "
        "(owner) and the blackbox-exporter-<team> probes. MAPCO-5786.",
        ["status-page", "mclabels"], panels, templating, [OVERVIEW_LINK])
