"""Write the status page dashboards to ../files/dashboards/.

    python3 build.py

One dashboard per team in TEAMS (status-<team>.json, uid status-<team>) and the overview
(status-overview.json). Edit the builders, not the JSON; tests/dashboards.sh fails when the
JSON is not what the builders write.
"""
import json
import os
import sys

from common import team_uid
from overview import DASH as OVERVIEW
from team import team_dashboard

# mclabels owners (labels-and-annotations owner enum). A new team: add it here and rebuild.
TEAMS = ["3d", "automation", "common", "dem", "infra", "raster", "vector"]


def dashboards():
    out = {"status-overview.json": OVERVIEW}
    for team in TEAMS:
        out[f"{team_uid(team)}.json"] = team_dashboard(team)
    return out


def write(directory):
    os.makedirs(directory, exist_ok=True)
    for name, dash in dashboards().items():
        with open(os.path.join(directory, name), "w") as f:
            json.dump(dash, f, indent=2, ensure_ascii=False)
            f.write("\n")


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    write(sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "files", "dashboards"))
