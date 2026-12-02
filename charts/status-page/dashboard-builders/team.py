"""One status dashboard per team (mclabels owner)."""
from common import (CRIT, COMP, DS, EVER_UP_WINDOW, OVERVIEW_LINK, PART, STATUS_MAPPINGS,
                    STATUS_THRESHOLDS, SVC, TEAM_TAG, TEAMS_LINK, UPDOWN_MAPPINGS, UPTIME_THRESHOLDS,
                    dashboard, row, stat, target, team_name, team_uid, valid)
from failing_probes import failing_probes_panel

LEGEND = """#### Status
- 🟢 **Operational** – all services and replicas up
- 🟠 **Degraded** – a replica, or a service without criticality, is down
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
Probes without a `criticality` label count as customer."""


def team_dashboard(team):
    name = team_name(team)
    scope = f'mapcolonies_io_owner="{team}", namespace=~"$Namespace"'
    probe_job = f'job=~"blackbox-exporter-{team}(-.*)?"'
    probe = f"probe_success{{{probe_job}}}"
    probe_by_crit = {"customer": f'probe_success{{{probe_job}, criticality!="internal"}}',
                     "internal": f'probe_success{{{probe_job}, criticality="internal"}}'}

    def sel(extra=""):
        return "up{" + scope + (", " + extra if extra else "") + "}"

    by = f"{CRIT}, {PART}, {COMP}, {SVC}"

    def svc_up(extra=""):
        """Per-service up (1 if any replica is up). A service that disappeared within the last 10m
        (pod deleted / not ready / crashloop) counts as 0 instead of vanishing. The fallback only
        applies while Prometheus has data (count(up) > 0), so a monitoring outage is a gap.
        Services never up in the last EVER_UP_WINDOW are left out (see common.ever_up)."""
        return (f"(max by ({by}) ({valid(sel(extra), sel(extra), by)}) or on ({by}) "
                f"((0 * group by ({by}) ({valid('last_over_time(' + sel(extra) + '[10m])', sel(extra), by)}))"
                f" and on () (count(up) > 0)))")

    def uptime(by, extra=""):
        # subquery step = $__interval (panel interval 1m, maxDataPoints 1440): 1m at 24h, ~30m at 30d
        return f"avg by ({by}) (avg_over_time({svc_up(extra)}[$__range:$__interval])) * 100"

    def crit_min(crit):
        # a criticality is down when one of its services (up) or one of its probes is down
        ups = f'up{{{scope}, {CRIT}="{crit}"}}'
        return f'(min(max by ({by}) ({valid(ups, ups, by)}) or {probe_by_crit[crit]}) or vector(1))'

    status = (f"(vector(scalar{crit_min('customer')} * (0.25 + 0.25 * scalar{crit_min('internal')}"
              f" * (1 + 2 * scalar(min({valid(sel(), sel(), by)}) or vector(1)))))"
              f" and on () (count({sel()}) > 0))")

    endpoints = stat(
        8, "Endpoints (blackbox probes)", {"h": 5, "w": 24, "x": 0, "y": 8},
        [target(f'label_replace(label_replace({probe}, "url", "$1", "instance", "https?://([^?]+).*"), '
                '"criticality", "customer", "criticality", "")', "{{url}} ({{criticality}})")],
        mappings=UPDOWN_MAPPINGS,
        desc=f"URLs probed by blackbox-exporter-{team}. Down on a customer probe = Customer Outage, "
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
        failing_probes_panel(9, {"h": 6, "w": 24, "x": 0, "y": 13}, f"blackbox-exporter-{team}(-.*)?"),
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

    templating = [
        qvar("Namespace", f'label_values(up{{mapcolonies_io_owner="{team}"}}, namespace)', "Namespace"),
        qvar("part_of", f"label_values({sel()}, {PART})", "Part of"),
    ]
    return dashboard(
        team_uid(team), f"{name} Status",
        f"Status of the {name} team's services and endpoints, from mclabels (owner={team}) and "
        f"blackbox-exporter-{team} probes. MAPCO-5786.",
        ["status-page", "mclabels", TEAM_TAG], panels, templating, [OVERVIEW_LINK, TEAMS_LINK])
