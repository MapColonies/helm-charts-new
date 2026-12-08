"""'Service issues' table panel, shared by the overview and team dashboards.

One row per service with a replica down now: its status, replicas up, since when, and why."""

from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm

from common import (CRIT, DS, GONE_WINDOW, INST, REDUCED_REDUNDANCY, SETTLE, STATUS_MAPPINGS, SVC, by_audience,
                    fill, gone, prop, query, svc_env, svc_severity, svc_share, transform, valid)

# Pod details come from kube-state-metrics, where it watches the namespace; the up target is the pod.
POD = 'label_replace({metric}, "instance", "$1", "pod", "(.+)")'
WAITING = f'max by (namespace, instance, reason) ({POD.format(metric="kube_pod_container_status_waiting_reason > 0")})'
READY = f'min by (namespace, instance) ({POD.format(metric="kube_pod_container_status_ready")})'


def reason(expr, text):
    return f'label_replace({expr}, "reason", "{text}", "", "")'


def service_issues_panel(pid, grid_pos, selector, by, present=None, renames=None):
    """`selector`: the up selector of the services shown, `by`: a service's labels (with namespace)."""
    share = svc_share(selector, by, present)
    status = by_audience(svc_severity(share), CRIT)
    # rows: services not fully up; an Operational one shows as "replicas down"
    rows = f"(({status} - {1 - REDUCED_REDUNDANCY} * ({status} == bool 1)) and on ({by}) ({share} < 1))"
    down = f"({fill(svc_env(f'max_over_time({selector}[{SETTLE}])'))} == 0)"
    reasons = " or ".join([
        f"group by ({by}, reason) ({down} * on (namespace, instance) group_left (reason) {WAITING})",
        reason(f"group by ({by}) (({down} unless on (namespace, instance) {WAITING}) "
               f"and on (namespace, instance) ({READY} == 1))", "pod ready, metrics endpoint not answering"),
        reason(f"group by ({by}) (({down} unless on (namespace, instance) {WAITING}) "
               f"and on (namespace, instance) ({READY} == 0))", "pod not ready"),
        reason(f"group by ({by}) ({down} unless on (namespace, instance) {READY})",
               "scrape failing (no pod details)"),
        reason(gone(selector, by, present), "no pods (deleted or not ready)"),
    ])

    def per_reason(expr):
        # one row per service and reason: every query carries the same labels, so they merge
        return f"(group by ({by}, reason) ({reasons}) * on ({by}) group_left () {expr})"

    replicas_up = f"(sum by ({by}) ({valid(selector, selector, by)}) or on ({by}) (0 * {gone(selector, by, present)}))"
    replicas = (f"(count by ({by}) ({valid(selector, selector, by)}) or on ({by}) "
                f"count by ({by}) ({valid(f'last_over_time({selector}[{GONE_WINDOW}])', selector, by)}))")
    fully_up = f"(min by ({by}) ({valid(selector, selector, by)}) == 1)"
    since = f"max_over_time(timestamp({fully_up})[$__range:$__interval]) * 1000"
    queries = {"A": per_reason(rows), "B": per_reason(replicas_up), "C": per_reason(replicas),
               "D": per_reason(since)}
    names = {"namespace": "Namespace", SVC: "Service", INST: "Release", CRIT: "Criticality", "reason": "Reason",
             "Value #A": "Status", "Value #B": "Replicas up", "Value #C": "Replicas",
             "Value #D": "Last fully up", **(renames or {})}
    order = list(names)
    return (gt.Panel().id(pid).title("Service issues").datasource(DS).grid_pos(dm.GridPos(**grid_pos))
            .interval("1m").max_data_points(1440)
            .description("Services with a replica down now (for over " + SETTLE + "): status, replicas up, "
                         "the last time all replicas were up, and the reason from the pod (kube-state-metrics, "
                         "where it watches the namespace).")
            .targets([query(q, ref=r, table=True) for r, q in queries.items()])
            .transformations([
                transform("merge", {}),
                transform("filterFieldsByName", {"include": {"names": order}}),
                transform("organize", {"indexByName": {n: i for i, n in enumerate(order)},
                                       "renameByName": names}),
                transform("sortBy", {"sort": [{"field": "Status", "desc": False}]})])
            .no_value("✅ All services fully up").align(cm.FieldTextAlignment.LEFT).filterable(True)
            .override_by_name("Status", [
                prop("mappings", STATUS_MAPPINGS),
                prop("custom.cellOptions", cm.TableColoredBackgroundCellOptions(
                    mode=cm.TableCellBackgroundDisplayMode.BASIC)),
                prop("custom.width", 250)])
            .override_by_name("Last fully up", [prop("unit", "dateTimeFromNow"),
                                                prop("noValue", "not in time range")])
            .override_by_name("Replicas up", [prop("custom.width", 100)])
            .override_by_name("Replicas", [prop("custom.width", 90)])
            .show_header(True).cell_height(cm.TableCellHeight.SM)
            .sort_by([gc.TableSortByFieldState().display_name("Status").desc(False)]))
