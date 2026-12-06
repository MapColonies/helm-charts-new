"""The MapColonies overview status page (design doc: teams row, infra row, alerts row)."""
from common import (COMP, CRIT, DS, OVERVIEW_UID, OWN, PART, STATUS_MAPPINGS, STATUS_THRESHOLDS, SVC,
                    TCP_JOB, TEAM_LINK, UPDOWN_MAPPINGS, UPTIME_THRESHOLDS, dashboard, namespace_var,
                    probe_team, probes, row, stat, svc_up, target, team_status, team_url, valid)
from failing_probes import failing_probes_panel

# Every team is a mclabels owner; a tile opens the team dashboard with that team selected.
NS = 'namespace=~"$Namespace"'
UPSEL = f'up{{{OWN}!="", {NS}}}'
# namespace is part of a service's identity (see common.svc_up)
BY = f"{OWN}, namespace, {CRIT}, {PART}, {COMP}, {SVC}"
PROBE_JOBS = "blackbox-exporter-.*"


def svc(c):
    sel = UPSEL if c is None else f'up{{{OWN}!="", {NS}, {CRIT}="{c}"}}'
    return svc_up(sel, BY, present=UPSEL)


def probe(c):
    return probe_team(probes(PROBE_JOBS, c), OWN)


STATUS = team_status(OWN, svc, probe, valid(UPSEL, UPSEL, BY))
UPTIME = f"avg by ({OWN}, {CRIT}) (avg_over_time({svc_up(UPSEL, BY)}[$__range:$__interval])) * 100"
PROBES = f"min by (team) ({probe_team(probes(PROBE_JOBS, 'customer'), 'team')})"
TCP = f'probe_success{{job="{TCP_JOB}"}}'
CERTS = ('min by (host) (label_replace((probe_ssl_earliest_cert_expiry - time()) / 86400, '
         '"host", "$1", "instance", "https?://([^/:?]+).*"))')
FIRING = 'ALERTS{alertstate="firing"}'
ALERTS_BY_SEV = f'count by (severity) ({FIRING})'
ALERTS_TABLE = (f'max by (alertname, severity, alert_team, namespace) '
                f'(ALERTS_FOR_STATE and ignoring (alertstate) {FIRING}) * 1000')


def tiles(pid, title, pos, expr, legend, **kw):
    return stat(pid, title, pos, [target(expr, legend)], orientation="vertical", decimals=None, **kw)


def team_link(label):
    return [{"title": "Open ${__field.labels." + label + "} status page", "targetBlank": False,
             "url": team_url("${__field.labels." + label + "}")}]


LEGEND = """**Team status** (from `up` + mclabels, click a tile to open the team page)
🟢 Operational · 🟠 Degraded (replica / unassigned service down) · 🔴 Internal Outage (`internal` service down) · 🔴 Customer Outage (`customer` service down **or** a blackbox endpoint probe fails)

**Customer endpoints**: blackbox HTTP probes per team (public URLs and in-cluster liveness checks) (min = any URL failing → Down). Probes labelled `criticality: internal` are left out here and count as internal in the team status.

**Uptime by team**: per service, averaged over the time range, split by `mclabels.criticality`. *unassigned* = criticality not set yet.

A service counts only if one of its replicas was scraped successfully in the last 7 days: a scrape target that never worked is not shown as down. A team with no such service and no probe has no tile. A service that disappears counts as down for 10 minutes. Probes with a `namespace` label follow the Namespace filter.

**Firing alerts**: *Active since* is when the alert's condition first became true, including its pending (`for:`) period."""

status_tiles = tiles(
    2, "Team status", {"h": 6, "w": 18, "x": 0, "y": 1}, STATUS, "{{" + OWN + "}}",
    mappings=STATUS_MAPPINGS, thresholds=STATUS_THRESHOLDS, links=team_link(OWN),
    desc="One tile per mclabels owner — new teams appear automatically. Click to open the team page.")
status_tiles["options"]["text"] = {"titleSize": 16, "valueSize": 20}
alerts_by_sev = tiles(
    10, "Firing alerts by severity", {"h": 8, "w": 6, "x": 0, "y": 33}, ALERTS_BY_SEV, "{{severity}}",
    thresholds={"mode": "absolute", "steps": [{"color": "blue", "value": None}]},
    desc="Currently firing Prometheus alerts by severity.")
alerts_by_sev["fieldConfig"]["overrides"] = [
    {"matcher": {"id": "byName", "options": s},
     "properties": [{"id": "color", "value": {"mode": "fixed", "fixedColor": c}}]}
    for s, c in (("critical", "red"), ("warning", "orange"), ("info", "blue"))]

panels = [
    row(1, "Teams", 0),
    status_tiles,
    {"id": 3, "type": "text", "title": "Legend", "gridPos": {"h": 10, "w": 6, "x": 18, "y": 1},
     "options": {"mode": "markdown", "content": LEGEND}},
    tiles(4, "Customer endpoints (blackbox probes)", {"h": 4, "w": 18, "x": 0, "y": 7}, PROBES, "{{team}}",
          mappings=UPDOWN_MAPPINGS, links=team_link("team"),
          desc="URLs probed by blackbox-exporter-<team>. Down = at least one URL of the team fails."),
    failing_probes_panel(12, {"h": 6, "w": 24, "x": 0, "y": 11}, PROBE_JOBS),
    {"id": 5, "type": "table", "title": "Uptime by team (%)", "datasource": DS,
     "gridPos": {"h": 9, "w": 24, "x": 0, "y": 17}, "interval": "1m", "maxDataPoints": 1440,
     "targets": [target(UPTIME, "", fmt="table")],
     "transformations": [{"id": "groupingToMatrix", "options": {
         "columnField": CRIT, "rowField": OWN, "valueField": "Value", "emptyValue": "null"}},
         {"id": "organize", "options": {"renameByName": {f"{OWN}\\{CRIT}": "Team"},
                                        "indexByName": {f"{OWN}\\{CRIT}": 0, "customer": 1,
                                                        "internal": 2, "unassigned": 3}}}],
     "fieldConfig": {"defaults": {"unit": "percent", "decimals": 2, "thresholds": UPTIME_THRESHOLDS,
                                  "noValue": "—", "mappings": [{"type": "special", "options": {"match": "null+nan", "result": {"text": "—", "color": "transparent", "index": 0}}}], "custom": {"cellOptions": {"type": "color-background", "mode": "basic"},
                                             "align": "center"}},
                     "overrides": [{"matcher": {"id": "byName", "options": "Team"},
                                    "properties": [{"id": "custom.cellOptions", "value": {"type": "auto"}},
                                                   {"id": "links", "value": [{
                                                       "title": "Open team page",
                                                       "url": team_url("${__value.raw}")}]}]}]},
     "options": {"showHeader": True, "cellHeight": "sm"}},
    row(6, "Infrastructure", 26),
    tiles(7, "Core infrastructure (TCP)", {"h": 5, "w": 10, "x": 0, "y": 27}, TCP, "{{instance}}",
          mappings=UPDOWN_MAPPINGS, desc="blackbox TCP probes: S3, PostgreSQL, SFTPGo."),
    stat(8, "TLS certificates — days left", {"h": 5, "w": 14, "x": 10, "y": 27}, [target(CERTS, "{{host}}")],
         unit="suffix: days", decimals=0, orientation="vertical",
         thresholds={"mode": "absolute", "steps": [{"color": "red", "value": None},
                                                   {"color": "orange", "value": 14},
                                                   {"color": "green", "value": 30}]},
         desc="Earliest certificate expiry per probed host (probe_ssl_earliest_cert_expiry)."),
    row(9, "Alerts", 32),
    alerts_by_sev,
    {"id": 11, "type": "table", "title": "Firing alerts", "datasource": DS,
     "gridPos": {"h": 8, "w": 18, "x": 6, "y": 33},
     "targets": [target(ALERTS_TABLE, "", fmt="table")],
     "transformations": [{"id": "organize", "options": {
         "excludeByName": {"Time": True},
         "renameByName": {"alertname": "Alert", "severity": "Severity", "alert_team": "Team",
                          "namespace": "Namespace", "Value": "Active since"},
         "indexByName": {"Severity": 0, "alertname": 1, "alert_team": 2, "namespace": 3, "Value": 4}}},
         {"id": "sortBy", "options": {"sort": [{"field": "Active since", "desc": True}]}}],
     "fieldConfig": {"defaults": {"custom": {"align": "left", "filterable": True}},
                     "overrides": [
                         {"matcher": {"id": "byName", "options": "Active since"},
                          "properties": [{"id": "unit", "value": "dateTimeFromNow"}]},
                         {"matcher": {"id": "byName", "options": "Severity"},
                          "properties": [{"id": "custom.cellOptions", "value": {"type": "color-text"}},
                                         {"id": "mappings", "value": [{"type": "value", "options": {
                                             "critical": {"color": "red", "index": 0},
                                             "warning": {"color": "orange", "index": 1},
                                             "info": {"color": "blue", "index": 2}}}]}]}]},
     "options": {"showHeader": True, "cellHeight": "sm"}},
]

DASH = dashboard(
    OVERVIEW_UID, "MapColonies Status",
    "Central status page: one tile per team (mclabels owner), infrastructure, alerts. MAPCO-5786.",
    ["status-page", "mclabels"], panels,
    [namespace_var(f'label_values(up{{{OWN}!=""}}, namespace)')], [TEAM_LINK])
