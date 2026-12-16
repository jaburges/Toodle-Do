import datetime
import shutil
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import version  # noqa: E402


def test_repository_copies_match_version_file():
    assert version.problems() == []
    assert version.read() == (ROOT / "VERSION").read_text().strip()


@pytest.mark.parametrize("value", ["26.12.1", "27.1.1", "26.12.10", "30.9.2"])
def test_accepts_calendar_versions(value):
    version.parse(value)


@pytest.mark.parametrize("value", ["26.12", "2026.12.1", "26.13.1", "26.0.1", "26.12.0", "26.01.1", "v26.12.1"])
def test_rejects_other_formats(value):
    with pytest.raises(ValueError):
        version.parse(value)


@pytest.mark.parametrize(
    ("current", "today", "expected"),
    [
        ("26.12.1", "2026-12-31", "26.12.2"),
        ("26.12.2", "2027-01-02", "27.1.1"),
        ("27.1.1", "2027-03-15", "27.3.1"),
    ],
)
def test_next_version(current, today, expected):
    assert version.next_version(current, datetime.date.fromisoformat(today)) == expected


def test_next_version_refuses_going_back():
    with pytest.raises(ValueError):
        version.next_version("27.1.1", datetime.date(2026, 12, 31))


def test_windows_version_has_four_parts():
    assert version.windows("26.12.1") == "26.12.1.0"


def test_tag_must_match():
    assert version.problems(tag=f"v{version.read()}") == []
    assert version.problems(tag="v1.0.0")
    assert version.problems(tag=version.read())


def test_set_updates_every_copy(tmp_path):
    shutil.copy(ROOT / "VERSION", tmp_path / "VERSION")
    for path, _ in version.COPIES:
        (tmp_path / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(ROOT / path, tmp_path / path)
    version.write("27.1.1", tmp_path)
    assert version.read(tmp_path) == "27.1.1"
    assert version.problems(tmp_path) == []
    assert '<assemblyIdentity version="27.1.1.0"' in (tmp_path / "windows/ToodleDo/app.manifest").read_text()


def test_build_number_increases_with_runs_and_attempts():
    builds = [version.build_number("41", "1"), version.build_number("41", "2"), version.build_number("42", "1")]
    keys = [tuple(int(part) for part in build.split(".")) for build in builds]
    assert builds[0] == "41.1"
    assert keys == sorted(keys) and len(set(keys)) == 3


@pytest.mark.parametrize(("run", "attempt"), [("0", "1"), ("12", "0"), ("1.2", "1"), ("", "1"), ("-3", "1")])
def test_build_number_rejects_invalid_runs(run, attempt):
    with pytest.raises(ValueError):
        version.build_number(run, attempt)
