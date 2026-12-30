"""Независимый опрос списков UEX и ограниченные очереди сверки сделок."""

import asyncio
import logging
from collections import OrderedDict
from typing import Callable

from trader.discord_health import DiscordBackoff
from trader.marketplace import MarketError
from trader.service import DealCheck, TraderService

LOGGER = logging.getLogger(__name__)


class AccountQueue:
    """Обрабатывает изменившиеся сделки и фоновую сверку одного подключения."""

    def __init__(self, service: TraderService, account: dict, ready: Callable[[], bool]):
        """Привязывает очередь к одной версии подключения и проверке готовности Discord."""
        self.service = service
        self.account = account
        self.ready = ready
        self.state = service.scan_status[account["owner_id"]]
        self.urgent: OrderedDict[str, DealCheck] = OrderedDict()
        self.background: OrderedDict[str, DealCheck] = OrderedDict()
        self.running: dict[str, DealCheck] = {}
        self.workers: dict[str, asyncio.Task] = {}

    def update(self, checks: list[DealCheck]) -> None:
        """Заменяет устаревшие задания свежими, сохраняя порядок ожидания внутри очередей."""
        wanted = {check.deal_id for check in checks}
        for queue in (self.urgent, self.background):
            for key in queue.keys() - wanted:
                del queue[key]
        for check in checks:
            active = self.running.get(check.deal_id)
            if active:
                if active.urgent or not check.urgent or active.row == check.row:
                    continue
                # Новое сообщение не ждёт медленного фонового GET этой же сделки.
                active.superseded = True
            if check.urgent:
                self.background.pop(check.deal_id, None)
                self.urgent[check.deal_id] = check
            else:
                self.urgent.pop(check.deal_id, None)
                self.background[check.deal_id] = check
        self._count_pending()
        for name, queue in (("messages-1", self.urgent), ("messages-2", self.urgent), ("maintenance", self.background)):
            if queue and name not in self.workers:
                self.workers[name] = asyncio.create_task(self._drain(name, queue), name="uex-" + name)

    def _count_pending(self) -> None:
        """Обновляет число проверок, включая те, что уже выполняются."""
        self.state["pending"] = len(self.running) + len(self.urgent) + len(self.background)

    async def _drain(self, name: str, queue: OrderedDict[str, DealCheck]) -> None:
        """Читает по одной сделке из очереди, пока подключение остаётся активным."""
        owner = self.account["owner_id"]
        errors = self.state.setdefault("deal_errors", {})
        try:
            while queue and self.ready():
                key, check = queue.popitem(last=False)
                self.running[key] = check
                try:
                    if not await self.service.sink.allowed(owner, refresh=False):
                        return
                    await self.service.sync_deal(self.account, check)
                except (PermissionError, DiscordBackoff):
                    return
                except Exception as exc:
                    if check.superseded:
                        continue
                    quota = isinstance(exc, MarketError) and str(exc) == "requests_limit_reached"
                    errors[key] = "requests_limit_reached" if quota else type(exc).__name__
                    if quota:
                        return
                    LOGGER.warning("Сверка сделки не выполнена owner=%s deal=%s error_type=%s", owner, key, type(exc).__name__)
                finally:
                    if self.running.get(key) is check:
                        del self.running[key]
                    self._count_pending()
        finally:
            del self.workers[name]


class LivePolling:
    """Запускает не более одного запроса списка на владельца и обновляет очереди."""

    def __init__(self, service: TraderService, ready: Callable[[], bool]):
        """Использует сервис открытого runtime и готовность текущего клиента Discord."""
        self.service = service
        self.ready = ready
        self.queues: dict[str, AccountQueue] = {}
        self.scans: dict[str, asyncio.Task] = {}
        self.retiring: set[asyncio.Task] = set()
        self.closed = False
        self.service.schedule = self._schedule

    def _retire(self, owner: str) -> None:
        """Убирает старую очередь и учитывает её задачи до завершения начатой доставки."""
        queue = self.queues.pop(owner, None)
        if queue:
            queue.background.clear()
            queue.urgent.clear()
            for task in queue.workers.values():
                self.retiring.add(task)
                task.add_done_callback(self.retiring.discard)

    def _schedule(self, account: dict, checks: list[DealCheck]) -> None:
        """Ставит проверки в очередь актуального подключения после успешного чтения списка."""
        if self.closed:
            return
        owner = account["owner_id"]
        work = self.queues.get(owner)
        if work is None or work.account != account:
            self._retire(owner)
            work = AccountQueue(self.service, account, self.ready)
            self.queues[owner] = work
        work.update(checks)

    async def _scan(self, owner: str) -> None:
        """Получает один список owner, не задерживая соседей при сетевой ошибке."""
        try:
            await self.service.scan(owner)
        except (PermissionError, DiscordBackoff):
            pass
        except MarketError as exc:
            self.service.last_error = "UEX: " + str(exc)
            if str(exc) != "requests_limit_reached":
                LOGGER.warning("Не получен список сделок owner=%s error_type=%s", owner, type(exc).__name__)
        except Exception as exc:
            self.service.last_error = type(exc).__name__
            LOGGER.error("Сверка не выполнена owner=%s error_type=%s", owner, type(exc).__name__)
        finally:
            del self.scans[owner]

    def tick(self) -> None:
        """Начинает очередной опрос подключённых аккаунтов без накопления пропущенных тактов."""
        connected = self.service.connected_accounts()
        for owner in self.queues.keys() - connected.keys():
            self._retire(owner)
        for owner in connected:
            if owner not in self.scans:
                self.scans[owner] = asyncio.create_task(self._scan(owner), name="uex-list")

    async def close(self) -> None:
        """Останавливает задачи до закрытия клиента и хранилища."""
        self.closed = True
        tasks = [*self.scans.values(), *self.retiring]
        for queue in self.queues.values():
            tasks.extend(queue.workers.values())
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
