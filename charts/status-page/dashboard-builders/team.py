"""The team status dashboard: one dashboard for every team, picked with the `team` variable.

The teams are the mclabels owners found on `up`, so a new team appears without a chart change."""
from common import (CRIT, COMP, DS, EVER_UP_WINDOW, GONE_WINDOW, OVERVIEW_LINK, OWN, PART,
                    STATUS_MAPPINGS, STATUS_THRESHOLDS, SVC, TEAM_UID, UPDOWN_MAPPINGS,
                    UPTIME_THRESHOLDS, dashboard, namespace_var, row, stat, target, valid)
from common import svc_up as common_svc_up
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
Probes without a `criticality` label count as customer."""


TEAM = "${team}"
PROBE_JOBS = f"blackbox-exporter-{TEAM}(-.*)?"


def team_dashboard():
    scope = f'{OWN}="{TEAM}", namespace=~"$Namespace"'
    probe_job = f'job=~"{PROBE_JOBS}"'
    probe = f"probe_success{{{probe_job}}}"
    probe_by_crit = {"customer": f'probe_success{{{probe_job}, criticality!="internal"}}',
                     "internal": f'probe_success{{{probe_job}, criticality="internal"}}'}

    def sel(extra=""):
        return "up{" + scope + (", " + extra if extra else "") + "}"

    # namespace is part of a service's identity: the same service in two selected namespaces is two
    # deployments, so a healthy one doesn't hide the other one being down
    by = f"namespace, {CRIT}, {PART}, {COMP}, {SVC}"

    def svc_up(extra=""):
        """Per-service up, with services that disappeared in the last GONE_WINDOW counted as 0."""
        return common_svc_up(sel(extra), by)

    def uptime(by, extra=""):
        # subquery step = $__interval (panel interval 1m, maxDataPoints 1440): 1m at 24h, ~30m at 30d
        return f"avg by ({by}) (avg_over_time({svc_up(extra)}[$__range:$__interval])) * 100"

    def crit_min(crit):
        # a criticality is down when one of its services (up, or gone in the last GONE_WINDOW) or one
        # of its probes is down
        return f'(min({svc_up(f"{CRIT}={chr(34)}{crit}{chr(34)}")} or {probe_by_crit[crit]}) or vector(1))'

    # Degraded: a replica down (replica-level up), or any service down or gone
    degraded = f"(min({valid(sel(), sel(), by)} or {svc_up()}) or vector(1))"
    # Only a team with at least one usable service (up in EVER_UP_WINDOW) or probe gets a status:
    # targets that never worked are left out, so without this a team with no signal would read
    # Operational
    usable = f"(count({svc_up()}) > 0 or count({probe}) > 0)"
    status = (f"(vector(scalar{crit_min('customer')} * (0.25 + 0.25 * scalar{crit_min('internal')}"
              f" * (1 + 2 * scalar{degraded}))) and on () {usable})")

    endpoints = stat(
        8, "Endpoints (blackbox probes)", {"h": 5, "w": 24, "x": 0, "y": 8},
        [target(f'label_replace(label_replace({probe}, "url", "$1", "instance", "https?://([^?]+).*"), '
                '"criticality", "customer", "criticality", "")', "{{url}} ({{criticality}})")],
        mappings=UPDOWN_MAPPINGS,
        desc=f"URLs probed by blackbox-exporter-{TEAM}. Down on a customer probe = Customer Outage, "
             "on an internal probe = Internal Outage. Probes without a criticality label count as customer.")
    endpoints["options"]["text"] = {"titleSize": 11, "valueSize": 26}

    uptime_panel = stat(3, "Uptime", {"h": 7, "w": 10, "x": 7, "y": 1},
                        [target(uptime(CRIT), "{{" + CRIT + "}}")], unit="percent",
                        thresholds=UPTIME_THRESHOLDS,
                        desc="Customer-facing and internal uptime % over the dashboard time range.")
    by_component = stat(6, "Uptime by component", {"h": 8, "w": 8, "x": 0, "y": 20},
                        [target(uptime(f"{COMP}, {CRIT}", f'{PART}=~"$part_of"'),
                                "{{" + COMP + "}} ({{" + CRIT + "}})")],
                        unit="percent", thresholds=UPTIME_THRESHOLDS)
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
            "targets": [target(f"avg by ({SVC}) ("
                               + valid("avg_over_time(" + sel(f'{PART}=~"$part_of"') + "[$__interval])",
                                       sel(f'{PART}=~"$part_of"'), by)
                               + ")", "{{" + SVC + "}}", instant=False)],
            "fieldConfig": {"defaults": {
                "unit": "percentunit", "min": 0, "max": 1, "color": {"mode": "thresholds"},
                "thresholds": {"mode": "absolute", "steps": [{"color": "red", "value": None},
                                                              {"color": "orange", "value": 0.01},
                                                              {"color": "green", "value": 1}]},
                "custom": {"fillOpacity": 80, "lineWidth": 0}}, "overrides": []},
            "options": {"showValue": "never", "rowHeight": 0.9, "legend": {"showLegend": False},
                        "tooltip": {"mode": "multi", "sort": "none"}},
            "description": "Share of replicas up per service. Orange = some replicas down.",
        },
    ]

    def qvar(var, query, label):
        return {"name": var, "label": label, "type": "query", "datasource": DS,
                "query": {"query": query, "refId": f"{var}-q", "qryType": 1}, "definition": query,
                "refresh": 2, "sort": 1, "multi": True, "includeAll": True, "allValue": ".*",
                "current": {"text": ["All"], "value": ["$__all"]}, "options": []}

    team_query = f'label_values(up{{{OWN}!=""}}, {OWN})'
    team_var = {"name": "team", "label": "Team", "type": "query", "datasource": DS,
                "query": {"query": team_query, "refId": "team-q", "qryType": 1},
                "definition": team_query, "refresh": 2, "sort": 1, "multi": False,
                "includeAll": False, "current": {}, "options": []}
    templating = [
        team_var,
        namespace_var(f'label_values(up{{{OWN}="{TEAM}"}}, namespace)'),
        qvar("part_of", f"label_values({sel()}, {PART})", "Part of"),
    ]
    return dashboard(
        TEAM_UID, "Team Status",
        "Status of one team's services and endpoints (pick the team at the top), from mclabels "
        "(owner) and the blackbox-exporter-<team> probes. MAPCO-5786.",
        ["status-page", "mclabels"], panels, templating, [OVERVIEW_LINK])
