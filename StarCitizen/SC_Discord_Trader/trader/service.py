"""Общие сценарии обмена: владельцы, перевод, дедупликация и подтверждённая доставка."""

import asyncio
import hashlib
import logging
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass
from typing import Any, Callable, Protocol

import discord

from trader.discord_health import DiscordBackoff, delivery_retry
from trader.marketplace import LISTING_CACHE_SECONDS, DemoMarketplace, MarketError, UexMarketplace
from trader.store import Store, Vault
from trader.translation import TranslationError, Translator

LOGGER = logging.getLogger(__name__)
HISTORY_SECONDS = 600
NEW_LISTING_TIMEOUT = 3


@dataclass
class DealCheck:
    """Одна сверка сделки из последнего списка UEX, без текстов и ключей."""

    deal_id: str
    row: dict[str, Any]
    own_closed: bool
    peer_closed: bool
    history: bool
    listing: bool
    urgent: bool
    superseded: bool = False


class Sink(Protocol):
    """Определяет личную доставку; только пустой фоновый опрос допускает кеш роли."""

    async def allowed(self, owner_id: str, *, refresh: bool = True) -> bool:
        """Проверяет право owner_id; refresh=False допускает короткий кеш для фоновой сверки."""
        ...

    async def thread(self, deal: dict[str, Any]) -> str:
        """Возвращает существующую или создаёт приватную ветку сделки."""
        ...

    async def incoming(self, deal: dict[str, Any], message: dict[str, Any]) -> str:
        """Публикует перевод в подготовленную ветку deal и возвращает подтверждённый id сообщения."""
        ...

    async def archive(self, deal: dict[str, Any], *, locked: bool = True) -> None:
        """Архивирует ветку; locked блокирует завершённую сделку, False оставляет паузу."""
        ...

    async def restore(self, deal: dict[str, Any]) -> None:
        """Возвращает существующую незаблокированную ветку из личного архива."""
        ...


class DemoSink:
    """Представляет личные ветки в локальном стенде без отправок в Discord."""

    async def allowed(self, owner_id: str, *, refresh: bool = True) -> bool:
        """Разрешает два тестовых аккаунта; refresh сохраняет контракт живого адаптера."""
        return owner_id in {"demo-1", "demo-2"}

    async def thread(self, deal: dict[str, Any]) -> str:
        """Назначает устойчивый идентификатор тестовой ветки."""
        return f"demo-{deal['id']}"

    async def incoming(self, deal: dict[str, Any], message: dict[str, Any]) -> str:
        """Подтверждает локальное представление сообщения, не вызывая Discord API."""
        return f"demo-{message['id']}"

    async def archive(self, deal: dict[str, Any], *, locked: bool = True) -> None:
        """Завершает сценарий архива в локальном стенде."""
        return None

    async def restore(self, deal: dict[str, Any]) -> None:
        """Возвращает существующее локальное представление без внешних отправок."""
        return None


def stable_id(*parts: str) -> str:
    """Строит устойчивый ключ операции из владельца, сделки и внешнего id."""
    return hashlib.sha256("\x00".join(parts).encode()).hexdigest()[:32]


def owner_trade_type(advertiser: bool, operation: str | None) -> str | None:
    """Отражает намерение самого игрока, учитывая WTB-объявления и обмен."""
    if operation == "buy":
        return "WTB" if advertiser else "WTS"
    if operation == "sell":
        return "WTS" if advertiser else "WTB"
    return {"trade": "WTT", "rent": "WTR"}.get(operation)


@dataclass(frozen=True)
class ConversationPreferences:
    """Личные настройки перевода переписки для одного участника Discord."""

    translation_enabled: bool = True
    reply_in_peer_language: bool = True


@dataclass(frozen=True)
class AccountActivity:
    """Сводка использования бота одним участником Discord."""

    last_at: float | None
    replies: int
    publications: int


def _activity_timestamp(value: object, now: float) -> float | None:
    """Возвращает прошедшее Unix-время из записи, игнорируя пустые и ошибочные значения."""
    if not isinstance(value, (str, int, float)) or isinstance(value, bool):
        return None
    try:
        timestamp = float(value)
    except (ValueError, OverflowError):
        return None
    return timestamp if 0 < timestamp <= now else None


class TraderService:
    """Оркестрирует одну площадку без хранения секретов в сообщениях и логах."""

    def __init__(self, store: Store, vault: Vault,
                 market: UexMarketplace | DemoMarketplace, translator: Translator, sink: Sink):
        """Связывает постоянное состояние, площадку, переводчик и личные ветки."""
        self.store, self.vault, self.market = store, vault, market
        self.translator, self.sink = translator, sink
        self._deal_locks: dict[str, asyncio.Lock] = {}
        self._scan_locks: dict[str, asyncio.Lock] = {}
        self.last_error: str | None = None
        self.scan_status: dict[str, dict[str, Any]] = {}
        self.schedule: Callable[[dict, list[DealCheck]], None] | None = None
        self._recover_incoming: set[str] = set()
        for message in store.all("message"):
            if message["status"] == "sending":
                message["status"] = "unknown"
                store.put("message", message)
            elif message.get("source") == "incoming" and message["status"] in {"translation_failed", "pending"}:
                self._recover_incoming.add(message["deal_id"])

    async def account(self, owner_id: str, *, refresh_access: bool = True) -> dict[str, Any]:
        """Проверяет подключение и роль; refresh_access=False разрешён только для фонового чтения."""
        if not await self.sink.allowed(owner_id, refresh=refresh_access):
            raise PermissionError("Нет разрешённой роли на сервере")
        account = self.store.get("account", owner_id)
        if (not account or not account.get("secret")
                or (isinstance(self.market, UexMarketplace) and not account.get("app_token"))):
            raise PermissionError("Подключи свой аккаунт UEX с двумя ключами")
        return account

    def market_for(self, account: dict[str, Any]) -> UexMarketplace | DemoMarketplace:
        """Выбирает личное приложение уже проверенного account; демо сохраняет локальную площадку."""
        if isinstance(self.market, UexMarketplace):
            return self.market.for_app_token(self.vault.decrypt(account["app_token"]))
        return self.market

    def conversation_preferences(self, owner_id: str) -> ConversationPreferences:
        """Читает параметры участника owner_id. Для новых участников оба включены."""
        record = self.store.get("conversation_preferences", owner_id) or {}
        return ConversationPreferences(record.get("translation_enabled", True),
                                       record.get("reply_in_peer_language", True))

    def set_conversation_preferences(self, owner_id: str, *, translation_enabled: bool | None = None,
                                     reply_in_peer_language: bool | None = None) -> None:
        """Сохраняет переданный параметр участника Discord, сохраняя значение второго."""
        current = self.conversation_preferences(owner_id)
        enabled = current.translation_enabled if translation_enabled is None else translation_enabled
        use_peer_language = current.reply_in_peer_language
        if enabled and reply_in_peer_language is not None:
            use_peer_language = reply_in_peer_language
        self.store.put("conversation_preferences", {
            "id": owner_id, "owner_id": owner_id, "translation_enabled": enabled,
            "reply_in_peer_language": use_peer_language,
        })

    async def connect(self, owner_id: str, secret: str, app_token: str = "") -> str:
        """Проверяет и шифрует оба заново введённых ключа, сохраняя историю того же аккаунта."""
        if not await self.sink.allowed(owner_id):
            raise PermissionError("Нет разрешённой роли на сервере")
        old = self.store.get("account", owner_id)
        secret, app_token = secret.strip(), app_token.strip()
        if not secret:
            raise ValueError("Нужен личный Secret Key UEX")
        if isinstance(self.market, UexMarketplace) and not app_token:
            raise ValueError("Нужен токен личного API-приложения UEX")
        market = self.market.for_app_token(app_token) if isinstance(self.market, UexMarketplace) else self.market
        username = await market.profile(secret)
        if not await self.sink.allowed(owner_id):
            raise PermissionError("Роль участника снята")
        since = old["since"] if old and old["username"] == username else time.time()
        self.store.put("account", {"id": owner_id, "owner_id": owner_id,
                                   "username": username, "secret": self.vault.encrypt(secret),
                                   "app_token": self.vault.encrypt(app_token) if app_token else None,
                                   "since": since})
        self.scan_status.pop(owner_id, None)
        LOGGER.info("Аккаунт подключён owner=%s personal_app=%s", owner_id, bool(app_token))
        return username

    def _active_connection_revision(self, account: dict[str, Any] | None) -> str | None:
        """Возвращает отпечаток текущего подключения без выдачи сохранённых ключей."""
        if (not account or not account.get("secret")
                or (isinstance(self.market, UexMarketplace) and not account.get("app_token"))):
            return None
        return stable_id(account["secret"], account.get("app_token") or "")

    def connected_accounts(self) -> dict[str, str]:
        """Возвращает Discord ID и отпечатки подключений с сохранёнными ключами."""
        connections = {}
        for account in self.store.all("account"):
            if revision := self._active_connection_revision(account):
                connections[account["owner_id"]] = revision
        return connections

    def account_activity(self, owner_id: str, since: float, now: float) -> AccountActivity:
        """Считает действия owner_id с since до now и находит последнее доступное время."""
        reply_times = [
            timestamp for row in self.store.all("message", owner_id)
            if row.get("source") == "outgoing"
            and (timestamp := _activity_timestamp(row.get("created_at"), now)) is not None
        ]
        publication_times = [
            timestamp for row in self.store.all("advertisement", owner_id)
            if row.get("source") == "bot"
            and (timestamp := _activity_timestamp(row.get("created_at"), now)) is not None
        ]
        recent_use = self.store.get("account_activity", owner_id) or {}
        remembered_at = _activity_timestamp(recent_use.get("last_at"), now)
        last_at = max(max(reply_times, default=0), max(publication_times, default=0), remembered_at or 0)
        return AccountActivity(last_at or None, sum(at >= since for at in reply_times),
                               sum(at >= since for at in publication_times))

    def disconnect(self, owner_id: str, *, expected_revision: str | None = None) -> bool:
        """Удаляет ключи владельца и сохраняет историю, если выбранное подключение ещё действует."""
        account = self.store.get("account", owner_id)
        if not account or (expected_revision is not None
                           and self._active_connection_revision(account) != expected_revision):
            return False
        account["secret"] = None
        account["app_token"] = None
        self.store.put("account", account)
        self.scan_status.pop(owner_id, None)
        return True

    async def deal(self, owner_id: str, deal_id: str) -> dict[str, Any]:
        """Не допускает чужую сделку или отправку через сменившийся аккаунт UEX."""
        account = await self.account(owner_id)
        deal = self.store.get("deal", deal_id)
        if not deal or deal["owner_id"] != owner_id or deal["account"] != account["username"]:
            raise PermissionError("Эта сделка не принадлежит подключённому аккаунту")
        return deal

    async def open_thread(self, owner_id: str, deal_id: str) -> dict[str, Any]:
        """Создаёт или открывает свою актуальную ветку, сохраняя ручной архив при навигации."""
        async with self._deal_locks.setdefault(deal_id, asyncio.Lock()):
            deal = await self.deal(owner_id, deal_id)
            if deal.get("current") is not True or deal["own_closed"] or deal["peer_closed"]:
                raise PermissionError("Эта сделка больше не актуальна. Обнови «Мои сделки».")
            if deal.get("paused") and deal.get("thread_id"):
                return deal
            deal["thread_id"] = await self.sink.thread(deal)
            self.store.put("deal", deal)
            return deal

    async def archive_thread(self, owner_id: str, deal_id: str, thread_id: str) -> None:
        """Убирает свою ветку до нового входящего, не обращаясь к UEX и его ключу."""
        async with self._deal_locks.setdefault(deal_id, asyncio.Lock()):
            if not await self.sink.allowed(owner_id):
                raise PermissionError("Нет разрешённой роли на сервере")
            deal = self.store.get("deal", deal_id)
            if not deal or deal["owner_id"] != owner_id or deal.get("thread_id") != thread_id:
                raise PermissionError("Это не твоя ветка сделки")
            if deal["own_closed"] or deal["peer_closed"]:
                raise ValueError("Завершённая сделка архивируется автоматически")
            await self.sink.archive(deal, locked=False)
            deal["paused"] = True
            self.store.put("deal", deal)
            LOGGER.info("Ветка убрана в архив владельцем deal=%s owner=%s", deal_id, owner_id)

    async def restore_thread(self, owner_id: str, deal_id: str) -> dict[str, Any]:
        """Явно возвращает свою действующую переписку, не создавая новую ветку."""
        async with self._deal_locks.setdefault(deal_id, asyncio.Lock()):
            deal = await self.deal(owner_id, deal_id)
            if deal.get("current") is not True or deal["own_closed"] or deal["peer_closed"]:
                raise PermissionError("Эта сделка больше не актуальна. Обнови «Мои сделки».")
            if not deal.get("thread_id"):
                raise ValueError("Ветка ещё не создана. Она появится при новом входящем с UEX.")
            await self.sink.restore(deal)
            deal["paused"] = False
            self.store.put("deal", deal)
            LOGGER.info("Ветка возвращена из архива владельцем deal=%s owner=%s", deal_id, owner_id)
            return deal

    async def original(self, owner_id: str, message_id: str) -> str:
        """Возвращает оригинал своего сообщения; после TTL читает UEX без перевода и записи текста на диск."""
        record = self.store.get("message", message_id)
        if not record or record["owner_id"] != owner_id:
            raise PermissionError("Это не твоя переписка.")
        account = await self.account(owner_id)
        deal = self.store.get("deal", record["deal_id"])
        if not deal or deal["owner_id"] != owner_id or deal["account"] != account["username"]:
            raise PermissionError("Эта сделка не принадлежит подключённому аккаунту")
        if "original" in record:
            return record["original"]
        if record["source"] != "incoming":
            raise ValueError("Оригинал больше не хранится локально.")
        rows = await self.market_for(account).messages(
            account, self.vault.decrypt(account["secret"]), deal["external_id"])
        await self.deal(owner_id, deal["id"])
        remote = next((row for row in rows if str(row["id"]) == record["external_id"]), None)
        if not remote or not isinstance(remote.get("message"), str) or not remote["message"]:
            raise ValueError("Срок локального хранения истёк, UEX больше не отдаёт оригинал.")
        return remote["message"]

    def is_scanning(self, owner_id: str) -> bool:
        """Сообщает интерфейсу о текущей автоматической загрузке своего аккаунта."""
        lock = self._scan_locks.get(owner_id)
        return bool(lock and lock.locked() or self.scan_status.get(owner_id, {}).get("pending"))

    @asynccontextmanager
    async def _observe_scan(self, owner_id: str):
        """Запоминает исход реальной сверки owner_id без текста ошибок или пользовательских данных."""
        state = self.scan_status.setdefault(owner_id, {})
        try:
            yield state
        except (DiscordBackoff, discord.RateLimited) as exc:
            state["access_retry_at"] = time.time() + max(1, exc.retry_after)
            raise
        except Exception as exc:
            quota = isinstance(exc, MarketError) and str(exc) in {"requests_limit_reached", "uex_http_429"}
            state["error"] = "requests_limit_reached" if quota else type(exc).__name__
            raise
        else:
            state["success_at"] = time.time()
            state.pop("access_retry_at", None)
            state["error"] = None

    def diagnostics(self) -> dict[str, Any]:
        """Возвращает только агрегаты подключений и сверок; не раскрывает владельцев, ключи и тексты."""
        owners = [row["owner_id"] for row in self.store.all("account") if row.get("secret")]
        states = [self.scan_status.get(owner, {}) for owner in owners]
        successes = [state["success_at"] for state in states if state.get("success_at")]
        errors = {state["error"] for state in states if state.get("error")}
        waits = [deadline for state in states for deadline in state.get("discord_waits", {}).values()]
        waits.extend(state["access_retry_at"] for state in states if state.get("access_retry_at", 0) > time.time())
        for state in states:
            errors.update(state.get("deal_errors", {}).values())
        return {"uex_accounts": len(owners), "uex_checked": len(successes),
                "uex_quota": self.market.quota_status() if isinstance(self.market, UexMarketplace) else {},
                "uex_oldest_success_at": min(successes) if successes else None,
                "uex_slowest_list_ms": max((state.get("list_ms", 0) for state in states), default=0),
                "uex_pending": sum(state.get("pending", 0) for state in states),
                "discord_pending": len(waits), "discord_retry_at": min(waits, default=None),
                "uex_errors": sorted(errors)}

    async def current_deals(self, owner_id: str) -> list[dict[str, Any]]:
        """Показывает свои открытые переписки с историей, исключая пустые записи UEX."""
        account = await self.account(owner_id)
        conversations = {message["deal_id"] for message in self.store.all("message", owner_id)}
        deals = [deal for deal in self.store.all("deal", owner_id)
                 if deal["account"] == account["username"] and deal.get("current") is True
                 and not deal["own_closed"] and not deal["peer_closed"]
                 and (deal.get("thread_id") or deal["id"] in conversations)]
        return sorted(deals, key=lambda deal: -float(deal["modified"] or 0))

    def _plan(self, account: dict, rows: list[dict], force: bool) -> list[DealCheck]:
        """Сравнивает список UEX с сохранёнными сделками. При force читает все доступные истории."""
        owner = account["owner_id"]
        saved = {deal["id"]: deal for deal in self.store.all("deal", owner)}
        # Восстанавливаем ожидания и после перезапуска, без отдельного чтения базы.
        waits = {}
        self.scan_status.setdefault(owner, {})["discord_waits"] = waits
        now = time.time()
        checks = []
        for row in rows:
            deal_id = stable_id(owner, account["username"], str(row["id"]))
            old = saved.get(deal_id, {})
            if old.get("discord_retry_at") and old.get("sync_pending"):
                waits[deal_id] = old["discord_retry_at"]
            if old.get("discord_retry_at", 0) > now:
                continue
            advertiser = bool(row["is_listing_advertiser"])
            own_closed = bool(row.get("date_closed") if advertiser else row.get("date_closed_client"))
            peer_closed = bool(row.get("date_closed_client") if advertiser else row.get("date_closed"))
            closed = own_closed or peer_closed
            if closed and old.get("archived"):
                continue
            changed = old.get("modified") != row.get("date_modified", 0)
            closure = (own_closed, peer_closed) != (old.get("own_closed", False), old.get("peer_closed", False))
            archive = closed and old.get("thread_id")
            added = row.get("date_added") or 0
            first_message = (not closed and old.get("current") is True and not old.get("thread_id")
                             and added > account["since"] and now - added < HISTORY_SECONDS)
            pending = old.get("sync_pending", False) or deal_id in self._recover_incoming
            history = bool(force or changed or closure or archive or first_message or pending
                           or now - old.get("checked_at", 0) >= HISTORY_SECONDS)
            # При первом подключении старый архив уступает новым сообщениям.
            last_activity = max(row.get("date_modified") or 0, added)
            recent = not last_activity or last_activity > account["since"]
            urgent = bool(first_message or (pending and not closed) or ((changed or closure) and (old or recent)))
            listing_due = now - old.get("listing_checked_at", 0) >= LISTING_CACHE_SECONDS
            listing = not closed and (force or not self.schedule or not old or "closed_at" in old
                                      or (listing_due and not urgent))
            if history or listing:
                checks.append(DealCheck(deal_id, row, own_closed, peer_closed, history, listing, urgent))
        return checks

    def _check_connection(self, account: dict) -> None:
        """Прерывает работу по старым ключам после отключения или переподключения владельца."""
        current = self.store.get("account", account["owner_id"])
        if self._active_connection_revision(current) != self._active_connection_revision(account):
            raise PermissionError("Подключение UEX изменилось")

    async def scan(self, owner_id: str, *, force: bool = False) -> int:
        """Загружает один список. В live отдаёт работу очередям, при force ждёт полную сверку."""
        lock = self._scan_locks.setdefault(owner_id, asyncio.Lock())
        if lock.locked():
            return 0
        async with lock, self._observe_scan(owner_id) as state:
            account = await self.account(owner_id, refresh_access=force)
            market = self.market_for(account)
            started = time.monotonic()
            rows = await market.negotiations(account, self.vault.decrypt(account["secret"]))
            self._check_connection(account)
            state["list_ms"] = round((time.monotonic() - started) * 1000)
            checks = self._plan(account, rows, force)
            if self.schedule and not force:
                self.schedule(account, checks)
                return 0
            processed = 0
            visibility = {}
            state["deal_errors"] = {}
            for check in checks:
                processed += await self.sync_deal(account, check, force=force, visibility=visibility)
            self.last_error = "UEX: listing_status_unavailable" if state["deal_errors"] else None
            return processed

    async def _read_history(self, account: dict, check: DealCheck, *, background: bool) -> tuple[list[dict], float, int]:
        """Читает историю с учётом приоритета, возвращает время получения и длительность в мс."""
        self._check_connection(account)
        market = self.market_for(account)
        secret = self.vault.decrypt(account["secret"])
        external_id = str(check.row["id"])
        started = time.monotonic()
        if background and isinstance(market, UexMarketplace):
            messages = await market.messages(account, secret, external_id, background=True)
        else:
            messages = await market.messages(account, secret, external_id)
        return messages, time.time(), round((time.monotonic() - started) * 1000)

    async def _listing_status(self, market: UexMarketplace | DemoMarketplace, check: DealCheck,
                              force: bool) -> bool | None:
        """Для новой переписки ограничивает ожидание необязательной карточки товара."""
        timeout = NEW_LISTING_TIMEOUT if self.schedule and check.urgent and not force else None
        try:
            async with asyncio.timeout(timeout):
                return await market.listing_active(str(check.row["id_listing"]), refresh=force)
        except TimeoutError:
            LOGGER.warning("Карточка отложена до фоновой проверки deal=%s", check.deal_id)
        except MarketError as exc:
            if str(exc) in {"requests_limit_reached", "uex_http_429"}:
                raise
            LOGGER.warning("Не проверена актуальность объявления deal=%s", check.deal_id)
        return None

    async def sync_deal(self, account: dict, check: DealCheck, *, force: bool = False,
                        visibility: dict[str, bool | None] | None = None) -> int:
        """Обновляет одну сделку. При полной сверке visibility разделяет ответы для одной карточки."""
        owner = account["owner_id"]
        self._check_connection(account)
        errors = self.scan_status[owner].setdefault("deal_errors", {})
        market = self.market_for(account)
        row = check.row
        listing_id = str(row["id_listing"])
        current = None
        if check.listing:
            if visibility is None:
                visibility = {}
            if listing_id not in visibility:
                visibility[listing_id] = await self._listing_status(market, check, force)
            current = visibility[listing_id]

        # Медленное чтение в фоне не занимает блокировку, нужную ответу в Discord.
        if check.superseded:
            return 0
        history = None
        if check.history and not check.urgent and self.schedule and not force:
            history = await self._read_history(account, check, background=True)
        async with self._deal_locks.setdefault(check.deal_id, asyncio.Lock()):
            if check.superseded:
                return 0
            self._check_connection(account)
            old = self.store.get("deal", check.deal_id) or {}
            if old.get("discord_retry_at", 0) > time.time():
                return 0
            closed = check.own_closed or check.peer_closed
            if not check.listing and not closed:
                current = old.get("current")
            operation = market.listing_operation(listing_id) or old.get("listing_operation")
            advertiser = bool(row["is_listing_advertiser"])
            trade_type = owner_trade_type(advertiser, operation)
            direction = {"WTB": "buy", "WTS": "sell", "WTT": "trade", "WTR": "rent"}.get(trade_type)
            deal = {**old, "id": check.deal_id, "owner_id": owner, "account": account["username"],
                    "external_id": str(row["id"]), "listing_id": listing_id,
                    "negotiation_hash": row.get("hash", old.get("negotiation_hash")),
                    "listing_slug": row.get("listing_slug", old.get("listing_slug")),
                    "listing_operation": operation, "trade_type": trade_type,
                    "current": False if closed else current, "title": row["listing_title"],
                    "peer": row["client_username"] if advertiser else row["advertiser_username"],
                    "direction": direction or old.get("direction", "unknown"),
                    "own_closed": check.own_closed, "peer_closed": check.peer_closed,
                    "modified": row.get("date_modified", 0)}
            if check.listing and current is not None:
                deal["listing_checked_at"] = time.time()
                if current is True:
                    deal["quality"] = market.listing_quality(listing_id)
                    deal["price"] = market.listing_price(listing_id)
            if closed:
                deal.setdefault("closed_at", time.time())
            else:
                deal.pop("closed_at", None)
                deal.pop("archived", None)
            if check.history:
                deal["sync_pending"] = True
            self.store.put("deal", deal)
            processed = 0
            if check.history:
                if history is None:
                    history = await self._read_history(account, check, background=False)
                self._check_connection(account)
                messages, received, history_ms = history
                try:
                    processed = await self._sync_history(account, deal, messages, received)
                except (DiscordBackoff, discord.RateLimited, discord.HTTPException) as exc:
                    if isinstance(exc, discord.HTTPException):
                        if exc.status != 429:
                            raise
                        delay = delivery_retry(exc.response.headers)
                    else:
                        delay = exc.retry_after
                    deal["discord_retry_at"] = time.time() + max(1, delay)
                    self.store.put("deal", deal)
                    self.scan_status[owner].setdefault("discord_waits", {})[check.deal_id] = deal["discord_retry_at"]
                    LOGGER.warning("Доставка отложена deal=%s operation=%s error_type=%s discord_retry_after=%.1f",
                                   check.deal_id, getattr(exc, "operation", "delivery"), type(exc).__name__, delay)
                    return 0
                self.scan_status[owner].get("discord_waits", {}).pop(check.deal_id, None)
                self._recover_incoming.discard(check.deal_id)
                if processed:
                    LOGGER.info("История UEX получена deal=%s history_ms=%s delivered=%s", check.deal_id, history_ms, processed)
            if not closed and current is None:
                errors[check.deal_id] = "listing_status_unavailable"
            else:
                errors.pop(check.deal_id, None)
            return processed

    async def _sync_history(self, account: dict, deal: dict, messages: list[dict], received: float) -> int:
        """Доставляет историю, полученную в момент received, и архивирует завершённую ветку."""
        owner = account["owner_id"]
        sent_remote_ids = set()
        if any(item.get("user_username") == account["username"] for item in messages):
            sent_remote_ids = {str(message["remote_id"]) for message in self.store.all("message", owner)
                               if message["deal_id"] == deal["id"] and message["source"] == "outgoing"
                               and message.get("remote_id")}
        processed = 0
        for item in sorted(messages, key=lambda m: (m.get("date_added", 0), str(m["id"]))):
            processed += await self._incoming(account, deal, item, sent_remote_ids, received=received)
        if (deal["own_closed"] or deal["peer_closed"]) and deal.get("thread_id"):
            awaiting = sum(message["deal_id"] == deal["id"] and message["source"] == "incoming"
                           and message["status"] in {"pending", "translation_failed"}
                           for message in self.store.all("message", owner))
            if awaiting:
                LOGGER.warning("Архив отложен: ожидает доставки входящих deal=%s count=%s", deal["id"], awaiting)
            else:
                await self.sink.archive(deal)
                deal["archived"] = True
                deal["paused"] = False
        deal["checked_at"] = time.time()
        deal.pop("sync_pending", None)
        deal.pop("discord_retry_at", None)
        self.store.put("deal", deal)
        return processed

    async def _incoming(self, account: dict[str, Any], deal: dict[str, Any],
                        remote: dict[str, Any], sent_remote_ids: set[str], *, received: float | None = None) -> int:
        """Исключает эхо по sent_remote_ids и измеряет доставку от получения истории received."""
        if remote.get("event") or not remote.get("message"):
            return 0
        message_id = stable_id(deal["id"], "incoming", str(remote["id"]))
        record = self.store.get("message", message_id)
        from_self = remote.get("user_username") == account["username"]
        skip = (remote.get("date_added", 0) <= account["since"]
                or (from_self and str(remote["id"]) in sent_remote_ids))
        recover_own = (record and not record.get("text_purged_at")
                       and record["status"] == "baseline" and from_self and not skip)
        if record and record["status"] not in {"pending", "translation_failed"} and not recover_own:
            return 0
        if not record:
            record = {"id": message_id, "owner_id": account["owner_id"], "deal_id": deal["id"],
                      "source": "incoming", "external_id": str(remote["id"]),
                      "sender": remote.get("user_username"),
                      "original": remote["message"], "translated": "", "created_at": remote.get("date_added", 0),
                      "status": "baseline" if skip else "pending"}
            self.store.put("message", record, new_only=True)
        if skip:
            return 0
        if not remote.get("user_username"):
            raise MarketError("uex_missing_sender")
        record["sender"] = remote["user_username"]
        if recover_own:
            record["status"] = "pending"
            self.store.put("message", record)
        started = time.monotonic()
        enabled = not from_self and self.conversation_preferences(account["owner_id"]).translation_enabled
        if not enabled:
            record.update(translated="", message_language=None, translation_unavailable=False)
        elif not record.get("translation_ready"):
            try:
                translated = await self.translator.translate_incoming(
                    record["original"], (deal["title"], deal["peer"]),
                    context={"item": deal["title"], "quality": deal.get("quality"),
                             "player_action": deal.get("trade_type")})
            except TranslationError as exc:
                record.update(translated="", message_language=None, translation_unavailable=True)
                LOGGER.warning("Перевод входящего недоступен message=%s reason=%s", record["id"], exc.code)
            else:
                record.update(translated=translated.text, message_language=translated.language,
                              translation_unavailable=False)
        # Повтор после отказа Discord пользуется готовым текстом даже после перезапуска.
        record.update(status="pending", translation_ready=True)
        language = record.get("message_language")
        translated_at = time.monotonic()
        record["show_original"] = bool(record["translated"] and record["translated"] != record["original"])
        self.store.put("message", record)
        current = await self.account(account["owner_id"])
        self._check_connection(account)
        if current["username"] != deal["account"]:
            raise PermissionError("Подключён другой аккаунт UEX")
        deal["thread_id"] = await self.sink.thread(deal)
        deal["paused"] = False
        self.store.put("deal", deal)
        record["status"] = "sending"
        self.store.put("message", record)
        try:
            record["display_id"] = await self.sink.incoming(deal, record)
        except DiscordBackoff:
            # Адаптер подтверждает, что ещё ни одна часть сообщения не ушла.
            record["status"] = "pending"
            self.store.put("message", record)
            raise
        except Exception:
            record["status"] = "unknown"
            self.store.put("message", record)
            LOGGER.error("Результат доставки в Discord неизвестен message=%s; автоповтор отключён", record["id"])
            raise
        record["status"] = "delivered"
        self.store.put("message", record)
        language_order = (remote.get("date_added", 0), str(remote["id"]))
        if language and not from_self and language_order > tuple(deal.get("peer_language_order", ())):
            deal["peer_language"] = language
            deal["peer_language_order"] = list(language_order)
            self.store.put("deal", deal)
        created = record["created_at"]
        fetched = received or time.time()
        age = round((fetched - created) * 1000) if created else None
        total = round((time.time() - created) * 1000) if created else None
        translate_ms = round((translated_at - started) * 1000)
        discord_ms = round((time.monotonic() - translated_at) * 1000)
        LOGGER.info("Входящее доставлено deal=%s message=%s age_at_fetch_ms=%s translate_ms=%s discord_ms=%s total_ms=%s", deal["id"], record["id"], age, translate_ms, discord_ms, total)
        return 1

    async def reply(self, owner_id: str, deal_id: str, external_id: str, text: str) -> dict[str, Any]:
        """Отправляет text в сделку с настройками owner_id и сохраняет исход отправки."""
        if not text.strip() or len(text) > 2000:
            raise ValueError("Ответ должен содержать от 1 до 2000 символов")
        async with self._deal_locks.setdefault(deal_id, asyncio.Lock()):
            deal = await self.deal(owner_id, deal_id)
            if deal["own_closed"] or deal["peer_closed"]:
                raise ValueError("Сделка уже завершена тобой или собеседником")
            message_id = stable_id(deal_id, "outgoing", external_id)
            existing = self.store.get("message", message_id)
            if existing:
                return existing
            record = {"id": message_id, "owner_id": owner_id, "deal_id": deal_id,
                      "source": "outgoing", "external_id": external_id, "original": text,
                      "translated": "", "created_at": time.time(), "status": "pending"}
            self.store.put("message", record, new_only=True)
            preferences = self.conversation_preferences(owner_id)
            target = deal.get("peer_language", "en") if preferences.reply_in_peer_language else "en"
            try:
                if preferences.translation_enabled and target != "ru":
                    record["translated"] = await self.translator.translate(text, "ru", target,
                        (deal["title"], deal["peer"]), context={"item": deal["title"],
                        "quality": deal.get("quality"), "player_action": deal.get("trade_type")})
                account = await self.account(owner_id)
                if account["username"] != deal["account"]:
                    raise PermissionError("Подключён другой аккаунт UEX")
                record["status"] = "sending"
                self.store.put("message", record)
                record["remote_id"] = await self.market_for(account).send(account, self.vault.decrypt(account["secret"]),
                    deal["external_id"], record["translated"] or record["original"])
            except TranslationError as exc:
                record["status"] = "translation_failed"
                record["error"] = exc.code
                LOGGER.warning("Перевод исходящего не выполнен message=%s reason=%s", message_id, exc.code)
            except MarketError as exc:
                record["status"] = "unknown" if exc.uncertain else "failed"
                record["error"] = str(exc)
            except PermissionError:
                record["status"] = "failed"
                record["error"] = "access_changed"
            else:
                record["status"] = "delivered"
                deal["paused"] = False
                self.store.put("deal", deal)
            self.store.put("message", record)
            LOGGER.info("Исходящее завершено message=%s status=%s", message_id, record["status"])
            return record
