"""Публичное чтение RSI Status и сохранение новых уведомлений перед доставкой."""

import json
import hashlib
import logging
import os
from dataclasses import asdict
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from http.client import HTTPException
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from patch_alerts import notes
from patch_alerts.events import FEED_URL, MAX_FEED_BYTES, Event, build_payload, parse_feed
from patch_alerts.locking import state_lock

LOGGER = logging.getLogger(__name__)
LIVE_INTERVAL = 300


def read_json(path: Path, default: dict) -> dict:
    """Читает объект из path; отсутствие файла отличается от повреждённого состояния."""
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return default
    if not isinstance(value, dict):
        raise ValueError("Ожидался JSON-объект")
    return value


def write_json(path: Path, value: dict) -> None:
    """Атомарно записывает value в собственный файл path."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(".tmp")
    with temporary.open("w", encoding="utf-8") as handle:
        json.dump(value, handle, ensure_ascii=False, indent=2)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temporary, path)


def read_state(path: Path) -> dict:
    """Проверяет структуру очереди path даже при ответе304; повреждение не сбрасывает историю."""
    state = read_json(path, {})
    if (type(state.get("schema", 1)) is not int or state.get("schema", 1) not in {1, 2}
            or not isinstance(state.get("known", {}), dict) or not isinstance(state.get("notices", []), list)
            or type(state.get("notice_sequence", 0)) is not int or state.get("notice_sequence", 0) < 0):
        raise ValueError("invalid_news_state")
    for item in state.get("notices", []):
        if not isinstance(item, dict):
            raise ValueError("invalid_news_notice")
        if item.get("delivery") in {"pending", "inflight", "unknown", "blocked"}:
            if not isinstance(item.get("id"), str) or not isinstance(item.get("event"), dict) or not isinstance(item.get("payload"), dict):
                raise ValueError("invalid_pending_notice")
            Event(**item["event"])
    return state


def _released_versions(state: dict) -> set[tuple[int, ...]]:
    """Восстанавливает версии из истории RSS и очереди, в том числе до обновления."""
    events = list(state.get("known", {}).values())
    events.extend(item.get("event") for item in state.get("notices", []))
    return {notes.version_tuple(event["version"]) for event in events
            if event and event["phase"] == "released" and event.get("version") and not event.get("demo")}


def observe(state: dict, records: list[tuple[str, Event | None]], now: datetime) -> tuple[dict, list[dict]]:
    """Сравнивает records со state, сохраняя последний понятный этап; первое чтение молчит."""
    primed_at = state.get("primed_at")
    known = state.get("known", {})
    if not isinstance(known, dict) or not isinstance(state.get("notices", []), list):
        raise ValueError("Некорректный формат состояния")
    if state.get("schema", 1) not in {1, 2}:
        raise ValueError("Неизвестная версия состояния")
    new_known = dict(known)
    sequence = state.get("notice_sequence", 0)
    if not isinstance(sequence, int) or sequence < 0:
        raise ValueError("Некорректный счётчик уведомлений")
    notices = []
    released = _released_versions(state)
    for key, event in records:
        before = known.get(key)
        if event:
            new_known[key] = asdict(event)
        elif key not in new_known:
            new_known[key] = None
        if not event or not primed_at:
            continue
        if event.phase == "released" and event.version and not event.demo:
            version = notes.version_tuple(event.version)
            if version in released:
                continue
            released.add(version)
        if before:
            previous = Event(**before)
            if previous.fingerprint == event.fingerprint:
                continue
            if previous.phase == event.phase and previous.version == event.version:
                if event.phase != "scheduled" or previous.starts_at == event.starts_at:
                    continue
        else:
            previous = None
            if (key not in known and event.published_at
                    and datetime.fromisoformat(event.published_at) < datetime.fromisoformat(primed_at)):
                continue
        sequence += 1
        notice_id = hashlib.sha256(f"{key}\0{sequence}".encode()).hexdigest()[:24]
        notices.append({"id": notice_id, "delivery": "pending" if state.get("delivery_started_at") else "preview",
                        "observed_at": now.isoformat(), "event": asdict(event),
                        "intended_action": "new",
                        "payload": build_payload(event, previous)})
    history = state.get("notices", []) + notices
    pending = {"pending", "inflight", "unknown", "blocked"}
    completed = [item for item in history if item.get("delivery") not in pending][-100:]
    retained = [item for item in history if item.get("delivery") in pending or item in completed]
    return {**state, "schema": 2, "primed_at": primed_at or now.isoformat(),
            "notice_sequence": sequence, "known": new_known, "notices": retained}, notices


def fetch_feed(last_modified: str = "") -> tuple[bytes | None, str]:
    """Читает только публичную RSS; last_modified позволяет получить ответ304 без тела."""
    headers = {"User-Agent": "SC-Companion/0.1"}
    if last_modified:
        headers["If-Modified-Since"] = last_modified
    try:
        with urlopen(Request(FEED_URL, headers=headers), timeout=8) as response:
            raw = response.read(MAX_FEED_BYTES + 1)
            if len(raw) > MAX_FEED_BYTES:
                raise ValueError("RSS превысила разрешённый размер")
            return raw, response.headers.get("Last-Modified", "")
    except HTTPError as exc:
        if exc.code == 304:
            return None, last_modified
        raise


def scan_once(data_dir: Path, now: datetime | None = None, *, activate: bool = False) -> dict:
    """Обновляет data_dir без отправок, соблюдая паузу RSI; activate включает очередь."""
    now = now or datetime.now(timezone.utc)
    with state_lock(data_dir):
        try:
            previous = read_json(data_dir / "status.json", {})
        except (OSError, ValueError):
            previous = {}
        retry_at = previous.get("source_retry_at")
        if isinstance(retry_at, (int, float)) and retry_at > now.timestamp():
            return previous
        return _scan_locked(data_dir, now, activate)


def _scan_locked(data_dir: Path, now: datetime, activate: bool) -> dict:
    """Читает источник под уже взятой блокировкой; activate задаёт рабочую очередь."""
    path = data_dir / "state.json"
    state = read_state(path)
    first_activation = activate and not state.get("delivery_started_at")
    raw, last_modified = fetch_feed("" if first_activation else state.get("last_modified", ""))
    notices = []
    records = None
    if raw is not None:
        records = parse_feed(raw, now)
        if first_activation:
            state = {**state, "primed_at": None, "known": {}, "delivery_started_at": now.isoformat(),
                     "live": {"baseline": True}}
        state, notices = observe(state, records, now)
        state["last_modified"] = last_modified
        write_json(path, state)
    elif first_activation or not state.get("primed_at"):
        raise ValueError("Ответ304 до начального чтения источника")
    status = {"state": "ok", "mode": "delivery" if activate else "preview_no_sending", "checked_at": now.isoformat(),
              "last_success_at": now.isoformat(), "source": FEED_URL,
              "source_response": 304 if raw is None else 200,
              "known_items": sum(key.startswith("https://status.robertsspaceindustries.com/") for key in state["known"]),
              "new_notices": len(notices),
              "recorded_notices": len(state.get("notices", [])), "error": None}
    write_json(data_dir / "status.json", status)
    LOGGER.info("Источник проверен http=%s items=%s new=%s mode=%s", status["source_response"], status["known_items"], len(notices), status["mode"])
    return status


def scan_live(data_dir: Path, now: datetime | None = None) -> dict:
    """Проверяет LIVE отдельно от RSS и сохраняет подтверждение до появления патчноутов."""
    now = now or datetime.now(timezone.utc)
    with state_lock(data_dir):
        path = data_dir / "state.json"
        state = read_state(path)
        if not state.get("delivery_started_at"):
            return {"state": "waiting_for_activation"}
        live = state.get("live", {})
        if live.get("next_check", 0) > now.timestamp():
            return live
        next_check = now.timestamp() + LIVE_INTERVAL
        live = {**live, "checked_at": now.isoformat(), "next_check": next_check, "state": "ok", "error": None}
        try:
            state = _check_live(state, live, now)
        except (OSError, ValueError, HTTPException) as exc:
            live.update(state="degraded", error=type(exc).__name__)
            if isinstance(exc, HTTPError):
                live["next_check"] = max(next_check, _source_retry_at(exc, now) or 0)
                live["error"] = f"http_{exc.code}"
            LOGGER.warning("Проверка LIVE не завершена error=%s next_check=%s", live["error"], live["next_check"])
        state["live"] = live
        write_json(path, state)
        LOGGER.info("Проверка LIVE state=%s version=%s waiting_notes=%s", live["state"], live.get("version"), bool(live.get("pending")))
        return live


def _check_live(state: dict, live: dict, now: datetime) -> dict:
    """Объединяет подтверждение CIG с индексом и передаёт новый выпуск в общую очередь."""
    pending = live.get("pending")
    candidate = notes.fetch_live()
    if candidate and (not pending or notes.version_tuple(candidate[0]) > notes.version_tuple(pending["version"])):
        pending = {"version": candidate[0], "url": candidate[1]}
        live["pending"] = pending
    baseline = live.pop("baseline", False)
    if not pending:
        return state
    version = pending["version"]
    live["version"] = version
    if notes.version_tuple(version) <= max(_released_versions(state), default=()):
        del live["pending"]
        return state
    if baseline:
        pending["silent"] = True
    url = notes.fetch_notes(version)
    if not url:
        return state
    # У Dev Tracker нет точного времени публикации. Время наблюдения хранится отдельно.
    event = Event(pending["url"], "released", "", version, notes_url=url)
    if pending.get("silent"):
        state.setdefault("known", {})[event.source_url] = asdict(event)
    else:
        state, created = observe(state, [(event.source_url, event)], now)
        if created:
            LOGGER.info("Выпуск LIVE поставлен в очередь version=%s notice=%s", version, created[0]["id"])
    del live["pending"]
    return state


def _source_retry_at(exc: HTTPError, now: datetime) -> float | None:
    """Преобразует Retry-After от RSI в Unix-время, с пятиминутным запасом при 429 без заголовка."""
    if exc.code not in {429, 503}:
        return None
    value = (exc.headers.get("Retry-After") or "").strip() if exc.headers else ""
    try:
        if value.isascii() and value.isdecimal():
            retry_at = now + timedelta(seconds=int(value))
        else:
            retry_at = parsedate_to_datetime(value)
            if retry_at.tzinfo is None:
                retry_at = retry_at.replace(tzinfo=timezone.utc)
    except (ValueError, OverflowError):
        return now.timestamp() + 300 if exc.code == 429 else None
    return max(now.timestamp() + 1, retry_at.timestamp())


def record_failure(data_dir: Path, exc: Exception, *, mode: str = "preview_no_sending",
                   now: datetime | None = None) -> None:
    """Сохраняет причину сбоя и паузу источника, сохраняя просмотренную историю."""
    now = now or datetime.now(timezone.utc)
    try:
        status = read_json(data_dir / "status.json", {})
    except (OSError, ValueError):
        status = {}
    status.pop("source_retry_at", None)
    status.pop("source_http_error", None)
    status.update(state="degraded", mode=mode, checked_at=now.isoformat(), error=type(exc).__name__)
    if isinstance(exc, HTTPError):
        status["source_http_error"] = exc.code
        if (retry_at := _source_retry_at(exc, now)) is not None:
            status["source_retry_at"] = retry_at
    write_json(data_dir / "status.json", status)
    LOGGER.warning("Источник не проверен error_type=%s mode=%s http=%s retry_at=%s", type(exc).__name__, mode,
                   status.get("source_http_error"), status.get("source_retry_at"))
