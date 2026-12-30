"""Ограниченные повторы и общая пауза для выбранного переводчика."""

import asyncio
import math
import time
from email.utils import parsedate_to_datetime
from typing import Any

import httpx

from trader.store import Store

RETRY_DELAYS = (0.15, 0.3, 0.5, 0.8, 1.2)
TRANSLATION_TIMEOUT = 5.0


def retry_until(response: httpx.Response, now: float, default: int = 60) -> float:
    """Распознаёт Retry-After в секундах или в формате HTTP-даты."""
    header = response.headers.get("Retry-After", "")
    try:
        delay = float(header)
    except ValueError:
        try:
            delay = parsedate_to_datetime(header).timestamp() - now
        except (ValueError, TypeError, OverflowError, OSError):
            delay = default
    return now + (max(1.0, delay) if math.isfinite(delay) and delay >= 0 else default)


class TranslationHTTP:
    """Один экземпляр на процесс для входящих и исходящих всех владельцев."""

    def __init__(self, client: httpx.AsyncClient, key: str, store: Store | None):
        self.client, self.key, self.store = client, key, store
        saved = store.get("translation_limit", key) if store else None
        self.resume_at = saved["resume_at"] if saved else 0
        self.backoff = saved.get("backoff", 60) if saved else 60
        self.probing = False
        self.attempts = self.retries = self.skipped = self.limited = 0

    def diagnostics(self) -> dict:
        """Возвращает только агрегаты без адреса, ключа и тела запроса."""
        return {"attempts": self.attempts, "retries": self.retries, "skipped": self.skipped,
                "limited": self.limited, "resume_at": self.resume_at or None,
                "remaining_seconds": max(0, math.ceil(self.resume_at - time.time()))}

    def _pause(self, until: float) -> None:
        self.resume_at = until
        self.backoff = min(3600, self.backoff * 2) if until else 60
        if self.store:
            self.store.put("translation_limit", {"id": self.key, "owner_id": "translator",
                                                 "resume_at": until, "backoff": self.backoff})

    async def post(self, url: str, **kwargs: Any) -> httpx.Response:
        """Ограничивает полное время ожидания. После паузы пропускает одну пробу."""
        async with asyncio.timeout(TRANSLATION_TIMEOUT):
            for attempt in range(len(RETRY_DELAYS) + 1):
                if self.resume_at > time.time() or self.probing:
                    self.skipped += 1
                    raise TranslationPaused
                probe = bool(self.resume_at)
                self.probing = probe
                self.attempts += 1
                self.retries += int(attempt > 0)
                try:
                    response = await self.client.post(url, **kwargs)
                    if response.status_code == 429:
                        self.limited += 1
                        self._pause(max(self.resume_at, retry_until(response, time.time(), self.backoff)))
                    if response.status_code not in {500, 502, 503, 504} or attempt == len(RETRY_DELAYS):
                        if probe and response.is_success:
                            self._pause(0)
                        return response
                    if "Retry-After" in response.headers:
                        self._pause(max(self.resume_at, retry_until(response, time.time())))
                        return response
                except (httpx.NetworkError, httpx.TimeoutException, httpx.RemoteProtocolError):
                    if attempt == len(RETRY_DELAYS):
                        raise
                finally:
                    if probe:
                        self.probing = False
                await asyncio.sleep(RETRY_DELAYS[attempt])


class TranslationPaused(Exception):
    """Следующий запрос пока запрещён лимитом провайдера."""
