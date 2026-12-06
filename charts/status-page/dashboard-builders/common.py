"""Shared pieces of the status page dashboards."""

# The chart replaces the placeholder with dashboards.prometheusDatasourceUid.
DS = {"type": "prometheus", "uid": "__DATASOURCE_UID__"}

OWN = "mapcolonies_io_owner"
CRIT = "mapcolonies_io_criticality"
PART = "mapcolonies_io_part_of"
COMP = "mapcolonies_io_component"
SVC = "app_kubernetes_io_name"

OVERVIEW_UID = "status-overview"
TEAM_UID = "status-team"


def namespace_var(query):
    """Namespace filter. Its default comes from the chart value dashboards.defaultNamespaces (the
    chart replaces the placeholder): empty = All (a site with only production), or a list of
    namespaces (a cluster that runs dev and prod side by side)."""
    return {"name": "Namespace", "label": "Namespace", "type": "query", "datasource": DS,
            "query": {"query": query, "refId": "Namespace-q", "qryType": 1}, "definition": query,
            "refresh": 2, "sort": 1, "multi": True, "includeAll": True, "allValue": ".*",
            "current": "__NAMESPACE_CURRENT__", "options": []}


def fill(inner):
    """Fill a missing service name / criticality, so those services still show up.

    Service name: app.kubernetes.io/name, else the pod's `app` label (joined as "<name>;<app>",
    taken only when the name part is empty), else "unnamed". Criticality: else "unassigned".
    The helper label svc_app is dropped by the aggregations around fill()."""
    named = (f'label_replace(label_join({inner}, "svc_app", ";", "{SVC}", "app"), '
             f'"{SVC}", "$1", "svc_app", ";(.+)")')
    return (f'label_replace(label_replace({named}, "{SVC}", "unnamed", "{SVC}", ""), '
            f'"{CRIT}", "unassigned", "{CRIT}", "")')


# A service counts only if one of its replicas was up at least once in the 7 days before the end of
# the time range. Targets that were never scraped successfully (a scrape annotation on a pod without
# a metrics endpoint) would otherwise show as a down service. @ end() evaluates it once per query.
EVER_UP_WINDOW = "7d"


def ever_up(selector, by):
    """Services (grouped by `by`) with at least one successful scrape of `selector` in the window."""
    return (f"(max by ({by}) ({fill(f'max_over_time({selector}[{EVER_UP_WINDOW}] @ end())')}) > 0)")


def valid(inner, selector, by):
    """fill(inner), restricted to the services of `selector` that were up at least once in the window."""
    return f"({fill(inner)} and on ({by}) {ever_up(selector, by)})"


# A service that disappeared within this window (pod deleted / not ready / crashloop) counts as down
# instead of vanishing, in the status as in the uptime.
GONE_WINDOW = "10m"


def svc_up(selector, by):
    """Per-service up (grouped by `by`, 1 if any replica is up). A service whose series disappeared
    within GONE_WINDOW counts as 0. The fallback only applies while Prometheus has data
    (count(up) > 0), so a monitoring outage is a gap. Services never up in EVER_UP_WINDOW are left
    out (see ever_up). `by` must include namespace: the same service in two namespaces is two
    deployments, not two replicas."""
    gone = valid(f"last_over_time({selector}[{GONE_WINDOW}])", selector, by)
    return (f"(max by ({by}) ({valid(selector, selector, by)}) or on ({by}) "
            f"((0 * group by ({by}) ({gone})) and on () (count(up) > 0)))")


STATUS_MAPPINGS = [{"type": "value", "options": {
    "1": {"text": "Operational", "color": "green", "index": 0},
    "0.5": {"text": "Degraded", "color": "orange", "index": 1},
    "0.25": {"text": "Internal Outage", "color": "red", "index": 2},
    "0": {"text": "Customer Outage", "color": "dark-red", "index": 3}}}]
STATUS_THRESHOLDS = {"mode": "absolute", "steps": [{"color": "dark-red", "value": None},
                                                   {"color": "red", "value": 0.25},
                                                   {"color": "orange", "value": 0.5},
                                                   {"color": "green", "value": 1}]}
UPDOWN_MAPPINGS = [{"type": "value", "options": {
    "1": {"text": "Up", "color": "green", "index": 0},
    "0": {"text": "Down", "color": "red", "index": 1}}}]
UPTIME_THRESHOLDS = {"mode": "absolute", "steps": [{"color": "red", "value": None},
                                                   {"color": "orange", "value": 95},
                                                   {"color": "green", "value": 99.5}]}
GREEN = {"mode": "absolute", "steps": [{"color": "green", "value": None}]}


def target(expr, legend="", ref="A", instant=True, fmt="time_series"):
    return {"datasource": DS, "editorMode": "code", "expr": expr, "legendFormat": legend,
            "refId": ref, "instant": instant, "range": not instant, "format": fmt}


def stat(pid, title, pos, targets, unit="", mappings=None, thresholds=None, desc="", links=None,
         text_mode="value_and_name", decimals=None, orientation="auto"):
    return {
        "id": pid, "type": "stat", "title": title, "description": desc, "datasource": DS,
        "gridPos": pos, "targets": targets,
        "fieldConfig": {"defaults": {
            "unit": unit, "decimals": 2 if unit == "percent" and decimals is None else decimals,
            "mappings": mappings or [], "thresholds": thresholds or GREEN,
            "color": {"mode": "thresholds"}, "links": links or []}, "overrides": []},
        "options": {"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                    "colorMode": "background", "graphMode": "none", "justifyMode": "center",
                    "textMode": text_mode, "orientation": orientation, "wideLayout": True,
                    "showPercentChange": False},
    }


def row(pid, title, y, repeat=None):
    r = {"id": pid, "type": "row", "title": title, "collapsed": False,
         "gridPos": {"h": 1, "w": 24, "x": 0, "y": y}, "panels": []}
    if repeat:
        r["repeat"] = repeat
    return r


def dashboard(uid, title, description, tags, panels, templating, links):
    return {
        "id": None, "uid": uid, "title": title, "description": description, "tags": tags,
        "timezone": "browser", "editable": False, "refresh": "1m",
        "time": {"from": "now-24h", "to": "now"}, "schemaVersion": 41, "graphTooltip": 1,
        "templating": {"list": templating}, "panels": panels, "annotations": {"list": []},
        "links": links,
    }


# Dashboard links between the overview and the team dashboard; time and Namespace carry over.
OVERVIEW_LINK = {"title": "MapColonies Status", "type": "link", "url": f"/d/{OVERVIEW_UID}",
                 "icon": "dashboard", "keepTime": True, "includeVars": True, "targetBlank": False}
TEAM_LINK = {"title": "Team status", "type": "link", "url": f"/d/{TEAM_UID}",
             "icon": "dashboard", "keepTime": True, "includeVars": True, "targetBlank": False}


def team_url(team_expr):
    """URL of the team dashboard for a team (a Grafana link expression), keeping time and namespaces."""
    return f"/d/{TEAM_UID}?var-team={team_expr}&${{Namespace:queryparam}}&${{__url_time_range}}"
