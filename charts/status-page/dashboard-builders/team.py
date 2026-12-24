"""The team status dashboard: one dashboard for every team, picked with the `team` variable.

The teams are the mclabels owners found on `up`, so a new team appears without a chart change."""
from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import dashboard as gd
from grafana_foundation_sdk.builders import statushistory as gh
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.builders import text as gx
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm
from grafana_foundation_sdk.models import text as tm

from common import (CRIT, COMP, DS, ENV_NS, EVER_UP_WINDOW, INST, GONE_WINDOW, OVERVIEW_LINK, OWN, PART, SETTLE,
                    SLOW_PROBE_SECONDS, STATUS_MAPPINGS, STATUS_THRESHOLDS, SVC, TEAM_UID, UPDOWN_MAPPINGS,
                    UPTIME_THRESHOLDS, by_audience, dashboard, environment_var, in_env, null_mapping,
                    probe_selector, probe_severity, probe_team, probes, query, query_var, row, stat_panel,
                    counted, prop, raw, svc_env, svc_status, svc_uptime, svc_uptime_per_service, team_status,
                    thresholds, transform, value_mappings)
from failing_probes import failing_probes_panel
from issues import service_issues_panel

LEGEND = """#### Status (as users notice it; the worst of the team's services and endpoints)
- **Major outage** – a service has no replica up, or an endpoint probe fails (🔴 customers, 🟠 internal)
- **Partial outage** – a service has fewer than half its replicas up (🟠 customers, 🟡 internal)
- 🟡 **Degraded performance** – an endpoint answers slower than """ + str(SLOW_PROBE_SECONDS) + """s
- 🟢 **Operational** – replicas may be down while the others serve (see Service issues)
- · *customers* / · *internal* – who is affected (criticality; unassigned counts as internal); red means customers are hit
- **No data** – the team has no probe and no service that was up in the last """ + EVER_UP_WINDOW + """

A failure counts after """ + SETTLE + """.

#### Criticality (`mclabels.criticality`)
- `customer` – external users notice within minutes if it is down
- `internal` – blocks our teams/pipelines, customers not directly affected

#### Uptime (selected time range)
**Uptime**: the average of the team's services per criticality (**No criticality set** = the chart does not
set `mclabels.criticality` yet). **Uptime by service**: every service with its criticality and uptime,
lowest first. A service is up while any of its replicas is up.
Only services with `prometheus.enabled: true` appear, and only if one of their replicas was scraped
successfully in the last """ + EVER_UP_WINDOW + """ (a scrape target that never worked is not counted as down).
A service that disappears (pods deleted or not ready) counts as down for """ + GONE_WINDOW + """, in the status and the uptime.
A team with only probes shows its probe uptime instead (per URL in Uptime by service).
Probes without a `criticality` label count as customer.

#### Environment
Services belong to an environment by namespace (or by release, where the site sets release patterns),
probes by their target. A service is one release (`app.kubernetes.io/instance`) of an app in a namespace."""


TEAM = "${team}"
PROBE_JOBS = f"blackbox-exporter-{TEAM}(-.*)?"


def team_dashboard():
    scope = f'{OWN}="{TEAM}", {ENV_NS}'

    def sel(extra=""):
        return "up{" + scope + (", " + extra if extra else "") + "}"

    # namespace and release are part of a service's identity: the same service in two namespaces, or
    # two releases of it, are two deployments, so a healthy one doesn't hide the other one being down
    by = f"namespace, {CRIT}, {PART}, {COMP}, {SVC}, {INST}"

    def uptime(group, extra=""):
        """Uptime % per group, see common.svc_uptime."""
        return svc_uptime(sel(extra), by, group, present=sel())

    # a team with no service (only probes): its probe uptime, labelled "<criticality> (probes)"
    probe_avg = in_env(f"avg_over_time({probe_selector(PROBE_JOBS)}[$__range])")
    probe_uptime = (f'avg by ({CRIT}) (label_replace(label_replace({probe_avg} * 100, '
                    f'"criticality", "customer", "criticality", ""), "{CRIT}", "$1 (probes)", "criticality", "(.+)"))')
    status = team_status("", svc_status(sel(), by),
                         by_audience(probe_severity(PROBE_JOBS), "criticality"))
    no_services = [null_mapping("No services")]

    def uptime_stat(pid, title, grid_pos, expr, legend):
        # interval 1m, maxDataPoints 1440: the uptime subquery steps (see uptime)
        return (stat_panel(pid, title, grid_pos, query(expr, legend)).interval("1m").max_data_points(1440)
                .unit("percent").decimals(2).thresholds(UPTIME_THRESHOLDS).mappings(no_services))

    # per service: the share of its replicas up at each step
    services = sel(f'{PART}=~"$part_of"')
    per_service = f"avg by ({by}) ({raw(f'avg_over_time({services}[$__interval])')})"
    replicas_up = f"avg by (namespace, {SVC}, {INST}) ({counted(per_service, services, by)})"
    # only the services that weren't fully up at some point of the time range (@ end(): the same
    # services at every step), so a part with dozens of services stays readable
    with_downtime = (f"{replicas_up} and on (namespace, {SVC}, {INST}) "
                     f"(min_over_time({replicas_up}[$__range:$__interval] @ end()) < 1)")

    # readable names for the criticality values
    group_names = {"customer": "Customer-facing", "internal": "Internal", "unassigned": "No criticality set",
                   "customer (probes)": "Customer-facing (probes)", "internal (probes)": "Internal (probes)",
                   "customer (probe)": "Customer-facing (probe)", "internal (probe)": "Internal (probe)"}

    def readable(panel):
        """Show the criticality values of a panel's series by their readable names."""
        for value, name in group_names.items():
            panel = panel.override_by_name(value, [prop("displayName", name)])
        return panel

    # Uptime by service: every service with its criticality and uptime, lowest first (a team with no
    # services: one row per probed URL)
    per_service = f"{svc_uptime_per_service(sel(), by, present=sel())} * 100"
    per_probe = (f'label_replace(label_replace(label_replace({probe_avg} * 100, "criticality", "customer", '
                 f'"criticality", ""), "{CRIT}", "$1 (probe)", "criticality", "(.+)"), '
                 f'"{SVC}", "$1", "instance", "https?://([^?]+).*")')
    uptime_cells = [prop("unit", "percent"), prop("decimals", 2), prop("thresholds", UPTIME_THRESHOLDS.build()),
                    prop("custom.cellOptions", cm.TableColoredBackgroundCellOptions(
                        mode=cm.TableCellBackgroundDisplayMode.BASIC)),
                    prop("custom.align", "center"), prop("custom.width", 120)]
    columns = {SVC: "Service", INST: "Release", "namespace": "Namespace", PART: "Part of", CRIT: "Criticality",
               "Value": "Uptime"}

    def uptime_by_service(pid, grid_pos):
        # interval 1m, maxDataPoints 1440: the uptime subquery steps (see svc_uptime)
        return (gt.Panel().id(pid).title("Uptime by service").datasource(DS).grid_pos(dm.GridPos(**grid_pos))
                .interval("1m").max_data_points(1440)
                .with_target(query(f"({per_service}) or on () {per_probe}", table=True))
                .transformations([
                    transform("filterFieldsByName", {"include": {"names": list(columns)}}),
                    transform("organize", {"indexByName": {c: i for i, c in enumerate(columns)},
                                           "renameByName": columns}),
                    transform("sortBy", {"sort": [{"field": "Uptime", "desc": False}]})])
                .no_value("No services")
                .override_by_name("Criticality", [prop("mappings", value_mappings(
                    {k: (v, None) for k, v in group_names.items()})), prop("custom.width", 190)])
                .override_by_name("Uptime", uptime_cells)
                .description("Every service of the team with its criticality and its uptime over the dashboard "
                             "time range, lowest first (click a column header to sort). A service is up while "
                             "any of its replicas is up. A team with no services lists its probed URLs.")
                .show_header(True).cell_height(cm.TableCellHeight.SM))

    panels = [
        row(1, "Overview", 0),
        stat_panel(2, "Status", {"h": 7, "w": 7, "x": 0, "y": 1}, query(status))
        .mappings(STATUS_MAPPINGS).thresholds(STATUS_THRESHOLDS).text_mode(cm.BigValueTextMode.VALUE)
        .description("Current state. Customer > Internal > Degraded > Operational."),
        readable(uptime_stat(3, "Uptime", {"h": 7, "w": 10, "x": 7, "y": 1},
                    f"({uptime(CRIT)}) or on () {probe_uptime}", "{{" + CRIT + "}}")
        .description("Average uptime of the team's services per criticality over the dashboard time range "
                     "(probe uptime for a team with no services). Every service is in Uptime by service below.")),
        gx.Panel().id(4).title("Status Legend").grid_pos(dm.GridPos(h=7, w=7, x=17, y=1))
        .mode(tm.TextMode.MARKDOWN).content(LEGEND),
        uptime_by_service(11, {"h": 10, "w": 24, "x": 0, "y": 8}),
        stat_panel(8, "Endpoints (blackbox probes)", {"h": 5, "w": 24, "x": 0, "y": 18},
                   query(f'label_replace(label_replace({probes(PROBE_JOBS)}, "url", "$1", "instance", "https?://([^?]+).*"), '
                         '"criticality", "customer", "criticality", "")', "{{url}} ({{criticality}})"))
        .mappings(UPDOWN_MAPPINGS).text(gc.VizTextDisplayOptions().title_size(11).value_size(26))
        .description(f"URLs probed by blackbox-exporter-{TEAM}. Down on a customer probe = Customer Outage, "
                     "on an internal probe = Internal Outage. Probes without a criticality label count as customer."),
        service_issues_panel(10, {"h": 7, "w": 24, "x": 0, "y": 29}, sel(), by),
        failing_probes_panel(9, {"h": 6, "w": 24, "x": 0, "y": 23}, PROBE_JOBS),
        row(5, "$part_of", 36, repeat="part_of"),
        uptime_stat(6, "Uptime by component", {"h": 8, "w": 8, "x": 0, "y": 37},
                    uptime(f"{COMP}, {CRIT}", f'{PART}=~"$part_of"'), "{{" + COMP + "}} ({{" + CRIT + "}})"),
        gh.Panel().id(7).title("Services with downtime").datasource(DS)
        .grid_pos(dm.GridPos(h=8, w=16, x=8, y=37)).interval("1m").max_data_points(120)
        .with_target(query(with_downtime, "{{" + SVC + "}} ({{" + INST + "}}, {{namespace}})", instant=False))
        .unit("percentunit").min(0).max(1).color_scheme(gd.FieldColor().mode(dm.FieldColorModeId.THRESHOLDS))
        .no_value("No services with downtime")
        .thresholds(thresholds("red", (0.01, "orange"), (1, "green")))
        .fill_opacity(80).line_width(0).show_value(cm.VisibilityMode.NEVER).row_height(0.9)
        .legend(gc.VizLegendOptions().show_legend(False))
        .tooltip(gc.VizTooltipOptions().mode(cm.TooltipDisplayMode.MULTI).sort(cm.SortOrder.NONE))
        .description("Share of replicas up per service, for the services that weren't fully up at some "
                     "point of the time range. Orange = some replicas down."),
    ]

    # teams: the owners on `up` and the probe-only teams (from the probe job)
    probe_teams = probe_team(probes("blackbox-exporter-.*"), OWN)
    owners = svc_env(f'up{{{OWN}!="", {ENV_NS}}}')
    team_query = f"query_result(group by ({OWN}) ({owners}) or group by ({OWN}) ({probe_teams}))"
    variables = [
        environment_var(),
        query_var("team", "Team", team_query, multi=False, regex=f'/{OWN}="([^"]+)"/'),
        query_var("part_of", "Part of", f"query_result(group by ({PART}) ({svc_env(sel())}))",
                  regex=f'/{PART}="([^"]+)"/'),
    ]
    return dashboard(
        TEAM_UID, "Team Status",
        "Status of one team's services and endpoints (pick the team at the top), from mclabels "
        "(owner) and the blackbox-exporter-<team> probes. MAPCO-5786.",
        ["status-page", "mclabels"], panels, variables, [OVERVIEW_LINK])
