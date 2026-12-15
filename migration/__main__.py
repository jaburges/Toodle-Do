"""Run from the repository root with python -m migration."""

import argparse
import json
import os
import sys
from pathlib import Path

from .graph import capture
from .mapping import preview
from .transfer import private_output, transfer, undo
from .transport import Destination


def parser():
    cli = argparse.ArgumentParser(description="One-way Microsoft To Do migration")
    commands = cli.add_subparsers(dest="command", required=True)
    capture_cmd = commands.add_parser("capture", help="Device login, write a new local JSON archive")
    capture_cmd.add_argument("archive", type=Path)
    capture_cmd.add_argument("--account", choices=("personal", "work"), required=True)
    capture_cmd.add_argument("--client-id", default=os.getenv("MS_CLIENT_ID"))
    show = commands.add_parser("preview", help="Validate and preview an archive offline")
    load = commands.add_parser("import", help="Preview locally, compare, or apply a snapshot")
    revert = commands.add_parser("undo", help="Review or undo one receipt journal")
    for cmd in (show, load):
        cmd.add_argument("archive", type=Path)
    for cmd in (show, load, capture_cmd):
        cmd.add_argument("--midnight-timed", action="store_true",
                         help="Treat midnight due timestamps as timed, not inferred all-day")
    for cmd in (load, revert):
        cmd.add_argument("--server", required=cmd is revert, help="Toodle-Do base URL without /v1")
        cmd.add_argument("--apply", action="store_true", help="Allow destination writes")
    load.add_argument("--journal", type=Path, help="New receipt file; required for --apply")
    load.add_argument("--allow-moves", action="store_true", help="Create possible moves as new tasks")
    revert.add_argument("journal", type=Path)
    return cli


def main(argv=None):
    args = parser().parse_args(argv)
    try:
        destination = None
        if args.command == "import":
            if args.apply and not (args.server and args.journal):
                raise ValueError("Applying requires both --server and --journal")
            if not args.apply and (args.journal or args.allow_moves):
                raise ValueError("--journal and --allow-moves require --apply")
        if args.command == "undo":
            destination = Destination(args.server, os.getenv("TOODLE_TOKEN"))
            report = undo(args.journal, destination, args.apply)
        else:
            if args.command == "capture":
                if args.archive.exists():
                    raise ValueError("Archive already exists; choose a new path")
                archive = capture(args.client_id, args.account)
                # Preserve source data even when mapping needs human review.
                with private_output(args.archive) as stream:
                    json.dump(archive, stream, ensure_ascii=False)
            else:
                with args.archive.open(encoding="utf-8") as stream:
                    archive = json.load(stream)
            report = preview(archive, args.midnight_timed)
            report["mode"] = "dry-run"
            if args.command == "import" and args.server:
                destination = Destination(args.server, os.getenv("TOODLE_TOKEN"))
                transfer(report, destination, args.journal, args.allow_moves)
        print(json.dumps(report, indent=2, ensure_ascii=False))
        if report["mode"] == "apply" and (report.get("reconciled") is False
                                          or any(r["state"].startswith("kept")
                                                 for r in report.get("results", []))):
            return 2
        return 0
    except (ValueError, OSError, RuntimeError, KeyError, TypeError, AttributeError, OverflowError) as exc:
        print(f"Migration stopped: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
