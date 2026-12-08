"""The MapColonies overview status page (design doc: teams row, infra row, alerts row)."""
from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.builders import text as gx
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm
from grafana_foundation_sdk.models import text as tm

from common import (COMP, CRIT, DAYS_LEFT_THRESHOLDS, DS, ENV_NS, INST, OVERVIEW_UID, OWN, PART, SETTLE,
                    SLOW_PROBE_SECONDS, STATUS_MAPPINGS, STATUS_THRESHOLDS, SVC, TCP_JOB, TEAM_LINK,
                    UPDOWN_MAPPINGS, UPTIME_THRESHOLDS, by_audience, data_link, dashboard, environment_var,
                    in_env, null_mapping, probe_severity, probe_team, probes, prop, query, row, stat_panel,
                    svc_severity, svc_share, svc_up, team_status, team_url, thresholds, transform, value_mappings)
from failing_probes import failing_probes_panel
from issues import service_issues_panel

# Every team is a mclabels owner; a tile opens the team dashboard with that team selected.
NS = ENV_NS
UPSEL = f'up{{{OWN}!="", {NS}}}'
# namespace and release are part of a service's identity (see common.svc_up)
BY = f"{OWN}, namespace, {CRIT}, {PART}, {COMP}, {SVC}, {INST}"
PROBE_JOBS = "blackbox-exporter-.*"


STATUS = team_status(OWN, by_audience(svc_severity(svc_share(UPSEL, BY)), CRIT),
                     probe_team(by_audience(probe_severity(PROBE_JOBS), "criticality"), OWN))
UPTIME = f"avg by ({OWN}, {CRIT}) (avg_over_time({svc_up(UPSEL, BY)}[$__range:$__interval])) * 100"
PROBES = f"min by (team) ({probe_team(probes(PROBE_JOBS, 'customer'), 'team')})"
TCP = f'probe_success{{job="{TCP_JOB}"}}'
CERTS = (f'min by (host) (label_replace(({in_env("probe_ssl_earliest_cert_expiry")} - time()) / 86400, '
         '"host", "$1", "instance", "https?://([^/:?]+).*"))')
# alerts without a namespace show in every environment
FIRING = 'ALERTS{alertstate="firing", namespace=~"$environment|"}'
ALERTS_BY_SEV = f'count by (severity) ({FIRING})'
ALERTS_TABLE = (f'max by (alertname, severity, alert_team, namespace) '
                f'(ALERTS_FOR_STATE and ignoring (alertstate) {FIRING}) * 1000')


def tiles(pid, title, grid_pos, expr, legend):
    """One tile per series, laid out in columns."""
    return stat_panel(pid, title, grid_pos, query(expr, legend)).orientation(cm.VizOrientation.VERTICAL)


def team_link(label):
    return [data_link("Open ${__field.labels." + label + "} status page",
                      team_url("${__field.labels." + label + "}"))]


LEGEND = """**Team status**: the worst status of the team's services and endpoints, as users notice it (click a tile for the team page)
**Major outage**: a service has no replica up, or an endpoint probe fails — 🔴 customers, 🟠 internal
**Partial outage**: a service has fewer than half its replicas up — 🟠 customers, 🟡 internal
🟡 **Degraded performance**: an endpoint answers slower than """ + str(SLOW_PROBE_SECONDS) + """s
🔵 **Operational · replicas down** (issues table only): replicas down, the others still serve
🟢 **Operational**
· *customers* / · *internal*: who is affected (`mclabels.criticality`; unassigned counts as internal); red means customers are hit. A failure counts after """ + SETTLE + """.

**Service issues** / **Endpoint issues**: what is not fully up now, since when, and why.

**Customer endpoints**: blackbox HTTP probes per team (public URLs and in-cluster liveness checks) (min = any URL failing → Down). Probes labelled `criticality: internal` are left out here and count as internal in the team status.

**Uptime by team**: per service, averaged over the time range, split by `mclabels.criticality`. *unassigned* = criticality not set yet.

A service counts only if one of its replicas was scraped successfully in the last 7 days: a scrape target that never worked is not shown as down. A team with no such service and no probe has no tile. A service that disappears counts as down for 10 minutes.

**Environment**: services by namespace (or by release, where the site sets release patterns), probes and certificates by their target. Alerts without a namespace show in every environment; the core infrastructure (TCP) is shared.

**Firing alerts**: *Active since* is when the alert's condition first became true, including its pending (`for:`) period."""

SEVERITY_COLORS = {"critical": "red", "warning": "orange", "info": "blue"}

alerts_by_severity = (
    tiles(10, "Firing alerts by severity", {"h": 8, "w": 6, "x": 0, "y": 44}, ALERTS_BY_SEV, "{{severity}}")
    .thresholds(thresholds("blue")).description("Currently firing Prometheus alerts by severity."))
for severity, color in SEVERITY_COLORS.items():
    alerts_by_severity.override_by_name(severity, [prop("color", {"mode": "fixed", "fixedColor": color})])

panels = [
    row(1, "Teams", 0),
    tiles(2, "Team status", {"h": 6, "w": 18, "x": 0, "y": 1}, STATUS, "{{" + OWN + "}}")
    .mappings(STATUS_MAPPINGS).thresholds(STATUS_THRESHOLDS).data_links(team_link(OWN))
    .text(gc.VizTextDisplayOptions().title_size(16).value_size(20))
    .description("One tile per mclabels owner — new teams appear automatically. Click to open the team page."),
    gx.Panel().id(3).title("Legend").grid_pos(dm.GridPos(h=10, w=6, x=18, y=1))
    .mode(tm.TextMode.MARKDOWN).content(LEGEND),
    tiles(4, "Customer endpoints (blackbox probes)", {"h": 4, "w": 18, "x": 0, "y": 7}, PROBES, "{{team}}")
    .mappings(UPDOWN_MAPPINGS).data_links(team_link("team"))
    .description("URLs probed by blackbox-exporter-<team>. Down = at least one URL of the team fails."),
    service_issues_panel(13, {"h": 8, "w": 24, "x": 0, "y": 11}, UPSEL, BY, renames={OWN: "Team"}),
    failing_probes_panel(12, {"h": 7, "w": 24, "x": 0, "y": 19}, PROBE_JOBS),
    gt.Panel().id(5).title("Uptime by team (%)").datasource(DS).grid_pos(dm.GridPos(h=9, w=24, x=0, y=26))
    .interval("1m").max_data_points(1440).with_target(query(UPTIME, table=True))
    .transformations([
        transform("groupingToMatrix", {"columnField": CRIT, "rowField": OWN, "valueField": "Value",
                                       "emptyValue": "null"}),
        transform("organize", {"renameByName": {f"{OWN}\\{CRIT}": "Team"},
                               "indexByName": {f"{OWN}\\{CRIT}": 0, "customer": 1, "internal": 2,
                                               "unassigned": 3}})])
    .unit("percent").decimals(2).thresholds(UPTIME_THRESHOLDS).no_value("—")
    .mappings([null_mapping("—", dm.SpecialValueMatch.NULL_AND_NAN)])
    .cell_options(cm.TableColoredBackgroundCellOptions(mode=cm.TableCellBackgroundDisplayMode.BASIC))
    .align(cm.FieldTextAlignment.CENTER)
    .override_by_name("Team", [prop("custom.cellOptions", cm.TableAutoCellOptions()),
                               prop("links", [{"title": "Open team page", "url": team_url("${__value.raw}")}])])
    .show_header(True).cell_height(cm.TableCellHeight.SM),
    row(6, "Infrastructure", 35),
    tiles(7, "Core infrastructure (TCP)", {"h": 7, "w": 10, "x": 0, "y": 36}, TCP, "{{instance}}")
    .mappings(UPDOWN_MAPPINGS).description("blackbox TCP probes: S3, PostgreSQL, SFTPGo."),
    gt.Panel().id(8).title("TLS certificates — days left").datasource(DS)
    .grid_pos(dm.GridPos(h=7, w=14, x=10, y=36)).with_target(query(CERTS, table=True))
    .description("Earliest certificate expiry per probed host (probe_ssl_earliest_cert_expiry), "
                 "soonest first.")
    .transformations([
        transform("organize", {"excludeByName": {"Time": True},
                               "renameByName": {"host": "Host", "Value": "Days left"}}),
        transform("sortBy", {"sort": [{"field": "Days left", "desc": False}]})])
    .override_by_name("Days left", [
        prop("unit", "suffix: days"), prop("decimals", 0), prop("thresholds", DAYS_LEFT_THRESHOLDS.build()),
        prop("custom.cellOptions", cm.TableColoredBackgroundCellOptions(
            mode=cm.TableCellBackgroundDisplayMode.BASIC)),
        prop("custom.align", "center"), prop("custom.width", 160)])
    .show_header(True).cell_height(cm.TableCellHeight.SM),
    row(9, "Alerts", 43),
    alerts_by_severity,
    gt.Panel().id(11).title("Firing alerts").datasource(DS).grid_pos(dm.GridPos(h=8, w=18, x=6, y=44))
    .with_target(query(ALERTS_TABLE, table=True))
    .transformations([
        transform("organize", {
            "excludeByName": {"Time": True},
            "renameByName": {"alertname": "Alert", "severity": "Severity", "alert_team": "Team",
                             "namespace": "Namespace", "Value": "Active since"},
            "indexByName": {"Severity": 0, "alertname": 1, "alert_team": 2, "namespace": 3, "Value": 4}}),
        transform("sortBy", {"sort": [{"field": "Active since", "desc": True}]})])
    .align(cm.FieldTextAlignment.LEFT).filterable(True)
    .override_by_name("Active since", [prop("unit", "dateTimeFromNow")])
    .override_by_name("Severity", [
        prop("custom.cellOptions", cm.TableColorTextCellOptions()),
        prop("mappings", value_mappings({s: (None, c) for s, c in SEVERITY_COLORS.items()}))])
    .show_header(True).cell_height(cm.TableCellHeight.SM),
]
DASH = dashboard(
    OVERVIEW_UID, "MapColonies Status",
    "Central status page: one tile per team (mclabels owner), infrastructure, alerts. MAPCO-5786.",
    ["status-page", "mclabels"], panels,
    [environment_var()], [TEAM_LINK])
