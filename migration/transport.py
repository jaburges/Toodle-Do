"""HTTP boundaries for two independent bearer tokens."""

import json
import time
from urllib.error import HTTPError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


class HTTPFailure(RuntimeError):
    def __init__(self, code):
        self.code = code
        super().__init__(f"HTTP {code}")


def request(url, token, *, method="GET", data=None, headers=None, binary=False):
    req = Request(url, method=method, headers={
        "Authorization": f"Bearer {token}", **(headers or {}),
    })
    if data is not None:
        req.data = json.dumps(data).encode()
        req.add_header("Content-Type", "application/json")
    opener = build_opener(NoRedirect)
    for attempt in range(4):
        try:
            with opener.open(req, timeout=60) as response:
                if response.status == 204:
                    return None
                return response.read() if binary else json.load(response)
        except HTTPError as exc:
            exc.close()
            if exc.code not in (429, 502, 503, 504) or attempt == 3:
                raise HTTPFailure(exc.code) from None
            delay = exc.headers.get("Retry-After", "")
            time.sleep(int(delay) if delay.isdigit() else 2 ** attempt)


class Destination:
    def __init__(self, server, token):
        self.server = server.rstrip("/")
        parsed = urlsplit(self.server)
        local = parsed.hostname in {"localhost", "127.0.0.1", "::1"}
        if (not parsed.hostname or parsed.username is not None or parsed.query
                or parsed.fragment or "\\" in server or
                not (parsed.scheme == "https" or (parsed.scheme == "http" and local))):
            raise ValueError("Expected HTTPS base URL, or HTTP on loopback only")
        if not token:
            raise ValueError("Set TOODLE_TOKEN for destination access")
        self.token = token

    def read(self, collection):
        rows = request(f"{self.server}/v1/{collection}", self.token)
        if not isinstance(rows, list):
            raise ValueError(f"Expected array from /v1/{collection}")
        return {row["id"]: row for row in rows}

    def create(self, collection, row, key):
        return request(f"{self.server}/v1/{collection}", self.token, method="POST",
                       data=row, headers={"Idempotency-Key": key})

    def delete(self, collection, row, key):
        request(f"{self.server}/v1/{collection}/{row['id']}", self.token,
                method="DELETE", headers={"If-Match": str(row["version"]),
                                          "Idempotency-Key": key})
