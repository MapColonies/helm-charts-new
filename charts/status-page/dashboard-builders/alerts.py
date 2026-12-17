"""Firing alerts: one row per firing alert instance, with what it fires on and for how long.

ALERTS has every label of the alert (the rule's and the series'), so it shows which service, release,
and target (URL, host:port, pod) the alert is about. It has no annotations (summary,
description): the Alert column links to the rule in Grafana's alerting page, which shows them.
"""
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm

from common import DS, INST, SVC, prop, query, thresholds, transform, value_mappings

# alerts without a namespace show in every environment, like the Firing alerts table
FIRING = 'ALERTS{alertstate="firing", namespace=~"$environment|"}'
DAY = 86400
# Labels some rules add that tell what exactly fires (e.g. "Storage · MinIO Storage Service App Metrics",
# "loki.process.limit_time · too_old"), joined into one Details column, the ones an alert lacks left out.
DETAIL_LABELS = ["scope", "target_name", "name", "component_id", "reason"]
SEP = " · "


def first_of(expr, dst, labels):
    """expr with a `dst` label: the first of `labels` the alert has (e.g. the mclabels service name, else
    the rule's service label)."""
    joined = f'label_join({expr}, "{dst}", ";", ' + ", ".join(f'"{l}"' for l in labels) + ")"
    return f'label_replace({joined}, "{dst}", "$1", "{dst}", ";*([^;]*).*")'


def with_details(expr):
    """expr with a details label: DETAIL_LABELS joined with SEP. Each step joins the next label and trims
    the separator a missing label leaves at either end."""
    # the Service and Target columns: what an alert identifies them with differs by rule (a scraped
    # service has mclabels and an instance, a probe rule a service label and the probed URL, a
    # kube-state-metrics rule the pod)
    expr = first_of(first_of(expr, "shown_service", [SVC, "service"]), "shown_target", ["instance", "pod"])
    for label in DETAIL_LABELS:
        expr = (f'label_replace(label_join({expr}, "details", "{SEP}", "details", "{label}"), '
                f'"details", "$1", "details", "(?:{SEP})?(.*?)(?:{SEP})?")')
    return expr


# ALERTS_FOR_STATE: when the alert became active (its condition true, the for: period included)
SINCE = with_details(f'ALERTS_FOR_STATE * 1000 and ignoring (alertstate) {FIRING}')
FOR = with_details(f'time() - ALERTS_FOR_STATE and ignoring (alertstate) {FIRING}')

# (field, column title), in order; fields an alert doesn't have stay empty
COLUMNS = [("severity", "Severity"), ("alertname", "Alert"), ("impact", "Impact"), ("alert_team", "Team"),
           ("namespace", "Namespace"), ("shown_service", "Service"), (INST, "Release"), ("shown_target", "Target"),
           ("details", "Details"), ("Value #B", "Firing for"), ("Value #A", "Since")]


def firing_alerts_panel(pid, grid_pos, severity_colors):
    return (
        gt.Panel().id(pid).title("Firing alerts").datasource(DS).grid_pos(dm.GridPos(**grid_pos))
        .description("One row per firing alert: what it breaks (the rule's impact label), the team, the service "
                     "and target it fires on, and for how long (orange after a day, red after a week). Click an "
                     "alert for its rule: summary, description and query.")
        .targets([query(SINCE, ref="A", table=True), query(FOR, ref="B", table=True)])
        .transformations([
            transform("merge", {}),
            transform("filterFieldsByName", {"include": {"names": [f for f, _ in COLUMNS]}}),
            transform("organize", {"renameByName": dict(COLUMNS),
                                   "indexByName": {f: i for i, (f, _) in enumerate(COLUMNS)}}),
            transform("sortBy", {"sort": [{"field": "Firing for", "desc": True}]})])
        .align(cm.FieldTextAlignment.LEFT).filterable(True).show_header(True).no_value("No firing alerts")
        .cell_height(cm.TableCellHeight.SM)
        # an alert without a label leaves its cell "—"; "No firing alerts" (the panel default) is for an
        # empty table only
        .override_by_field_type("string", [prop("noValue", "—")])
        .override_by_name("Severity", [
            prop("custom.cellOptions", cm.TableColorTextCellOptions()), prop("custom.width", 90),
            prop("mappings", value_mappings({s: (None, c) for s, c in severity_colors.items()}))])
        .override_by_name("Alert", [
            prop("custom.width", 220),
            prop("links", [{"title": "Open the alert rule (summary, description, query)",
                            "url": "/alerting/list?search=${__value.raw}"}])])
        .override_by_name("Impact", [
            prop("custom.cellOptions", cm.TableAutoCellOptions(wrap_text=True)), prop("custom.minWidth", 280)])
        .override_by_name("Target", [prop("custom.cellOptions", cm.TableAutoCellOptions(wrap_text=True))])
        .override_by_name("Details", [prop("custom.cellOptions", cm.TableAutoCellOptions(wrap_text=True))])
        .override_by_name("Firing for", [
            prop("unit", "dtdurations"), prop("custom.width", 160),
            prop("thresholds", thresholds("green", (DAY, "orange"), (7 * DAY, "red")).build()),
            prop("custom.cellOptions", cm.TableColoredBackgroundCellOptions(
                mode=cm.TableCellBackgroundDisplayMode.BASIC))])
        .override_by_name("Since", [prop("unit", "dateTimeAsLocalNoDateIfToday"), prop("custom.width", 150)]))
