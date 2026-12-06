"""'Failing probes' table panel, shared by the overview and team dashboards.

Lists every blackbox probe that is failing *now*, with the details needed to triage it.
"""

from common import DS, probe_team, probes, target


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
        "D": only_failing(f"(1 - avg_over_time({sel('probe_success')}[$__range])) * 100"),
        "E": only_failing(f"max_over_time(timestamp({sel('probe_success')} == 1)[$__range:$__interval]) * 1000"),
        "F": only_failing(sel("probe_failed_due_to_regex")),
    }
    targets = [target(q, ref=r, fmt="table") for r, q in queries.items()]

    def override(name, props):
        return {"matcher": {"id": "byName", "options": name}, "properties": props}

    status_text = {"0": "No response (timeout / refused)", "401": "401 Unauthorized",
                   "403": "403 Forbidden", "404": "404 Not Found", "500": "500 Server Error",
                   "502": "502 Bad Gateway", "503": "503 Unavailable", "504": "504 Gateway Timeout"}

    return {
        "id": pid, "type": "table", "title": "Failing probes", "datasource": DS, "gridPos": grid_pos,
        "interval": "1m", "maxDataPoints": 1440,
        "description": "Blackbox probes failing right now. Empty = all probes pass.",
        "targets": targets,
        "transformations": [
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {
                "excludeByName": {"Time": True, "Value #A": True},
                "indexByName": {"team": 0, "criticality": 1, "instance": 2, "Value #B": 3, "Value #E": 4,
                                "Value #D": 5, "Value #C": 6, "Value #F": 7, "job": 8},
                "renameByName": {"team": "Team", "criticality": "Criticality", "instance": "URL",
                                 "job": "Probe job",
                                 "Value #B": "HTTP status", "Value #C": "Probe duration",
                                 "Value #D": "Failed % (time range)", "Value #E": "Last success",
                                 "Value #F": "Body check failed"}}},
        ],
        "fieldConfig": {
            "defaults": {"noValue": "✅ No failing probes", "custom": {"align": "left", "filterable": True}},
            "overrides": [
                override("HTTP status", [
                    {"id": "custom.cellOptions", "value": {"type": "color-text"}},
                    {"id": "color", "value": {"mode": "fixed", "fixedColor": "red"}},
                    {"id": "mappings", "value": [{"type": "value", "options": {
                        k: {"text": v, "index": i} for i, (k, v) in enumerate(status_text.items())}}]}]),
                override("Probe duration", [{"id": "unit", "value": "s"}, {"id": "decimals", "value": 2}]),
                override("Failed % (time range)", [
                    {"id": "unit", "value": "percent"}, {"id": "decimals", "value": 1},
                    {"id": "custom.cellOptions", "value": {"type": "color-text"}},
                    {"id": "color", "value": {"mode": "fixed", "fixedColor": "red"}}]),
                override("Last success", [{"id": "unit", "value": "dateTimeFromNow"},
                                          {"id": "noValue", "value": "not in time range"}]),
                override("Body check failed", [{"id": "mappings", "value": [{"type": "value", "options": {
                    "0": {"text": "no", "index": 0}, "1": {"text": "yes", "color": "red", "index": 1}}}]}]),
                override("URL", [{"id": "custom.width", "value": 330}]),
                override("Team", [{"id": "custom.width", "value": 80}]),
                override("Criticality", [{"id": "custom.width", "value": 95}]),
                override("HTTP status", [{"id": "custom.width", "value": 200}]),
            ]},
        "options": {"showHeader": True, "cellHeight": "sm",
                    "sortBy": [{"displayName": "Team", "desc": False}]},
    }
