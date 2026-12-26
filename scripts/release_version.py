"""Prepare the exact same version in each clean release job checkout."""
import argparse
from pathlib import Path
import re

VERSION = re.compile(r"^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$", re.M)
PUB = "app/pubspec.yaml"
TARGETS = {
    "installer/windows/installer.iss": '#define MyAppVersion "{}"',
    "core/cmd/singbox-core/service_windows.go": 'appVersionString  = "{}"',
    "app/lib/state/providers.dart": "return '{}';",
    "app/lib/features/settings/settings_view.dart": "value ?? '{}';",
}


def prepare(root, bump):
    pub = (root / PUB).read_text(encoding="utf-8")
    matches = VERSION.findall(pub)
    if len(matches) != 1:
        raise ValueError("Expected one numeric version+build")
    major, minor, patch, build = map(int, matches[0])
    old = f"{major}.{minor}.{patch}"
    version = f"{major}.{minor}.{patch + int(bump)}"
    build += int(bump)
    edits = {PUB: VERSION.sub(f"version: {version}+{build}", pub)}
    for path, template in TARGETS.items():
        text = (root / path).read_text(encoding="utf-8")
        if text.count(template.format(old)) != 1:
            raise ValueError(f"Version drift in {path}")
        edits[path] = text.replace(template.format(old), template.format(version))
    if bump:
        for path, text in edits.items():
            (root / path).write_text(text, encoding="utf-8", newline="\n")
    return version, build


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bump", action="store_true")
    args = parser.parse_args()
    version, build = prepare(Path("."), args.bump)
    print(f"version={version}\nbuild={build}")
