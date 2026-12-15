"""Start the standard backend using Supervisor options and private storage."""

import json
import os
import pwd
from pathlib import Path


def main() -> None:
    data = Path("/data")
    options = json.loads((data / "options.json").read_text(encoding="utf-8"))
    token = options.get("token")
    if not isinstance(token, str) or len(token) < 32:
        raise SystemExit("Configure a Toodle-Do owner token of at least 32 characters")

    account = pwd.getpwnam("toodle")
    if not account.pw_uid or not account.pw_gid:
        raise SystemExit("The backend must have a non-root account")
    os.umask(0o077)
    # Supervisor replaces the image's /data with a root-owned mount. Only
    # grant the app traversal and ownership of its own database directory.
    os.chown(data, 0, account.pw_gid)
    data.chmod(0o710)
    storage = data / "db"
    storage.mkdir(mode=0o700, exist_ok=True)
    if storage.is_symlink():
        raise SystemExit("Expected a database directory")
    os.chown(storage, account.pw_uid, account.pw_gid)
    os.setgroups([])
    os.setgid(account.pw_gid)
    os.setuid(account.pw_uid)

    os.environ.pop("SUPERVISOR_TOKEN", None)
    os.environ.pop("HASSIO_TOKEN", None)
    os.environ["TOODLE_TOKEN"] = token
    os.environ["TOODLE_DB"] = str(storage / "toodle.db")
    os.environ["TOODLE_TZ"] = os.getenv("TZ") or "UTC"
    os.execlp(
        "uvicorn",
        "uvicorn",
        "toodle.main:create_app",
        "--factory",
        "--host",
        "127.0.0.1",
        "--port",
        "8765",
        "--no-access-log",
    )


if __name__ == "__main__":
    main()
