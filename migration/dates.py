"""Interpret Graph wall clocks before normalizing to the v1 wire format."""

from datetime import UTC, datetime, time
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

try:
    from babel.core import get_global
except ImportError:
    get_global = None


# Common Windows zones also work with just the standard library and OS tzdata.
WINDOWS = {
    "Pacific Standard Time": "America/Los_Angeles",
    "Mountain Standard Time": "America/Denver",
    "Central Standard Time": "America/Chicago",
    "Eastern Standard Time": "America/New_York",
    "GMT Standard Time": "Europe/London",
    "W. Europe Standard Time": "Europe/Berlin",
    "India Standard Time": "Asia/Kolkata",
    "Tokyo Standard Time": "Asia/Tokyo",
    "AUS Eastern Standard Time": "Australia/Sydney",
}
if get_global:
    WINDOWS = {**get_global("windows_zone_mapping"), **WINDOWS}


def zone(name):
    try:
        return ZoneInfo(WINDOWS.get(name, name))
    except ZoneInfoNotFoundError:
        raise ValueError(f"Unknown time zone {name!r}; install Babel and tzdata or use IANA") from None


def instant(local, tz):
    if local.tzinfo:
        utc = local.astimezone(UTC)
    else:
        if not tz:
            raise ValueError("A local timestamp requires timeZone or an explicit offset")
        # Only valid folds round-trip to the wall time. Never silently shift a
        # clock in a DST gap or choose one of two instants in a repeated hour.
        candidates = {local.replace(tzinfo=tz, fold=i).astimezone(UTC) for i in (0, 1)}
        valid = [dt for dt in candidates if dt.astimezone(tz).replace(tzinfo=None) == local]
        if len(valid) != 1:
            raise ValueError(f"Ambiguous or nonexistent time {local} in {tz}; supply offset")
        utc = valid[0]
    return utc.isoformat(timespec="seconds").replace("+00:00", "Z")


def repeat_rule(recurrence, anchor, warnings):
    if not recurrence:
        return None
    pattern = recurrence["pattern"]
    span = recurrence.get("range") or {}
    kind = pattern["type"]
    rule = {"daily": "daily", "weekly": "weekly", "absoluteMonthly": "monthly",
            "absoluteYearly": "yearly"}.get(kind)
    simple = pattern.get("interval", 1) == 1 and span.get("type", "noEnd") == "noEnd"
    if rule == "weekly" and pattern.get("daysOfWeek"):
        days = ("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")
        simple = simple and anchor and pattern["daysOfWeek"] == [days[anchor.weekday()]]
    if rule in ("monthly", "yearly"):
        simple = simple and anchor and pattern.get("dayOfMonth") == anchor.day
    if rule == "yearly":
        simple = simple and pattern.get("month") == anchor.month
    if not rule or not simple:
        warnings.append("Unsupported recurrence; archived without activating a repeat")
        return None
    return rule


def schedule(task, warnings, midnight_timed):
    result = {"dueAt": None, "dueDate": None, "startAt": None, "remindAt": None}
    anchor = None
    zones = []
    for source, target in (("dueDateTime", "dueAt"), ("startDateTime", "startAt"),
                           ("reminderDateTime", "remindAt")):
        value = task.get(source)
        if target == "remindAt":
            if task.get("isReminderOn") is False:
                if value:
                    warnings.append("Disabled reminder retained only in archive")
                continue
            if task.get("isReminderOn") and not value:
                warnings.append("Reminder enabled but time missing")
        if value is None:
            continue
        raw = value["dateTime"]
        local = datetime.fromisoformat(raw)
        tz = zone(value["timeZone"]) if value.get("timeZone") else None
        if tz:
            zones.append(tz.key)
        if target != "remindAt" and anchor is None:
            anchor = local.date()
        if target == "dueAt":
            all_day = task.get("isAllDay")
            if all_day is None and local.time() == time.min and not midnight_timed:
                all_day = True
                warnings.append("Midnight due inferred all-day; verify or use --midnight-timed")
            if all_day or len(raw) == 10:
                result["dueDate"] = local.date().isoformat()
                continue
        result[target] = instant(local, tz)
    recurrence = task.get("recurrence")
    if recurrence:
        name = (recurrence.get("range") or {}).get("recurrenceTimeZone")
        if name:
            zones.insert(0, zone(name).key)
    if zones:
        result["timeZone"] = zones[0]
    if len(set(zones)) > 1:
        warnings.append("Multiple zones: UTC instants preserved, only one task timeZone")
    result["repeatRule"] = repeat_rule(recurrence, anchor, warnings)
    return result
