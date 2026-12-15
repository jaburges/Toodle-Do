"""Delegated login and read-only Graph v1.0 capture."""

import base64
import sys
from datetime import datetime, timezone
from urllib.parse import quote

try:
    import msal
except ImportError:
    msal = None

from . import ARCHIVE
from .transport import HTTPFailure, request

ROOT = "https://graph.microsoft.com/v1.0/me/todo/lists"
SCOPES = ["Tasks.Read"]


def login(client_id, kind):
    if not msal or not client_id:
        raise ValueError("Install migration/requirements.txt and set MS_CLIENT_ID")
    tenant = {"personal": "consumers", "work": "organizations"}[kind]
    app = msal.PublicClientApplication(
        client_id, authority=f"https://login.microsoftonline.com/{tenant}")
    flow = app.initiate_device_flow(scopes=SCOPES)
    if "user_code" not in flow:
        raise RuntimeError("Could not start device login; check app registration")
    print(flow["message"], file=sys.stderr)
    result = app.acquire_token_by_device_flow(flow)
    if not result.get("access_token"):
        raise RuntimeError(f"Device login failed: {result.get('error', 'unknown')}")
    # Fresh MSAL in-memory cache, one interactive login. No /me profile grant.
    account, = app.get_accounts()

    def token():
        current = app.acquire_token_silent(SCOPES, account=account)
        if not current or not current.get("access_token"):
            raise RuntimeError("Session expired; repeat capture")
        return current["access_token"]

    return account["home_account_id"], token


def pages(url, token):
    seen = set()
    while url:
        if not (url == ROOT or url.startswith((ROOT + "/", ROOT + "?"))) or url in seen:
            raise ValueError("Invalid or repeated Graph pagination URL")
        seen.add(url)
        page = request(url, token())
        if not isinstance(page["value"], list):
            raise ValueError("Invalid Graph collection")
        yield from page["value"]
        url = page.get("@odata.nextLink")


def capture_files(task, url, token):
    task["attachments"] = []
    if task.get("hasAttachments") is False:
        return
    try:
        for item in pages(url, token):
            task["attachments"].append(item)
            if item.get("contentBytes") is None:
                path = url + "/" + quote(item["id"], safe="") + "/$value"
                try:
                    raw = request(path, token(), binary=True)
                    item["contentBytes"] = base64.b64encode(raw).decode("ascii")
                except HTTPFailure as exc:
                    if exc.code not in (403, 404, 410):
                        raise
                    item["captureError"] = str(exc)
    except HTTPFailure as exc:
        if exc.code not in (403, 404, 410):
            raise
        task["attachmentError"] = str(exc)


def capture(client_id, kind):
    account_id, token = login(client_id, kind)
    archive = {
        "format": ARCHIVE, "accountId": account_id, "accountType": kind,
        "capturedAt": datetime.now(timezone.utc).isoformat(), "lists": [],
    }
    for group in pages(ROOT, token):
        archive["lists"].append(group)
        tasks_url = ROOT + "/" + quote(group["id"], safe="") + "/tasks"
        group["tasks"] = list(pages(tasks_url, token))
        for task in group["tasks"]:
            url = tasks_url + "/" + quote(task["id"], safe="")
            for child in ("checklistItems", "linkedResources"):
                task[child] = list(pages(f"{url}/{child}", token))
            capture_files(task, url + "/attachments", token)
    return archive
