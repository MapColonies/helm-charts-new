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
ENV_NS = 'namespace=~"$environment"'


def in_env(expr):
    """The probe series of expr (with their `instance`) that belong to the selected environment."""
    return (f'(__PROBE_ENV_OPEN__{expr}__PROBE_ENV_CLOSE__ and on (environment) '
            f'label_replace(vector(1), "environment", "${{environment:text}}", "", ""))')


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


def svc_up(selector, by, present=None):
    """Per-service up (grouped by `by`, 1 if any replica is up). A service whose series disappeared
    within GONE_WINDOW counts as 0. Services never up in EVER_UP_WINDOW are left out (see ever_up).
    `by` must include namespace: the same service in two namespaces is two deployments, not two
    replicas.

    A service is gone only if no series of it (namespace + name) is left in `present` (default
    `selector`; pass the selector without a criticality filter when `selector` has one): a rollout
    that changes its labels (criticality, owner, ...) doesn't make it gone. The fallback applies only
    while its namespace still has `up` series, so a monitoring outage or a namespace shut down as a
    whole is a gap, not downtime."""
    gone = valid(f"last_over_time({selector}[{GONE_WINDOW}])", selector, by)
    return (f"(max by ({by}) ({valid(selector, selector, by)}) or on ({by}) "
            f"((0 * group by ({by}) ({gone}) unless on (namespace, {SVC}) {fill(present or selector)})"
            f" and on (namespace) (count by (namespace) (up) > 0)))")


def team_status(group, svc, probe, replicas):
    """The 4-state status per `group` ("" = one status), shared by both dashboards.

    svc(crit) = per-service up of a criticality (None = all), see svc_up; probe(crit) = the team's
    probe_success of a criticality, carrying the `group` labels; replicas = replica-level up.
    Customer service/probe down -> 0, internal -> 0.25, a replica or unassigned service down -> 0.5,
    else 1. Only a team with a usable signal (a service, or a probe) gets a status: targets that
    never worked are left out, so without this a team with no signal would read Operational."""
    usable = f"(group by ({group}) ({svc(None)}) or group by ({group}) ({probe(None)}))"

    def crit_min(c):
        return f"(min by ({group}) ({svc(c)} or {probe(c)}) or {usable})"

    degraded = f"(min by ({group}) ({replicas} or {svc(None)}) or {usable})"
    return (f"(({crit_min('customer')} * (0.25 + 0.25 * {crit_min('internal')} * (1 + 2 * {degraded})))"
            f" and on ({group}) {usable})")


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


STATUS_MAPPINGS = value_mappings({"1": ("Operational", "green"), "0.5": ("Degraded", "orange"),
                                  "0.25": ("Internal Outage", "purple"), "0": ("Customer Outage", "red")})
STATUS_THRESHOLDS = thresholds("red", (0.25, "purple"), (0.5, "orange"), (1, "green"))
UPDOWN_MAPPINGS = value_mappings({"1": ("Up", "green"), "0": ("Down", "red")})
UPTIME_THRESHOLDS = thresholds("red", (95, "orange"), (99.5, "green"))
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


def dashboard(uid, title, description, tags, panels, variables, links):
    d = (gd.Dashboard(title).uid(uid).description(description).tags(tags).timezone("browser")
         .readonly().refresh("1m").time("now-24h", "now").tooltip(dm.DashboardCursorSync.CROSSHAIR)
         .variables(variables).links(links))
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
