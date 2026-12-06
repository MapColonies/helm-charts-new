"""The MapColonies overview status page (design doc: teams row, infra row, alerts row)."""
from common import (COMP, CRIT, DS, OVERVIEW_UID, OWN, PART, SVC, TEAM_LINK, dashboard, namespace_var,
                    svc_up, team_url, valid)
from failing_probes import failing_probes_panel

# Every team is a mclabels owner; a tile opens the team dashboard with that team selected.
NS = 'namespace=~"$Namespace"'
UPSEL = f'up{{{OWN}!="", {NS}}}'

# ---- team status (same 4-state logic as the team template, grouped by owner) ----
# namespace is part of a service's identity (see common.svc_up)
BY = f"{OWN}, namespace, {CRIT}, {PART}, {COMP}, {SVC}"


# A probe target may carry a `criticality` label (scrape config); probes without it count as customer.
PROBE_FILTER = {"customer": 'criticality!="internal"', "internal": 'criticality="internal"'}
PROBE_JOBS = 'job=~"blackbox-exporter-.*", job!="blackbox-exporter-tcp"'


def probe_owner(sel):
    return f'label_replace({sel}, "{OWN}", "$1", "job", "blackbox-exporter-([a-z0-9]+).*")'


def probe_by_owner(c):
    return f"min by ({OWN}) ({probe_owner(f'probe_success{{{PROBE_JOBS}, {PROBE_FILTER[c]}}}')})"


# Teams with a usable signal: a service up in the last 7 days (or gone in the last 10m) or a probe.
# Only these get a tile: a team whose targets never worked has no signal and must not read Operational.
USABLE = (f"(group by ({OWN}) ({svc_up(UPSEL, BY)}) or "
          f"group by ({OWN}) ({probe_owner(f'probe_success{{{PROBE_JOBS}}}')}))")


def crit_min(c):
    # status of a criticality = its services (up, or gone in the last 10m) AND the team's probes of
    # that criticality
    ups = f'up{{{OWN}!="", {NS}, {CRIT}="{c}"}}'
    up_part = (f'min by ({OWN}) (label_replace(min by ({OWN}) ({svc_up(ups, BY)}), "src", "up", "", "") or '
               f'label_replace({probe_by_owner(c)}, "src", "probe", "", ""))')
    return f'({up_part} or {USABLE})'


# Degraded: a replica down, or any service down or gone
DEGRADED = f"(min by ({OWN}) ({valid(UPSEL, UPSEL, BY)} or {svc_up(UPSEL, BY)}) or {USABLE})"
STATUS = (f"({crit_min('customer')} * (0.25 + 0.25 * {crit_min('internal')} * (1 + 2 * {DEGRADED})))"
          f" and on ({OWN}) {USABLE}")

UPTIME = f"avg by ({OWN}, {CRIT}) (avg_over_time({svc_up(UPSEL, BY)}[$__range:$__interval])) * 100"

PROBES = (f'min by (team) (label_replace(probe_success{{{PROBE_JOBS}, criticality!="internal"}}, '
          '"team", "$1", "job", "blackbox-exporter-([a-z0-9]+).*"))')
TCP = 'probe_success{job="blackbox-exporter-tcp"}'
CERTS = ('min by (host) (label_replace((probe_ssl_earliest_cert_expiry - time()) / 86400, '
         '"host", "$1", "instance", "https?://([^/:?]+).*"))')
FIRING = 'ALERTS{alertstate="firing"}'
ALERTS_BY_SEV = f'count by (severity) ({FIRING})'
ALERTS_TABLE = (f'max by (alertname, severity, alert_team, namespace) '
                f'(ALERTS_FOR_STATE and ignoring (alertstate) {FIRING}) * 1000')

STATUS_MAP = [{"type": "value", "options": {
    "1": {"text": "Operational", "color": "green", "index": 0},
    "0.5": {"text": "Degraded", "color": "orange", "index": 1},
    "0.25": {"text": "Internal Outage", "color": "red", "index": 2},
    "0": {"text": "Customer Outage", "color": "dark-red", "index": 3}}}]
UPDOWN_MAP = [{"type": "value", "options": {
    "1": {"text": "Up", "color": "green", "index": 0},
    "0": {"text": "Down", "color": "red", "index": 1}}}]
TH_GREEN = {"mode": "absolute", "steps": [{"color": "green", "value": None}]}
TH_UPTIME = {"mode": "absolute", "steps": [{"color": "red", "value": None},
                                           {"color": "orange", "value": 95},
                                           {"color": "green", "value": 99.5}]}


def target(expr, legend="", instant=True, fmt="time_series", ref="A"):
    return {"datasource": DS, "editorMode": "code", "expr": expr, "legendFormat": legend,
            "refId": ref, "instant": instant, "range": not instant, "format": fmt}


def stat(pid, title, pos, expr, legend, mappings=None, thresholds=None, unit="", links=None,
         desc="", text_mode="value_and_name", decimals=None):
    return {"id": pid, "type": "stat", "title": title, "description": desc, "datasource": DS,
            "gridPos": pos, "targets": [target(expr, legend)],
            "fieldConfig": {"defaults": {"unit": unit, "decimals": decimals, "mappings": mappings or [],
                                         "thresholds": thresholds or TH_GREEN,
                                         "color": {"mode": "thresholds"}, "links": links or []},
                            "overrides": []},
            "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                        "colorMode": "background", "graphMode": "none", "justifyMode": "center",
                        "textMode": text_mode, "orientation": "vertical", "wideLayout": True,
                        "showPercentChange": False}}


def row(pid, title, y):
    return {"id": pid, "type": "row", "title": title, "collapsed": False,
            "gridPos": {"h": 1, "w": 24, "x": 0, "y": y}, "panels": []}


def team_link(label):
    return [{"title": "Open ${__field.labels." + label + "} status page", "targetBlank": False,
             "url": team_url("${__field.labels." + label + "}")}]


LEGEND = """**Team status** (from `up` + mclabels, click a tile to open the team page)
🟢 Operational · 🟠 Degraded (replica / unassigned service down) · 🔴 Internal Outage (`internal` service down) · 🔴 Customer Outage (`customer` service down **or** a blackbox endpoint probe fails)

**Customer endpoints**: blackbox HTTP probes per team (public URLs and in-cluster liveness checks) (min = any URL failing → Down). Probes labelled `criticality: internal` are left out here and count as internal in the team status.

**Uptime by team**: per service, averaged over the time range, split by `mclabels.criticality`. *unassigned* = criticality not set yet.

A service counts only if one of its replicas was scraped successfully in the last 7 days: a scrape target that never worked is not shown as down. A team with no such service and no probe has no tile. A service that disappears counts as down for 10 minutes.

**Firing alerts**: *Active since* is when the alert's condition first became true, including its pending (`for:`) period."""

panels = [
    row(1, "Teams", 0),
    stat(2, "Team status", {"h": 6, "w": 18, "x": 0, "y": 1}, STATUS, "{{" + OWN + "}}",
         mappings=STATUS_MAP, links=team_link(OWN),
         thresholds={"mode": "absolute", "steps": [{"color": "dark-red", "value": None},
                                                   {"color": "red", "value": 0.25},
                                                   {"color": "orange", "value": 0.5},
                                                   {"color": "green", "value": 1}]},
         desc="One tile per mclabels owner — new teams appear automatically. Click to open the team page."),
    {"id": 3, "type": "text", "title": "Legend", "gridPos": {"h": 10, "w": 6, "x": 18, "y": 1},
     "options": {"mode": "markdown", "content": LEGEND}},
    stat(4, "Customer endpoints (blackbox probes)", {"h": 4, "w": 18, "x": 0, "y": 7}, PROBES, "{{team}}",
         mappings=UPDOWN_MAP, links=team_link("team"),
         desc="URLs probed by blackbox-exporter-<team>. Down = at least one URL of the team fails."),
    failing_probes_panel(12, {"h": 6, "w": 24, "x": 0, "y": 11}, "blackbox-exporter-.*"),
    {"id": 5, "type": "table", "title": "Uptime by team (%)", "datasource": DS,
     "gridPos": {"h": 9, "w": 24, "x": 0, "y": 17}, "interval": "1m", "maxDataPoints": 1440,
     "targets": [target(UPTIME, "", fmt="table")],
     "transformations": [{"id": "groupingToMatrix", "options": {
         "columnField": CRIT, "rowField": OWN, "valueField": "Value", "emptyValue": "null"}},
         {"id": "organize", "options": {"renameByName": {f"{OWN}\\{CRIT}": "Team"},
                                        "indexByName": {f"{OWN}\\{CRIT}": 0, "customer": 1,
                                                        "internal": 2, "unassigned": 3}}}],
     "fieldConfig": {"defaults": {"unit": "percent", "decimals": 2, "thresholds": TH_UPTIME,
                                  "noValue": "—", "mappings": [{"type": "special", "options": {"match": "null+nan", "result": {"text": "—", "color": "transparent", "index": 0}}}], "custom": {"cellOptions": {"type": "color-background", "mode": "basic"},
                                             "align": "center"}},
                     "overrides": [{"matcher": {"id": "byName", "options": "Team"},
                                    "properties": [{"id": "custom.cellOptions", "value": {"type": "auto"}},
                                                   {"id": "links", "value": [{
                                                       "title": "Open team page",
                                                       "url": team_url("${__value.raw}")}]}]}]},
     "options": {"showHeader": True, "cellHeight": "sm"}},
    row(6, "Infrastructure", 26),
    stat(7, "Core infrastructure (TCP)", {"h": 5, "w": 10, "x": 0, "y": 27}, TCP, "{{instance}}",
         mappings=UPDOWN_MAP, desc="blackbox TCP probes: S3, PostgreSQL, SFTPGo."),
    stat(8, "TLS certificates — days left", {"h": 5, "w": 14, "x": 10, "y": 27}, CERTS, "{{host}}",
         unit="suffix: days", decimals=0,
         thresholds={"mode": "absolute", "steps": [{"color": "red", "value": None},
                                                   {"color": "orange", "value": 14},
                                                   {"color": "green", "value": 30}]},
         desc="Earliest certificate expiry per probed host (probe_ssl_earliest_cert_expiry)."),
    row(9, "Alerts", 32),
    stat(10, "Firing alerts by severity", {"h": 8, "w": 6, "x": 0, "y": 33}, ALERTS_BY_SEV, "{{severity}}",
         thresholds={"mode": "absolute", "steps": [{"color": "blue", "value": None}]},
         desc="Currently firing Prometheus alerts by severity."),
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
panels[1]["options"]["text"] = {"titleSize": 16, "valueSize": 20}  # team status tiles
# colour the severity stat tiles
panels[-2]["fieldConfig"]["overrides"] = [
    {"matcher": {"id": "byName", "options": s},
     "properties": [{"id": "color", "value": {"mode": "fixed", "fixedColor": c}}]}
    for s, c in (("critical", "red"), ("warning", "orange"), ("info", "blue"))]

DASH = dashboard(
    OVERVIEW_UID, "MapColonies Status",
    "Central status page: one tile per team (mclabels owner), infrastructure, alerts. MAPCO-5786.",
    ["status-page", "mclabels"], panels,
    [namespace_var(f'label_values(up{{{OWN}!=""}}, namespace)')], [TEAM_LINK])
