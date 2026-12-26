"""Resolve a release request on main without accepting artifacts from another run."""
import json
import os
from pathlib import Path
import subprocess


def release_channel(env, event, get_pulls):
    if env["GITHUB_REF"] != "refs/heads/main":
        return None
    if env["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        return "beta" if env.get("MANUAL_BETA") == "true" else "stable"
    run = event.get("workflow_run") or {}
    repo, sha = env["GITHUB_REPOSITORY"], env["GITHUB_SHA"]
    if not (
        env["GITHUB_EVENT_NAME"] == "workflow_run"
        and event.get("action") == "completed"
        and run.get("path") == ".github/workflows/build.yml"
        and run.get("event") == "push"
        and run.get("conclusion") == "success"
        and run.get("head_branch") == "main"
        and run.get("head_sha") == sha
        and (run.get("head_repository") or {}).get("full_name") == repo
    ):
        return None

    matches = [
        pr for pr in get_pulls(repo, sha)
        if pr.get("merged_at") and pr.get("merge_commit_sha") == sha
        and pr["base"]["ref"] == "main" and pr["base"]["repo"]["full_name"] == repo
        and (pr["head"]["repo"] or {}).get("full_name") == repo
    ]
    if not matches:
        return None
    if len(matches) != 1:
        raise ValueError("Multiple matching merges")
    pr = matches[0]
    labels = {item["name"].lower() for item in pr["labels"]} & {"release", "release-beta"}
    if len(labels) > 1:
        raise ValueError("Choose exactly one release label")
    if not labels:
        return None
    print(f"Verified merged PR #{pr['number']} at {sha}")
    return "beta" if "release-beta" in labels else "stable"


def associated_pulls(repo, sha):
    raw = subprocess.check_output(
        ["gh", "api", f"repos/{repo}/commits/{sha}/pulls?per_page=100"], timeout=45
    )
    return json.loads(raw)


if __name__ == "__main__":
    payload = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    channel = release_channel(os.environ, payload, associated_pulls)
    if channel:
        print(f"Selected {channel}")
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"channel={channel}", file=out)
    else:
        print("No eligible release request for this commit. Skipping signing and publication.")
