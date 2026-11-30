#!/usr/bin/env python3
"""Alerting provisioning guard, run by the Grafana alerts sidecar (k8s-sidecar SCRIPT).

k8s-sidecar copies every labelled ConfigMap from the watched namespaces into one folder (FOLDER),
then runs this script, then calls Grafana's alerting reload. Grafana reads every file in that
folder in one pass (Grafana 13.2.5, pkg/services/provisioning/alerting):

- Any file may hold contactPoints, policies, resetPolicies, templates, muteTimes and their delete
  lists. These change alerting for every team: each `policies` entry replaces the whole
  notification policy tree, and `resetPolicies` resets it to the default receiver.
- One file that fails to parse or map, or a rule that fails validation, stops the reload for
  every team.
- Every string except rule annotations and query models goes through env and file expansion
  (`$VAR`, `${VAR}`, `$__env{...}`, `$__file{...}`). A rule title or label could then show the
  webhook URLs, the admin password or the service account token in the UI and in notifications.

So only the chart's own files, listed in `trusted-files` (rendered by the chart), are left as they
are. Every other file must hold only apiVersion, groups and deleteRules, pass the checks Grafana
does when it maps and stores rules, and use no expansion. A file that doesn't is removed, and the
reason is logged to the sidecar's log. The sidecar runs with IGNORE_ALREADY_PROCESSED, so it
writes a removed file again only when its ConfigMap changes; this script then checks it again.

The script never prints file contents, only file names, field paths and the reason.

Exit codes: 0 when it ran (files may have been removed); 1 when it couldn't run safely (no
trusted list, or UNIQUE_FILENAMES is off), in which case it removes nothing. k8s-sidecar logs a
failed script and still calls the reload.

Settings (env): FOLDER (set by the sidecar), UNIQUE_FILENAMES (must be "true"),
GUARD_TRUSTED_FILES (default: trusted-files next to this script), GUARD_LOG (default: the sidecar's
stdout, /proc/1/fd/1, because the sidecar logs a script's own output only at DEBUG level).
"""
import json
import os
import re
import shutil
import sys
from datetime import datetime, timezone

import yaml

FOLDER = os.environ.get("FOLDER", "/etc/grafana/provisioning/alerting")
TRUSTED_FILES = os.environ.get(
    "GUARD_TRUSTED_FILES", os.path.join(os.path.dirname(os.path.abspath(__file__)), "trusted-files")
)
LOG_PATH = os.environ.get("GUARD_LOG", "/proc/1/fd/1")

# Grafana skips other suffixes (with a warning), so those files are left alone.
GRAFANA_SUFFIXES = (".yaml", ".yml", ".json")
ALLOWED_KEYS = {"apiVersion", "groups", "deleteRules"}
# util.ValidateUID: 1-40 characters, letters, digits, '-' and '_'.
UID_RE = re.compile(r"^[A-Za-z0-9_-]{1,40}$")
# Prometheus model.ParseDuration, which Grafana uses for interval, for, keepFiringFor and the
# notification_settings timings.
DURATION_RE = re.compile(
    r"^(?:([0-9]+)y)?(?:([0-9]+)w)?(?:([0-9]+)d)?(?:([0-9]+)h)?(?:([0-9]+)m)?(?:([0-9]+)s)?(?:([0-9]+)ms)?$"
)
DURATION_SECONDS = (365 * 86400, 7 * 86400, 86400, 3600, 60, 1, 0.001)
# Grafana's default [unified_alerting] base_interval; a group interval must be a multiple of it.
BASE_INTERVAL_SECONDS = 10
NO_DATA_STATES = {"Alerting", "NoData", "OK", "KeepLast"}
EXEC_ERR_STATES = {"Alerting", "Error", "OK", "KeepLast"}


def log(level, msg):
    line = json.dumps({"time": datetime.now(timezone.utc).isoformat(), "level": level, "msg": msg})
    try:
        with open(LOG_PATH, "a") as out:
            out.write(line + "\n")
    except OSError:
        print(line, file=sys.stderr)


class Invalid(Exception):
    """The file must be removed; the message says why (no file contents)."""


class _UniqueKeyLoader(yaml.SafeLoader):
    """SafeLoader that rejects duplicate keys, as Grafana's YAML parser (yaml.v3) does."""

    def construct_mapping(self, node, deep=False):
        if isinstance(node, yaml.MappingNode):
            seen = set()
            for key_node, _ in node.value:
                if key_node.tag == "tag:yaml.org,2002:merge":
                    continue
                key = self.construct_object(key_node, deep=True)
                try:
                    duplicate = key in seen
                except TypeError:
                    raise Invalid(f"line {key_node.start_mark.line + 1}: unsupported mapping key")
                if duplicate:
                    raise Invalid(f"line {key_node.start_mark.line + 1}: duplicate key {key!r}")
                seen.add(key)
        return super().construct_mapping(node, deep=deep)


def is_scalar(value):
    return not isinstance(value, (dict, list))


def text(value):
    """Grafana reads these fields as strings; YAML may give an int or a bool."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


def seconds(value, where):
    s = text(value)
    if s == "0":
        return 0
    m = DURATION_RE.match(s)
    if not s or not m:
        raise Invalid(f"{where}: {s!r} is not a duration (e.g. 1m, 1h30m)")
    return sum(int(n) * unit for n, unit in zip(m.groups(), DURATION_SECONDS) if n)


def optional_duration(obj, key, where):
    if text(obj.get(key)) != "":
        seconds(obj[key], f"{where}.{key}")


def need_mapping(value, where):
    if not isinstance(value, dict):
        raise Invalid(f"{where} must be a mapping")
    return value


def need_list(value, where):
    if value is None:
        return []
    if not isinstance(value, list):
        raise Invalid(f"{where} must be a list")
    return value


def check_org(obj, where):
    if obj.get("orgId") not in (None, "", 1, "1"):
        raise Invalid(f"{where}.orgId must be 1 (the only org)")


def check_uid(value, where):
    uid = text(value)
    if not UID_RE.match(uid):
        raise Invalid(f"{where}: uid must be 1-40 letters, digits, '-' or '_'")
    return uid


def check_string_map(value, where):
    if value is None:
        return
    for key, item in need_mapping(value, where).items():
        if not is_scalar(item):
            raise Invalid(f"{where}.{key} must be a string")


def check_expansion(value, path, skip):
    """Reject `$` outside rule annotations and query models: Grafana expands it ($$ is a literal $)."""
    if path in skip:
        return
    if isinstance(value, dict):
        for key, item in value.items():
            check_expansion(item, path + (str(key),), skip)
    elif isinstance(value, list):
        for i, item in enumerate(value):
            check_expansion(item, path + (str(i),), skip)
    elif isinstance(value, str) and "$" in value.replace("$$", ""):
        raise Invalid(
            f"{'.'.join(path)}: '$' here is expanded by Grafana from its environment or files; "
            "use '$$' for a literal '$'"
        )


def check_rule(rule, where):
    need_mapping(rule, where)
    if text(rule.get("title")).strip() == "":
        raise Invalid(f"{where}: no title")
    uid = check_uid(rule.get("uid"), where)
    for key in ("for", "keepFiringFor"):
        optional_duration(rule, key, where)
    evals = rule.get("missing_series_evals_to_resolve")
    if evals is not None and (not isinstance(evals, int) or isinstance(evals, bool) or evals < 0):
        raise Invalid(f"{where}.missing_series_evals_to_resolve must be a whole number >= 0")
    if text(rule.get("noDataState")).strip() not in NO_DATA_STATES | {""}:
        raise Invalid(f"{where}.noDataState must be one of {sorted(NO_DATA_STATES)}")
    if text(rule.get("execErrState")).strip() not in EXEC_ERR_STATES | {""}:
        raise Invalid(f"{where}.execErrState must be one of {sorted(EXEC_ERR_STATES)}")
    check_string_map(rule.get("labels"), f"{where}.labels")
    check_string_map(rule.get("annotations"), f"{where}.annotations")

    data = need_list(rule.get("data"), f"{where}.data")
    if not data:
        raise Invalid(f"{where}: no data (queries)")
    ref_ids = []
    for j, query in enumerate(data):
        need_mapping(query, f"{where}.data[{j}]")
        if "model" in query:
            need_mapping(query["model"], f"{where}.data[{j}].model")
        if "relativeTimeRange" in query:
            need_mapping(query["relativeTimeRange"], f"{where}.data[{j}].relativeTimeRange")
        ref_ids.append(text(query.get("refId")))

    record = rule.get("record")
    if record is not None:
        need_mapping(record, f"{where}.record")
    condition = text(rule.get("condition"))
    if record is None and condition == "":
        raise Invalid(f"{where}: no condition")
    if condition and condition not in ref_ids:
        raise Invalid(f"{where}: condition {condition!r} is not the refId of one of its queries")

    settings = rule.get("notification_settings")
    if settings is not None:
        need_mapping(settings, f"{where}.notification_settings")
        if text(settings.get("receiver")).strip() == "":
            raise Invalid(f"{where}.notification_settings.receiver must not be empty")
        for key in ("group_wait", "group_interval", "repeat_interval"):
            optional_duration(settings, key, f"{where}.notification_settings")
    return uid


def check_document(doc):
    """Return the rule UIDs the file provisions; raise Invalid if it must be removed."""
    if doc is None:
        return []  # an empty file: Grafana skips it
    need_mapping(doc, "the file")
    extra = sorted(str(k) for k in doc if k not in ALLOWED_KEYS)
    if extra:
        raise Invalid(
            f"keys {extra} are not allowed here; team files may only hold "
            f"{sorted(ALLOWED_KEYS)} (contact points, policies and templates come from the grafana chart)"
        )
    if doc.get("apiVersion") not in (None, 1, "1"):
        raise Invalid("apiVersion must be 1")

    uids = []
    skip = set()
    for i, group in enumerate(need_list(doc.get("groups"), "groups")):
        where = f"groups[{i}]"
        need_mapping(group, where)
        if text(group.get("name")).strip() == "":
            raise Invalid(f"{where}: no name")
        folder = text(group.get("folder"))
        if any(part.strip() == "" for part in folder.split("/")):
            raise Invalid(f"{where}.folder must be a folder path such as <team>/<component>")
        check_org(group, where)
        interval = seconds(group.get("interval"), f"{where}.interval")
        if int(interval) <= 0 or int(interval) % BASE_INTERVAL_SECONDS:
            raise Invalid(f"{where}.interval must be a non-zero multiple of {BASE_INTERVAL_SECONDS}s")
        for j, rule in enumerate(need_list(group.get("rules"), f"{where}.rules")):
            uids.append(check_rule(rule, f"{where}.rules[{j}]"))
            skip.add(("groups", str(i), "rules", str(j), "annotations"))
            for k in range(len(rule.get("data") or [])):
                skip.add(("groups", str(i), "rules", str(j), "data", str(k), "model"))

    for i, item in enumerate(need_list(doc.get("deleteRules"), "deleteRules")):
        where = f"deleteRules[{i}]"
        need_mapping(item, where)
        check_uid(item.get("uid"), where)
        check_org(item, where)

    check_expansion(doc, (), skip)
    return uids


def reject_anchors(content):
    """Reject YAML anchors and aliases before the file is loaded.

    A small file of nested aliases (an alias bomb) grows to billions of nodes when loaded: this
    script would hang the sidecar's watchers (there's no script timeout), and Grafana's yaml.v3
    rejects it ("excessive aliasing"), which stops the reload for every team. The parser's events
    are read one by one, without building the document.
    """
    for event in yaml.parse(content, Loader=yaml.SafeLoader):
        if isinstance(event, yaml.AliasEvent) or getattr(event, "anchor", None):
            raise Invalid(f"line {event.start_mark.line + 1}: YAML anchors and aliases are not allowed")


def check_file(path):
    try:
        with open(path, encoding="utf-8") as f:
            content = f.read()
    except UnicodeDecodeError:
        raise Invalid("not UTF-8 text")
    try:
        reject_anchors(content)
        doc = yaml.load(content, Loader=_UniqueKeyLoader)  # noqa: S506 (SafeLoader subclass)
    except yaml.MarkedYAMLError as e:
        mark = e.problem_mark
        at = f"line {mark.line + 1}, column {mark.column + 1}: " if mark else ""
        raise Invalid(f"not valid YAML: {at}{e.problem}")
    except yaml.YAMLError as e:
        raise Invalid(f"not valid YAML: {e.__class__.__name__}")
    return check_document(doc)


def remove(path):
    """Remove the entry; return None, or why it couldn't be removed."""
    try:
        if os.path.isdir(path) and not os.path.islink(path):
            shutil.rmtree(path)
        else:
            os.remove(path)
    except FileNotFoundError:
        pass  # removed by the sidecar process of another namespace
    except OSError as e:
        return e.strerror or e.__class__.__name__
    return None


def main():
    if os.environ.get("UNIQUE_FILENAMES", "").lower() != "true":
        log("ERROR", "provisioning-guard: UNIQUE_FILENAMES is not true, so the chart's files can't be "
                     "told apart from other files; nothing checked")
        return 1
    try:
        with open(TRUSTED_FILES, encoding="utf-8") as f:
            trusted = {line.strip() for line in f if line.strip()}
    except OSError as e:
        log("ERROR", f"provisioning-guard: can't read the trusted file list {TRUSTED_FILES}: {e.strerror}; "
                     "nothing checked")
        return 1

    kept, removed, failed, owners = 0, 0, 0, {}
    for name in sorted(os.listdir(FOLDER)):
        path = os.path.join(FOLDER, name)
        if name in trusted or not name.endswith(GRAFANA_SUFFIXES):
            continue
        try:
            if os.path.islink(path) or not os.path.isfile(path):
                raise Invalid("not a regular file")
            uids = check_file(path)
        except FileNotFoundError:
            continue  # removed by the sidecar process of another namespace
        except Invalid as e:
            reason = str(e)
        except Exception as e:  # fail closed: an unchecked file could block the reload
            reason = f"the guard could not check it ({e.__class__.__name__})"
        else:
            kept += 1
            for uid in uids:
                owners.setdefault(uid, []).append(name)
            continue
        error = remove(path)
        if error:  # go on with the other files
            failed += 1
            log("ERROR", f"provisioning-guard: could not remove {name} ({error}), so Grafana will still read it: {reason}")
            continue
        removed += 1
        log("WARNING", f"provisioning-guard: removed {name}: {reason}")

    for uid, names in sorted(owners.items()):
        if len(names) > 1:
            log("WARNING", f"provisioning-guard: rule uid {uid!r} is in {len(names)} files ({', '.join(names)}); "
                           "the last one Grafana reads wins")
    summary = f"provisioning-guard: checked {kept + removed + failed} team files, kept {kept}, removed {removed}"
    log("INFO", summary + (f", could not remove {failed}" if failed else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
