"""Shared pieces of the status page dashboards: the PromQL helpers, and the Grafana building blocks
(panels, variables, links) made with the Grafana Foundation SDK."""
from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import dashboard as gd
from grafana_foundation_sdk.builders import prometheus as gp
from grafana_foundation_sdk.builders import stat as gs
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm
from grafana_foundation_sdk.models import prometheus as pm

# The chart replaces the placeholder with dashboards.prometheusDatasourceUid.
DS = cm.DataSourceRef(type_val="prometheus", uid="__DATASOURCE_UID__")

OWN = "mapcolonies_io_owner"
CRIT = "mapcolonies_io_criticality"
PART = "mapcolonies_io_part_of"
COMP = "mapcolonies_io_component"
SVC = "app_kubernetes_io_name"
# The Helm release: with SVC, a service's identity (two releases of one chart in a namespace are two services)
INST = "app_kubernetes_io_instance"

OVERVIEW_UID = "status-overview"
TEAM_UID = "status-team"


# Blackbox probes: a probe belongs to a team by its job, blackbox-exporter-<team>[-<suffix>]. The TCP
# job probes core infrastructure, not a team's endpoints. A probe target may carry a `criticality`
# label (scrape config); probes without it count as customer.
TCP_JOB = "blackbox-exporter-tcp"
PROBE_TEAM_RE = "blackbox-exporter-([a-z0-9]+).*"
PROBE_CRIT = {None: "", "customer": ', criticality!="internal"', "internal": ', criticality="internal"'}

# Environment filter: a workload belongs to the environment that lists its namespace (the variable's
# value is the namespaces regex). A probe has no namespace: the chart fills in the placeholders with
# label_replace calls that give each probe an `environment` label from its target
# (dashboards.environments[].probeTargets), and in_env keeps the selected environment's probes.
# A workload belongs to the environment that lists its namespace, unless its release
# (app.kubernetes.io/instance) matches an environment's `releases` regex (that environment) or
# dashboards.excludeReleases (none). The selectors keep the namespaces of every environment (ENV_NS);
# svc_env gives each series a `status_env` label (the chart fills in the placeholders) and keeps the
# selected environment's. `status_env`, not `environment`: some scrape targets have their own.
ENV_NS = 'namespace=~"__ENV_NAMESPACES__"'


def in_env(expr):
    """The probe series of expr (with their `instance`) that belong to the selected environment."""
    return (f'(__PROBE_ENV_OPEN__{expr}__PROBE_ENV_CLOSE__ and on (environment) '
            f'label_replace(vector(1), "environment", "${{environment:text}}", "", ""))')


def svc_env(expr):
    """The workload series of expr that belong to the selected environment (see ENV_NS)."""
    return (f'(__SVC_ENV_OPEN__{expr}__SVC_ENV_CLOSE__ and on (status_env) '
            f'label_replace(vector(1), "status_env", "${{environment:text}}", "", ""))')


def probe_selector(job_regex, crit=None, metric="probe_success"):
    """Selector of a team's probes (job_regex) of a criticality (None = all), of every environment."""
    return f'{metric}{{job=~"{job_regex}", job!="{TCP_JOB}"{PROBE_CRIT[crit]}}}'


def probes(job_regex, crit=None, metric="probe_success"):
    """A team's probes of a criticality in the selected environment."""
    return in_env(probe_selector(job_regex, crit, metric))


def probe_team(expr, label):
    """expr with the probe's team (from its job) in `label`."""
    return f'label_replace({expr}, "{label}", "$1", "job", "{PROBE_TEAM_RE}")'


def fill(inner):
    """Fill a missing service name / release / criticality, so those services still show up.

    Service name: app.kubernetes.io/name, else the pod's `app` label (joined as "<name>;<app>",
    taken only when the name part is empty), else "unnamed". Release: app.kubernetes.io/instance,
    else the service name. Criticality: else "unassigned". The helper labels svc_app and svc_inst are
    dropped by the aggregations around fill()."""
    named = (f'label_replace(label_join({inner}, "svc_app", ";", "{SVC}", "app"), '
             f'"{SVC}", "$1", "svc_app", ";(.+)")')
    named = f'label_replace(label_replace({named}, "{SVC}", "unnamed", "{SVC}", ""), "{CRIT}", "unassigned", "{CRIT}", "")'
    return (f'label_replace(label_join({named}, "svc_inst", ";", "{INST}", "{SVC}"), '
            f'"{INST}", "$1", "svc_inst", ";(.+)")')


# A service counts only if one of its replicas was up at least once in the 7 days before the end of
# the time range. Targets that were never scraped successfully (a scrape annotation on a pod without
# a metrics endpoint) would otherwise show as a down service. @ end() evaluates it once per query.
#
# Query cost: Prometheus evaluates every copy of a subexpression again, so the helpers below are
# unfiltered (raw) and each panel query applies `counted` once, on its per-service result: filtering
# per service after `by (by)` aggregations equals filtering their input.
EVER_UP_WINDOW = "7d"


def ever_up(selector, by):
    """Services (grouped by `by`) with at least one successful scrape of `selector` in the window."""
    return (f"(max by ({by}) ({fill(svc_env(f'max_over_time({selector}[{EVER_UP_WINDOW}] @ end())'))}) > 0)")


def raw(inner):
    """fill(inner) of the selected environment."""
    return fill(svc_env(inner))


def counted(expr, selector, by):
    """expr (per service, grouped by `by`) of the services of `selector` that were up in the window."""
    return f"({expr} and on ({by}) {ever_up(selector, by)})"


def with_matcher(selector, matcher):
    """`selector` (metric{...}) with one more label matcher."""
    return f"{selector[:-1]}, {matcher}}}"


# A service that disappeared within this window (pod deleted / not ready / crashloop) counts as down
# instead of vanishing, in the status as in the uptime.
GONE_WINDOW = "10m"


def gone(selector, by, present=None):
    """Services (grouped by `by`) whose series disappeared within GONE_WINDOW, value 1.

    A service is gone only if no series of it (namespace + name + release) is left in `present` (default
    `selector`; pass the selector without a criticality filter when `selector` has one): a rollout
    that changes its labels (criticality, owner, ...) doesn't make it gone. Only while its namespace
    still has `up` series, so a monitoring outage or a namespace shut down as a whole is a gap, not
    downtime. Raw: also services never up in EVER_UP_WINDOW (see counted)."""
    last = raw(f"last_over_time({selector}[{GONE_WINDOW}])")
    return (f"((group by ({by}) ({last}) unless on (namespace, {SVC}, {INST}) {fill(svc_env(present or selector))})"
            f" and on (namespace) (count by (namespace) (up) > 0))")


def svc_up(selector, by, present=None):
    """Per-service up (grouped by `by`, 1 if any replica is up), 0 for a gone service. Raw (see
    counted). `by` must include namespace and INST: the same service in two namespaces, or two releases
    of it, are two deployments, not two replicas."""
    return f"(max by ({by}) ({raw(selector)}) or on ({by}) (0 * {gone(selector, by, present)}))"


def svc_uptime(selector, by, group, present=None):
    """Uptime % per `group`: per service (svc_up) averaged over the time range (subquery step
    $__interval: 1m at 24h, ~30m at 30d with interval 1m / maxDataPoints 1440), then over the group's
    services. The services never up in EVER_UP_WINDOW are left out after the subquery, so it runs once."""
    return f"avg by ({group}) ({svc_uptime_per_service(selector, by, present)}) * 100"


def svc_uptime_per_service(selector, by, present=None):
    """Uptime (0-1) per service (grouped by `by`) over the time range, of the services that were up in
    EVER_UP_WINDOW (see svc_uptime)."""
    return counted(f"avg_over_time({svc_up(selector, by, present)}[$__range:$__interval])", selector, by)


# Status, as on public status pages (Atlassian Statuspage, GitHub): from what users notice, worst
# severity first. A failure counts only after SETTLE, so a single failed scrape or probe doesn't
# change it.
SETTLE = "2m"
# A probe that passes but takes longer than this (seconds) is Degraded performance
SLOW_PROBE_SECONDS = 2
# Status values: severity, then audience (+INTERNAL_STEP when only internal users are affected)
MAJOR, PARTIAL, DEGRADED, OPERATIONAL = 0, 0.3, 0.6, 1
INTERNAL_STEP = 0.1
# Issues tables only: a service with replicas down that still serves (no status impact)
REDUCED_REDUNDANCY = 0.95


def svc_share(selector, by, present=None):
    """Per-service share of replicas up (a replica counts as down after SETTLE), 0 for a gone service.
    Raw (see counted)."""
    return (f"(avg by ({by}) ({raw(f'max_over_time({selector}[{SETTLE}])')}) or on ({by}) "
            f"(0 * {gone(selector, by, present or selector)}))")


def svc_status(selector, by, present=None, reduced=False):
    """Per-service status value from its replica share: none up = Major outage, under half up = Partial
    outage, else Operational (the other replicas still serve), +INTERNAL_STEP for a service that isn't
    customer-facing. reduced: Operational with replicas down = REDUCED_REDUNDANCY (issues tables).

    Customer and other services are computed apart, each with its own constants, so the share is
    evaluated once per step instead of once per audience check (see counted)."""
    def part(crit_matcher, base):
        share = svc_share(with_matcher(selector, crit_matcher), by, present or selector)
        top = REDUCED_REDUNDANCY if reduced else OPERATIONAL
        expr = (f"({base} + {round(PARTIAL - MAJOR, 2)} * ({share} > bool 0) + "
                f"{round(top - PARTIAL - base, 2)} * ({share} >= bool 0.5)")
        return expr + (f" + {round(OPERATIONAL - REDUCED_REDUNDANCY, 2)} * ({share} >= bool 1))" if reduced else ")")
    customer, other = f'{CRIT}="customer"', f'{CRIT}!="customer"'
    # round: the constants' sums are inexact in floating point (0.1 + 0.3 + 0.55)
    return counted(f"round({part(customer, MAJOR)} or {part(other, INTERNAL_STEP)}, 0.01)", selector, by)


def probe_severity(job_regex):
    """Per-probe severity: failing = Major outage (the endpoint is down), slower than
    SLOW_PROBE_SECONDS = Degraded performance, else Operational. Probes without a criticality label
    count as customer."""
    ok = in_env(f"max_over_time({probe_selector(job_regex)}[{SETTLE}])")
    fast = in_env(f"min_over_time({probe_selector(job_regex, metric='probe_duration_seconds')}[{SETTLE}])")
    # a probe without a duration series counts as fast
    fast_ok = f"(({fast} <= bool {SLOW_PROBE_SECONDS}) or ({ok} * 0 + 1))"
    sev = f"({DEGRADED} * ({ok} > bool 0) + {OPERATIONAL - DEGRADED} * (({ok} > bool 0) * {fast_ok}))"
    return f'label_replace({sev}, "criticality", "customer", "criticality", "")'


def by_audience(severity, label):
    """The status value: severity, +INTERNAL_STEP when `label` (criticality) isn't customer."""
    customer = f'label_replace(vector(1), "{label}", "customer", "", "")'
    other = f"({severity} unless on ({label}) {customer})"
    return (f"(({severity} and on ({label}) {customer}) or "
            f"({other} + {INTERNAL_STEP} * ({other} < bool {OPERATIONAL})))")


def team_status(group, services, probes):
    """The status per `group` ("" = one status), shared by both dashboards: the worst status of the
    group's services and probes (each a by_audience value). A team with neither gets no status."""
    return f"min by ({group}) ({services} or {probes})"


# ---- Grafana building blocks ----

def value_mappings(options):
    """Value mappings from {value: (text, color)} (text None = keep the value)."""
    return [dm.ValueMap(options={v: dm.ValueMappingResult(text=t, color=c, index=i)
                                 for i, (v, (t, c)) in enumerate(options.items())})]


def null_mapping(text, match=dm.SpecialValueMatch.NULL):
    """Show `text` (no color) where there is no value."""
    return dm.SpecialValueMap(options=dm.DashboardSpecialValueMapOptions(
        match=match, result=dm.ValueMappingResult(text=text, color="transparent", index=0)))


def thresholds(base, *steps):
    """Absolute thresholds: `base` color, then (value, color) steps."""
    return gd.ThresholdsConfig().mode(dm.ThresholdsMode.ABSOLUTE).steps(
        [dm.Threshold(value=None, color=base)] + [dm.Threshold(value=v, color=c) for v, c in steps])


def prop(prop_id, value):
    """A field override property."""
    return dm.DynamicConfigValue(id_val=prop_id, value=value)


def transform(transform_id, options):
    return dm.DataTransformerConfig(id_val=transform_id, options=options)


# Colour by impact: red only when customers are hit by a major outage; an internal outage is one
# colour lighter than a customer one (major orange, partial yellow), degraded is yellow either way.
STATUS_LEVELS = [  # (from, to, text, color), from the status values above
    (MAJOR, MAJOR + 0.05, "Major outage · customers", "red"),
    (MAJOR + 0.05, PARTIAL - 0.1, "Major outage · internal", "orange"),
    (PARTIAL - 0.1, PARTIAL + 0.05, "Partial outage · customers", "orange"),
    (PARTIAL + 0.05, DEGRADED - 0.1, "Partial outage · internal", "yellow"),
    (DEGRADED - 0.1, DEGRADED + 0.05, "Degraded performance · customers", "yellow"),
    (DEGRADED + 0.05, REDUCED_REDUNDANCY - 0.02, "Degraded performance · internal", "yellow"),
    (REDUCED_REDUNDANCY - 0.02, OPERATIONAL - 0.01, "Operational · replicas down", "blue"),
    (OPERATIONAL - 0.01, OPERATIONAL, "Operational", "green"),
]
STATUS_MAPPINGS = [dm.RangeMap(options=dm.DashboardRangeMapOptions(
    from_val=round(lo, 2), to=round(hi, 2), result=dm.ValueMappingResult(text=text, color=color, index=i)))
    for i, (lo, hi, text, color) in enumerate(STATUS_LEVELS)]
STATUS_THRESHOLDS = thresholds("red", *((round(lo, 2), color) for lo, _, _, color in STATUS_LEVELS[1:]))
UPDOWN_MAPPINGS = value_mappings({"1": ("Up", "green"), "0": ("Down", "red")})
# red only below 99%: a component that is up (99% and over) stays green
UPTIME_THRESHOLDS = thresholds("red", (99, "green"))
DAYS_LEFT_THRESHOLDS = thresholds("red", (14, "orange"), (30, "green"))


def query(expr, legend="", ref="A", instant=True, table=False):
    """A Prometheus query: instant (stat, table) or range (time series, status history)."""
    q = (gp.Dataquery().datasource(DS).editor_mode(pm.QueryEditorMode.CODE).expr(expr)
         .legend_format(legend).ref_id(ref))
    q = q.instant() if instant else q.range()
    return q.format(pm.PromQueryFormat.TABLE) if table else q


def stat_panel(pid, title, grid_pos, *queries):
    """A stat panel with the options the status tiles share: the last value per series, the tile
    colored by thresholds (green unless set), one tile per series."""
    return (gs.Panel().id(pid).title(title).datasource(DS).grid_pos(dm.GridPos(**grid_pos))
            .targets(list(queries))
            .reduce_options(gc.ReduceDataOptions().calcs(["lastNotNull"]).fields("").values(False))
            .color_scheme(gd.FieldColor().mode(dm.FieldColorModeId.THRESHOLDS))
            .thresholds(thresholds("green"))
            .color_mode(cm.BigValueColorMode.BACKGROUND).graph_mode(cm.BigValueGraphMode.NONE)
            .justify_mode(cm.BigValueJustifyMode.CENTER).text_mode(cm.BigValueTextMode.VALUE_AND_NAME)
            .wide_layout(True).show_percent_change(False))


def row(pid, title, y, repeat=None):
    r = gd.Row(title).id(pid).grid_pos(dm.GridPos(h=1, w=24, x=0, y=y))
    return r.repeat(repeat) if repeat else r


def query_var(name, label, expr, multi=True, regex=""):
    """A Prometheus query variable, refreshed with the time range, sorted alphabetically.
    multi: several values and All (.*). A query_result(...) expression lists query results."""
    v = (gd.QueryVariable(name).label(label).datasource(DS)
         .query({"query": expr, "refId": f"{name}-q",
                 "qryType": 3 if expr.startswith("query_result(") else 1})
         .definition(expr).refresh(dm.VariableRefresh.ON_TIME_RANGE_CHANGED)
         .sort(dm.VariableSort.ALPHABETICAL_ASC).multi(multi).include_all(multi).regex(regex))
    return v.all_value(".*").current(dm.VariableOption(text=["All"], value=["$__all"])) if multi else v


def environment_var():
    """Environment filter, one environment at a time. The chart fills in the options (name : namespaces
    regex, from dashboards.environments) and the default (dashboards.defaultEnvironment)."""
    return (gd.CustomVariable("environment").label("Environment").values("__ENV_OPTIONS__")
            .current(dm.VariableOption(text="__ENV_TEXT__", value="__ENV_VALUE__"))
            .multi(False).include_all(False).allow_custom_value(False))


def dashboard(uid, title, description, tags, panels, variables, links, live=False):
    """live: the dashboard shows the current state only, so the time picker is hidden (the time range
    stays the last 24h, the look-back of "since" and "last fully up")."""
    d = (gd.Dashboard(title).uid(uid).description(description).tags(tags).timezone("browser")
         .readonly().refresh("1m").time("now-24h", "now").tooltip(dm.DashboardCursorSync.CROSSHAIR)
         .variables(variables).links(links))
    if live:
        d = d.timepicker(gd.TimePicker().hidden(True))
    for p in panels:
        d = d.with_row(p) if isinstance(p, gd.Row) else d.with_panel(p)
    return d


def dashboard_link(title, uid):
    """A link between the overview and the team dashboard; time and Environment carry over."""
    return (gd.DashboardLink(title).type(dm.DashboardLinkType.LINK).url(f"/d/{uid}").icon("dashboard")
            .keep_time(True).include_vars(True).target_blank(False))


def data_link(title, url):
    return gd.DashboardLink(title).url(url).target_blank(False)


OVERVIEW_LINK = dashboard_link("MapColonies Status", OVERVIEW_UID)
TEAM_LINK = dashboard_link("Team status", TEAM_UID)


def team_url(team_expr):
    """URL of the team dashboard for a team (a Grafana link expression), keeping time and environment."""
    return f"/d/{TEAM_UID}?var-team={team_expr}&${{environment:queryparam}}&${{__url_time_range}}"
