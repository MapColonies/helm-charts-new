"""'Service issues' table panel, shared by the overview and team dashboards.

One row per service with a replica down now: its status, replicas up, since when, and why."""

from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm

from common import (CRIT, DS, GONE_WINDOW, INST, OPERATIONAL, SETTLE, STATUS_MAPPINGS, SVC, counted, gone, prop, query, raw,
                    svc_status, transform)

# Pod details come from kube-state-metrics, where it watches the namespace; the up target is the pod.
POD = 'label_replace({metric}, "instance", "$1", "pod", "(.+)")'
WAITING = f'max by (namespace, instance, reason) ({POD.format(metric="kube_pod_container_status_waiting_reason > 0")})'
READY = f'min by (namespace, instance) ({POD.format(metric="kube_pod_container_status_ready")})'


def reason(expr, text):
    return f'label_replace({expr}, "reason", "{text}", "", "")'


def service_issues_panel(pid, grid_pos, selector, by, present=None, renames=None):
    """`selector`: the up selector of the services shown, `by`: a service's labels (with namespace)."""
    # rows: services not fully up; an Operational one shows as "replicas down"
    rows = f"({svc_status(selector, by, present, reduced=True)} < {OPERATIONAL - 0.01})"
    down = f"({raw(f'max_over_time({selector}[{SETTLE}])')} == 0)"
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

    replicas_up = counted(f"(sum by ({by}) ({raw(selector)}) or on ({by}) (0 * {gone(selector, by, present)}))",
                          selector, by)
    replicas = counted(f"(count by ({by}) ({raw(selector)}) or on ({by}) "
                       f"count by ({by}) ({raw(f'last_over_time({selector}[{GONE_WINDOW}])')}))", selector, by)
    fully_up = f"(min by ({by}) ({raw(selector)}) == 1)"
    since = counted(f"(max_over_time(timestamp({fully_up})[$__range:$__interval]) * 1000)", selector, by)
    queries = {"A": per_reason(rows), "B": per_reason(replicas_up), "C": per_reason(replicas),
               "D": per_reason(since)}
    names = {"namespace": "Namespace", SVC: "Service", INST: "Release", CRIT: "Criticality", "reason": "Reason",
             "Value #A": "Status", "Value #B": "Replicas up", "Value #C": "Replicas",
             "Value #D": "Last fully up", **(renames or {})}
    order = list(names)
    return (gt.Panel().id(pid).title("Service issues").datasource(DS).grid_pos(dm.GridPos(**grid_pos))
            # "Last fully up" checks every $__interval of the time range: 5m keeps it cheap (288 steps at 24h)
            .interval("5m").max_data_points(1440)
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
