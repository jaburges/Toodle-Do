"""Test a local or CI image with a disposable volume, random port and synthetic secret."""

import os
import secrets
import subprocess
import time
from contextlib import contextmanager
from uuid import uuid4

import httpx


def docker(*args, **kwargs):
    return subprocess.check_output(["docker", *args], text=True, **kwargs).strip()


@contextmanager
def instance(volume, token):
    container = docker(
        "run",
        "-d",
        "--pull=never",
        "--cap-drop=ALL",
        "--security-opt=no-new-privileges:true",
        "-p",
        "127.0.0.1::8765",
        "-v",
        f"{volume}:/data",
        "-e",
        "TOODLE_TOKEN",
        "-e",
        "TOODLE_POLL_SECONDS=1",
        "-e",
        "TOODLE_QUIET_END=22:00",
        os.getenv("TOODLE_TEST_IMAGE", "toodle-backend:local-test"),
        env={**os.environ, "TOODLE_TOKEN": token},
    )
    try:
        assert docker("exec", container, "id", "-u") == "10001"
        address = docker("port", container, "8765/tcp")
        assert address.startswith("127.0.0.1:")
        with httpx.Client(
            base_url="http://" + address,
            trust_env=False,
            headers={"Authorization": f"Bearer {token}"},
        ) as client:
            # Cold Python imports under QEMU on the amd64 runner can exceed 30s.
            deadline = time.monotonic() + 120
            while time.monotonic() < deadline:
                try:
                    if client.get("/health").status_code == 200:
                        break
                except httpx.TransportError:
                    pass
                time.sleep(0.5)
            else:
                logs = docker("logs", "--tail", "40", container, stderr=subprocess.STDOUT)
                raise RuntimeError(f"Container did not become healthy within 120s: {logs}")
            logo = client.get("/icon.png", headers={"Authorization": ""}).raise_for_status()
            assert logo.headers["content-type"] == "image/png"
            assert logo.content.startswith(b"\x89PNG\r\n\x1a\n")
            yield client
    finally:
        docker("stop", container)
        docker("rm", container)


def main():
    token = secrets.token_urlsafe(32)
    volume = docker("volume", "create", f"toodle-test-{uuid4().hex}")
    try:
        with instance(volume, token) as client:
            body = {"title": "Persistent", "listId": "home", "dueAt": "2020-01-01T00:00:00Z"}
            item = client.post("/v1/tasks", json=body).raise_for_status().json()
            for _ in range(50):
                if any(r["kind"] == "overdue" for r in client.get("/v1/alerts").json()):
                    break
                time.sleep(0.1)
            else:
                raise RuntimeError("Background scheduler did not record the overdue task")
        with instance(volume, token) as client:
            assert client.get("/v1/tasks").json() == [item]
            assert len([r for r in client.get("/v1/alerts").json() if r["kind"] == "overdue"]) == 1
        print("Passed: non-root runtime, health, background scheduler and volume recovery.")
    finally:
        docker("volume", "rm", volume)


if __name__ == "__main__":
    main()
