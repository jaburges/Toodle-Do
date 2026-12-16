#!/usr/bin/env python3
"""Client release version, kept in the repository's VERSION file.

Versions are calendar based, like Home Assistant: YY.MM.N, where N counts the
releases in that month (26.12.1, 26.12.2, then 27.1.1). Tags are `v` + version.

  python3 scripts/version.py              print the version
  python3 scripts/version.py check [TAG]  verify every copy (and TAG, if given)
  python3 scripts/version.py next [DATE]  print the next version (DATE: YYYY-MM-DD)
  python3 scripts/version.py set VERSION  write VERSION and every copy
  python3 scripts/version.py windows      print the 4-part Windows/MSIX version
  python3 scripts/version.py build RUN ATTEMPT
                                          print the App Store build number (CFBundleVersion)
"""

import datetime
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VERSION_FILE = ROOT / "VERSION"
PATTERN = re.compile(r"(0|[1-9][0-9]?)\.(1[0-2]|[1-9])\.([1-9][0-9]*)")

# Copies that tools read directly. Windows assemblies read VERSION through
# windows/Directory.Build.props at build time.
COPIES = [
    (Path("Apple/project.yml"), r'(MARKETING_VERSION: ")([^"]*)(")'),
    (Path("Apple/project.yml"), r'(CURRENT_PROJECT_VERSION: ")([^"]*)(")'),
    (Path("Apple/ToodleDo.xcodeproj/project.pbxproj"), r"(MARKETING_VERSION = )([^;]*)(;)"),
    (Path("Apple/ToodleDo.xcodeproj/project.pbxproj"), r"(CURRENT_PROJECT_VERSION = )([^;]*)(;)"),
    (Path("windows/ToodleDo/app.manifest"), r'(<assemblyIdentity version=")([^"]*)(")'),
]


def parse(version: str) -> tuple[int, int, int]:
    match = PATTERN.fullmatch(version)
    if not match:
        raise ValueError(f"{version!r} is not a YY.MM.N calendar version, e.g. 26.12.1")
    return int(match[1]), int(match[2]), int(match[3])


def windows(version: str) -> str:
    """MSIX and assembly versions need four parts."""
    parse(version)
    return version + ".0"


def build_number(run: str, attempt: str = "1") -> str:
    """App Store Connect needs a higher CFBundleVersion for every upload of the app,
    across versions on macOS. GitHub's run number only grows within a workflow, and
    the attempt grows when that run is re-run."""
    if not all(re.fullmatch(r"[1-9][0-9]{0,8}", value) for value in (run, attempt)):
        raise ValueError(f"run {run!r} and attempt {attempt!r} must be positive integers")
    return f"{run}.{attempt}"


def expected(path: Path, version: str) -> str:
    return windows(version) if path.suffix == ".manifest" else version


def next_version(current: str, today: datetime.date) -> str:
    year, month, number = parse(current)
    if (year, month) == (today.year % 100, today.month):
        return f"{year}.{month}.{number + 1}"
    if (today.year % 100, today.month) < (year, month):
        raise ValueError(f"{today} is before the current release {current}")
    return f"{today.year % 100}.{today.month}.1"


def read(root: Path = ROOT) -> str:
    version = (root / "VERSION").read_text().strip()
    parse(version)
    return version


def problems(root: Path = ROOT, tag: str | None = None) -> list[str]:
    version = read(root)
    found = []
    for path, pattern in COPIES:
        values = re.findall(pattern, (root / path).read_text())
        want = expected(path, version)
        if not values:
            found.append(f"{path}: no match for {pattern}")
        found += [f"{path}: {value[1]} != {want}" for value in values if value[1] != want]
    if tag is not None and tag != f"v{version}":
        found.append(f"tag {tag} != v{version}; set VERSION and merge before tagging")
    return found


def write(version: str, root: Path = ROOT) -> None:
    parse(version)
    (root / "VERSION").write_text(version + "\n")
    for path, pattern in COPIES:
        file = root / path
        text, count = re.subn(pattern, lambda m: m[1] + expected(path, version) + m[3], file.read_text())
        if not count:
            raise ValueError(f"{path}: no match for {pattern}")
        file.write_text(text)


def main(args: list[str]) -> int:
    match args:
        case []:
            print(read())
        case ["check", *tag] if len(tag) <= 1:
            found = problems(tag=tag[0] if tag else None)
            for problem in found:
                print(problem, file=sys.stderr)
            if found:
                return 1
            print(read())
        case ["next", *day] if len(day) <= 1:
            today = datetime.date.fromisoformat(day[0]) if day else datetime.date.today()
            print(next_version(read(), today))
        case ["set", version]:
            write(version)
            print(version)
        case ["windows"]:
            print(windows(read()))
        case ["build", run, attempt]:
            print(build_number(run, attempt))
        case _:
            print(__doc__, file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
