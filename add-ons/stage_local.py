"""Assemble a self-contained Supervisor build context without a registry image."""

import argparse
import shutil
from pathlib import Path


def stage(destination: Path) -> None:
    app = Path(__file__).resolve().parent / "toodle_do"
    backend = app.parent.parent / "backend"
    base = (backend / "Dockerfile").read_text(encoding="utf-8")
    wrapper = (app / "Dockerfile").read_text(encoding="utf-8")
    # Make the backend's final stage the base for the wrapper. Supervisor
    # builds from just the app folder, without access to the rest of the repo.
    marker = "FROM ${BACKEND_IMAGE}"
    if marker not in wrapper or "\nCMD " not in base:
        raise ValueError("Unexpected Dockerfile layout")
    dockerfile = base.rsplit("\nCMD ", 1)[0] + "\n" + wrapper.split(marker, 1)[1]
    destination.mkdir(parents=True, exist_ok=False)
    (destination / "Dockerfile").write_text(dockerfile, encoding="utf-8")
    for name in ("config.yaml", "run.py", "DOCS.md"):
        shutil.copyfile(app / name, destination / name)
    for name in ("pyproject.toml", "uv.lock"):
        shutil.copyfile(backend / name, destination / name)
    (destination / "toodle").mkdir()
    shutil.copyfile(backend / "toodle/icon.png", destination / "toodle/icon.png")
    for source in (backend / "toodle").glob("*.py"):
        shutil.copyfile(source, destination / "toodle" / source.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="New directory to copy to local apps")
    stage(parser.parse_args().destination)
