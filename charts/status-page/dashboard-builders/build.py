"""Write the status page dashboards to ../files/dashboards/.

    python3 build.py

Two dashboards: the overview (status-overview.json) and the team dashboard (status-team.json),
where the team is a variable. Teams and namespaces come from the labels on `up`, so a new team or
site needs no change here. The dashboards are built with the Grafana Foundation SDK (pip install -r
requirements.txt, Python 3.11+). Edit the builders, not the JSON; tests/dashboards.sh fails when the
JSON is not what the builders write.
"""
import json
import os
import shutil
import sys

from grafana_foundation_sdk.cog.encoder import JSONEncoder

from common import OVERVIEW_UID, TEAM_UID
from overview import DASH as OVERVIEW
from team import team_dashboard


def dashboards():
    return {f"{OVERVIEW_UID}.json": OVERVIEW, f"{TEAM_UID}.json": team_dashboard()}


def write(directory):
    # start clean, so a dashboard that was removed from the builders doesn't stay behind
    shutil.rmtree(directory, ignore_errors=True)
    os.makedirs(directory)
    for name, dash in dashboards().items():
        with open(os.path.join(directory, name), "w") as f:
            json.dump(dash.build(), f, cls=JSONEncoder, indent=2, ensure_ascii=False)
            f.write("\n")


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    write(sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "files", "dashboards"))
