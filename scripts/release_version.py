"""Prepare the exact same version in each clean release job checkout."""
import argparse
from pathlib import Path
import re
import subprocess

VERSION = re.compile(r"^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$", re.M)
PUB = "app/pubspec.yaml"
TARGETS = {
    "installer/windows/installer.iss": '#define MyAppVersion "{}"',
    "core/cmd/singbox-core/service_windows.go": 'appVersionString  = "{}"',
    "app/lib/state/providers.dart": "return '{}';",
    "app/lib/features/settings/settings_view.dart": "value ?? '{}';",
}


def parse_version(text):
    matches = VERSION.findall(text)
    if len(matches) != 1:
        raise ValueError("Expected one numeric version+build")
    return tuple(map(int, matches[0]))


def next_release(root):
    """Use all numeric release tags, including version-only commits off main.

    A tag reserves a version even if upload/publication later fails. Never
    reuse it or infer a build number from the number of tags.
    """
    base = parse_version((root / PUB).read_text(encoding="utf-8"))
    versions = [base]

    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, text=True)

    for tag in git("tag", "--list", "v*").splitlines():
        match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag)
        if not match:
            continue
        tagged = parse_version(git("show", f"refs/tags/{tag}:{PUB}"))
        if tagged[:3] != tuple(map(int, match.groups())):
            raise ValueError(f"Version metadata does not match tag {tag}")
        versions.append(tagged)
    major, minor, patch = max(v[:3] for v in versions)
    return (major, minor, patch + 1, max(v[3] for v in versions) + 1)


def prepare(root, bump=False, target=None):
    pub = (root / PUB).read_text(encoding="utf-8")
    major, minor, patch, build = parse_version(pub)
    old = f"{major}.{minor}.{patch}"
    if target is not None:
        if bump:
            raise ValueError("Choose either a bump or an explicit version")
        if target[:3] <= (major, minor, patch) or target[3] <= build:
            raise ValueError("Release version and build must increase")
        major, minor, patch, build = target
    else:
        patch += int(bump)
        build += int(bump)
    version = f"{major}.{minor}.{patch}"
    edits = {PUB: VERSION.sub(f"version: {version}+{build}", pub)}
    for path, template in TARGETS.items():
        text = (root / path).read_text(encoding="utf-8")
        if text.count(template.format(old)) != 1:
            raise ValueError(f"Version drift in {path}")
        edits[path] = text.replace(template.format(old), template.format(version))
    if bump or target is not None:
        for path, text in edits.items():
            (root / path).write_text(text, encoding="utf-8", newline="\n")
    return version, build


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    options = parser.add_mutually_exclusive_group()
    options.add_argument("--bump", action="store_true")
    options.add_argument("--next-tag", action="store_true",
                         help="Prepare next version using all fetched release tags")
    options.add_argument("--set-version", metavar="VERSION+BUILD",
                         help="Apply the exact identity selected by the release job")
    args = parser.parse_args()
    root = Path(".")
    target = None
    if args.next_tag:
        target = next_release(root)
    elif args.set_version:
        target = parse_version("version: " + args.set_version)
    version, build = prepare(root, args.bump, target)
    print(f"version={version}\nbuild={build}")
