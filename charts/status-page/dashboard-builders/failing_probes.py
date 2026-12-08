"""'Failing probes' table panel, shared by the overview and team dashboards.

Lists every blackbox probe that is failing *now*, with the details needed to triage it.
"""

from grafana_foundation_sdk.builders import common as gc
from grafana_foundation_sdk.builders import table as gt
from grafana_foundation_sdk.models import common as cm
from grafana_foundation_sdk.models import dashboard as dm

from common import DS, in_env, probe_selector, probe_team, probes, prop, query, transform, value_mappings


def failing_probes_panel(pid, grid_pos, job_regex):
    def sel(metric):
        return probes(job_regex, metric=metric)

    fail = f"({sel('probe_success')} == 0)"

    def norm(expr):
        # probes without a criticality label count as customer
        return (f'max by (team, criticality, instance, job) (label_replace({probe_team(expr, "team")}, '
                f'"criticality", "customer", "criticality", ""))')

    def only_failing(expr):
        return norm(f"({expr}) and on (instance, job) {fail}")

    queries = {
        "A": norm(fail),
        "B": only_failing(sel("probe_http_status_code")),
        "C": only_failing(sel("probe_duration_seconds")),
        "D": only_failing(in_env(f"(1 - avg_over_time({probe_selector(job_regex)}[$__range])) * 100")),
        "E": only_failing(f"max_over_time(timestamp({sel('probe_success')} == 1)[$__range:$__interval]) * 1000"),
        "F": only_failing(sel("probe_failed_due_to_regex")),
    }
    status_text = {"0": "No response (timeout / refused)", "401": "401 Unauthorized",
                   "403": "403 Forbidden", "404": "404 Not Found", "500": "500 Server Error",
                   "502": "502 Bad Gateway", "503": "503 Unavailable", "504": "504 Gateway Timeout"}

    color_text = cm.TableColorTextCellOptions()
    red = {"mode": "fixed", "fixedColor": "red"}
    return (gt.Panel().id(pid).title("Failing probes").datasource(DS).grid_pos(dm.GridPos(**grid_pos))
            .interval("1m").max_data_points(1440)
            .description("Blackbox probes failing right now. Empty = all probes pass.")
            .targets([query(q, ref=r, table=True) for r, q in queries.items()])
            .transformations([
                transform("merge", {}),
                transform("organize", {
                    "excludeByName": {"Time": True, "Value #A": True},
                    "indexByName": {"team": 0, "criticality": 1, "instance": 2, "Value #B": 3, "Value #E": 4,
                                    "Value #D": 5, "Value #C": 6, "Value #F": 7, "job": 8},
                    "renameByName": {"team": "Team", "criticality": "Criticality", "instance": "URL",
                                     "job": "Probe job",
                                     "Value #B": "HTTP status", "Value #C": "Probe duration",
                                     "Value #D": "Failed % (time range)", "Value #E": "Last success",
                                     "Value #F": "Body check failed"}})])
            .no_value("✅ No failing probes").align(cm.FieldTextAlignment.LEFT).filterable(True)
            .override_by_name("HTTP status", [
                prop("custom.cellOptions", color_text), prop("color", red),
                prop("mappings", value_mappings({k: (v, None) for k, v in status_text.items()})),
                prop("custom.width", 200)])
            .override_by_name("Probe duration", [prop("unit", "s"), prop("decimals", 2)])
            .override_by_name("Failed % (time range)", [
                prop("unit", "percent"), prop("decimals", 1), prop("custom.cellOptions", color_text),
                prop("color", red)])
            .override_by_name("Last success", [prop("unit", "dateTimeFromNow"),
                                               prop("noValue", "not in time range")])
            .override_by_name("Body check failed", [
                prop("mappings", value_mappings({"0": ("no", None), "1": ("yes", "red")}))])
            .override_by_name("URL", [prop("custom.width", 330)])
            .override_by_name("Team", [prop("custom.width", 80)])
            .override_by_name("Criticality", [prop("custom.width", 95)])
            .show_header(True).cell_height(cm.TableCellHeight.SM)
            .sort_by([gc.TableSortByFieldState().display_name("Team").desc(False)]))
