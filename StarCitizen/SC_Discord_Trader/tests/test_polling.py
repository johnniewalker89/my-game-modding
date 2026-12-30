"""Проверки очереди UEX и независимого опроса на локальных данных без сети."""

import asyncio
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

import discord
import httpx

from trader.marketplace import MarketError, UexMarketplace
from trader.polling import LivePolling
from trader.service import DemoSink, TraderService, stable_id
from trader.store import Store, Vault
from trader.translation import IncomingTranslation, TranslationError


class PollingTests(unittest.IsolatedAsyncioTestCase):
    """Проверяет реальный клиент двух приложений с подменённым транспортом."""

    async def asyncSetUp(self):
        """Подключает два фиктивных аккаунта и одну действующую переписку."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.store = Store(Path(folder.name) / "test.sqlite3")
        self.addCleanup(self.store.close)
        self.client = httpx.AsyncClient(transport=httpx.MockTransport(self.respond))
        self.addAsyncCleanup(self.client.aclose)
        self.market = UexMarketplace(self.client, "common", "test", interval=0)
        self.sink = DemoSink()
        self.sink.incoming = AsyncMock(wraps=self.sink.incoming)
        translator = AsyncMock()
        translator.translate_incoming.return_value = IncomingTranslation("Тест", "en")
        translator.translate.return_value = "test"
        self.service = TraderService(self.store, Vault(Path(folder.name) / "vault"), self.market, translator, self.sink)
        self.calls = []
        self.rows = []
        self.history = {}
        for owner in ("demo-1", "demo-2"):
            await self.service.connect(owner, owner, "app-" + owner)
        self.first = self.market.for_app_token("app-demo-1")
        self.second = self.market.for_app_token("app-demo-2")
        self.row = dict(id=1, id_listing=1, listing_title="Copper", is_listing_advertiser=True,
                        date_added=1, date_modified=1, client_username="peer")
        self.rows.append(self.row)
        await self.service.scan("demo-1")
        self.key = stable_id("demo-1", "demo-1", "1")
        self.polling = LivePolling(self.service, lambda: True)
        self.addAsyncCleanup(self.polling.close)
        self.calls.clear()

    def respond(self, request):
        """Возвращает только тестовые ответы и записывает очередность вызовов."""
        resource = request.url.path.strip("/").split("/")[-1]
        self.calls.append((request.method, resource))
        owner = request.headers.get("secret-key")
        if resource == "user":
            data = {"username": owner}
        elif resource == "marketplace_negotiations":
            data = self.rows if owner == "demo-1" else []
        elif resource == "marketplace_listings":
            data = {"id": request.url.params["id"], "operation": "sell"}
        elif request.method == "POST":
            data = {"id_message": 18}
        else:
            data = self.history.get(request.url.params["id_negotiation"], [])
        return httpx.Response(200, json={"status": "ok", "data": data})

    def add_message(self, number=1, deal=1):
        """Добавляет новое сообщение с указанным номером и обновляет дату сделки."""
        stamp = time.time() + number
        self.history.setdefault(str(deal), []).append(
            dict(id=number, user_username="peer", message="test", date_added=stamp))
        next(row for row in self.rows if row["id"] == deal)["date_modified"] = stamp

    async def drain(self):
        """Ждёт окончания заданий только текущего списка."""
        work = self.polling.queues["demo-1"]
        await asyncio.wait_for(asyncio.gather(*work.workers.values()), 2)

    async def test_mirrored_deal_owner_never_translates_or_reposts_after_thread_limit(self):
        """На обеих сторонах одной сделки только собеседник расходует один перевод."""
        self.add_message()
        self.history["1"][0].update(user_username="demo-1", message="还有货吗？")
        await self.service.scan("demo-2")
        account = await self.service.account("demo-2")
        original_thread = self.sink.thread

        async def open_thread(deal):
            if deal["owner_id"] == "demo-1":
                raise discord.RateLimited(240)
            return await original_thread(deal)

        self.sink.thread = AsyncMock(side_effect=open_thread)
        check, = self.service._plan(account, [dict(self.row, is_listing_advertiser=False,
                                                 advertiser_username="demo-1")], False)
        await asyncio.gather(self.service.sync_deal(account, check), self.service.scan("demo-1"))
        await self.drain()
        for _ in range(5):
            await self.service.scan("demo-1")
            await self.drain()
        self.assertEqual(self.sink.thread.await_count, 2)
        self.sink.incoming.assert_awaited_once()
        self.assertEqual(self.sink.incoming.await_args.args[1]["owner_id"], "demo-2")
        deal = self.store.get("deal", self.key)
        self.assertGreater(deal["discord_retry_at"], time.time() + 230)
        status = self.service.diagnostics()
        self.assertEqual(status["uex_errors"], [])
        self.assertEqual(status["discord_pending"], 1)
        self.assertEqual(status["discord_retry_at"], deal["discord_retry_at"])
        self.assertTrue(deal["sync_pending"])
        self.sink.thread.side_effect = original_thread
        self.store.put("deal", dict(deal, discord_retry_at=time.time() - 1))
        await self.service.scan("demo-1")
        await self.drain()
        self.service.translator.translate_incoming.assert_awaited_once()
        own = self.sink.incoming.await_args.args[1]
        self.assertEqual((own["owner_id"], own["original"], own["translated"], own["show_original"]),
                         ("demo-1", "还有货吗？", "", False))
        self.assertFalse(any(call[0] == "POST" for call in self.calls))
        self.assertNotIn("discord_retry_at", self.store.get("deal", self.key))
        self.assertEqual(self.service.diagnostics()["discord_pending"], 0)
        self.assertIsNone(self.service.diagnostics()["discord_retry_at"])

    async def test_cached_translation_survives_discord_pause_and_restart(self):
        """Сбой создания ветки сохраняет язык, таймер и готовый перевод. Сосед не ждёт."""
        self.add_message()
        self.service.translator.translate_incoming.return_value = IncomingTranslation("Есть в наличии?", "zh")
        self.sink.thread = AsyncMock(side_effect=[discord.RateLimited(200), "2", "1"])
        await self.service.scan("demo-1")
        await self.drain()
        self.rows.append(dict(self.row, id=2))
        self.add_message(deal=2)
        await self.service.scan("demo-1")
        await self.drain()
        self.sink.incoming.assert_awaited_once()
        self.assertEqual(self.sink.incoming.await_args.args[0]["external_id"], "2")
        service = TraderService(self.store, self.service.vault, self.market, self.service.translator, self.sink)
        self.assertEqual(await service.scan("demo-1", force=True), 0)
        self.assertEqual(service.diagnostics()["discord_pending"], 1)
        self.assertEqual(service.diagnostics()["uex_errors"], [])
        deal = self.store.get("deal", self.key)
        self.store.put("deal", dict(deal, discord_retry_at=0))
        self.assertEqual(await service.scan("demo-1"), 1)
        self.assertEqual(self.store.get("deal", self.key)["peer_language"], "zh")
        self.assertEqual(service.diagnostics()["discord_pending"], 0)
        self.assertEqual(service.translator.translate_incoming.await_count, 2)
        self.assertEqual(await service.scan("demo-1", force=True), 0)
        self.assertEqual(self.sink.incoming.await_count, 2)

    async def test_failed_legacy_incoming_recovers_only_once_even_during_outage(self):
        """Новая версия подхватывает недоставленное из 0.1.10 без нового события UEX."""
        self.add_message()
        item = self.history["1"][0]
        deal = self.store.get("deal", self.key)
        self.store.put("deal", dict(deal, modified=item["date_added"], checked_at=time.time()))
        msg = stable_id(self.key, "incoming", "1")
        self.store.put("message", dict(id=msg, owner_id="demo-1", deal_id=self.key, source="incoming",
                                       external_id="1", status="translation_failed", original=item["message"],
                                       translated="", created_at=item["date_added"]))
        service = TraderService(self.store, self.service.vault, self.market, self.service.translator, self.sink)
        service.translator.translate_incoming.side_effect = TranslationError()
        self.assertEqual(await service.scan("demo-1"), 1)
        record = self.store.get("message", msg)
        self.assertEqual((record["status"], record["translated"], record["show_original"]),
                         ("delivered", "", False))
        self.assertTrue(record["translation_unavailable"])
        service.translator.translate_incoming.side_effect = AssertionError("уже доставлено")
        self.assertEqual(await service.scan("demo-1", force=True), 0)
        self.sink.incoming.assert_awaited_once()

    async def test_slow_list_does_not_block_another_account_or_overlap_itself(self):
        """Три такта не размножают медленный запрос, сосед продолжает получать списки."""
        self.second.negotiations = AsyncMock(return_value=[])
        with patch.object(self.first, "negotiations", new=AsyncMock(side_effect=self.stalled_list)) as waiting:
            for _ in range(3):
                self.polling.tick()
                await asyncio.wait_for(self.polling.scans["demo-2"], 1)
            self.assertEqual(waiting.await_count, 1)
            self.assertEqual(self.second.negotiations.await_count, 3)
            pending = self.polling.scans["demo-1"]
            await self.polling.close()
            self.assertTrue(pending.cancelled())

    async def stalled_list(self, *args, **kwargs):
        """Держит запрос списка до отмены при завершении работы."""
        await asyncio.Event().wait()

    async def test_stalled_listing_allows_outgoing_and_other_incoming(self):
        """Пока карточка ждёт UEX, проходят ответ по её сделке и новое входящее другой."""
        deal = self.store.get("deal", self.key)
        deal["listing_checked_at"] = 0
        self.store.put("deal", deal)
        entered, release = asyncio.Event(), asyncio.Event()

        async def listing(listing_id, **kwargs):
            """Задерживает только фоновое чтение первой карточки."""
            if listing_id == "1":
                entered.set()
                await release.wait()
            return True

        self.first.listing_active = listing
        await self.service.scan("demo-1")
        await asyncio.wait_for(entered.wait(), 1)
        self.rows.append(dict(self.row, id=2, id_listing=2))
        self.add_message(deal=2)
        await self.service.scan("demo-1")
        sent = await asyncio.wait_for(self.service.reply("demo-1", self.key, "42", "да"), 1)
        self.assertEqual(sent["status"], "delivered")
        workers = self.polling.queues["demo-1"].workers
        await asyncio.wait_for(asyncio.gather(*(t for k, t in workers.items() if k != "maintenance")), 1)
        self.sink.incoming.assert_awaited_once()
        release.set()
        await self.drain()
        self.assertEqual(sent["remote_id"], "18")
        self.assertFalse(self.store.get("deal", self.key)["paused"])

    async def test_same_revision_retried_after_failed_history_and_restart(self):
        """Сбой после записи даты не скрывает сообщение при повторе или перезапуске."""
        self.add_message()
        with patch.object(self.first, "messages", side_effect=MarketError("uex_network")):
            await self.service.scan("demo-1")
            await self.drain()
        self.assertTrue(self.store.get("deal", self.key)["sync_pending"])
        await self.polling.close()
        self.service = TraderService(self.store, self.service.vault, self.market, self.service.translator, self.sink)
        self.polling = LivePolling(self.service, lambda: True)
        self.addAsyncCleanup(self.polling.close)
        with self.assertLogs("trader.service", level="INFO") as logs:
            await self.service.scan("demo-1")
            await self.drain()
        self.assertIn("total_ms=", " ".join(logs.output))
        self.assertIn("history_ms=", " ".join(logs.output))
        self.assertNotIn("sync_pending", self.store.get("deal", self.key))
        await self.service.scan("demo-1")
        await self.drain()
        self.sink.incoming.assert_awaited_once()

    async def test_new_message_supersedes_stalled_background_read_on_same_deal(self):
        """Поздняя фоновая история не блокирует свежую и не откатывает её отметку."""
        deal = self.store.get("deal", self.key)
        deal["checked_at"] = 0
        self.store.put("deal", deal)
        entered, release = asyncio.Event(), asyncio.Event()
        read = self.first.messages

        async def messages(*args, background=False):
            """Удерживает только старый, пустой ответ."""
            if background:
                entered.set()
                await release.wait()
                return []
            return await read(*args)

        self.first.messages = messages
        await self.service.scan("demo-1")
        await asyncio.wait_for(entered.wait(), 1)
        self.add_message()
        await self.service.scan("demo-1")
        workers = self.polling.queues["demo-1"].workers
        await asyncio.wait_for(workers["messages-1"], 1)
        self.sink.incoming.assert_awaited_once()
        release.set()
        await self.drain()
        saved = self.store.get("deal", self.key)
        self.assertEqual(saved["modified"], self.row["date_modified"])
        self.assertTrue(saved["thread_id"])
        self.assertFalse(self.service.is_scanning("demo-1"))

    async def test_new_conversation_delivers_when_listing_times_out(self):
        """Первое сообщение приходит без цены, позже карточка догружается без повтора."""
        self.rows.append(dict(self.row, id=2, id_listing=2))
        self.add_message(deal=2)
        with (patch("trader.service.NEW_LISTING_TIMEOUT", 0.01),
              patch.object(self.first, "listing_active", side_effect=self.stalled_list)):
            await self.service.scan("demo-1")
            await self.drain()
        key = stable_id("demo-1", "demo-1", "2")
        self.assertIsNone(self.store.get("deal", key)["current"])
        await self.service.scan("demo-1")
        await self.drain()
        self.assertTrue(self.store.get("deal", key)["current"])
        self.sink.incoming.assert_awaited_once()

    async def test_old_archive_retries_yield_to_new_messages(self):
        """Старые ветки, ожидающие архива, не занимают очередь новых ответов."""
        for number in range(2, 30):
            self.rows.insert(0, dict(self.row, id=number, date_closed=1))
            key = stable_id("demo-1", "demo-1", str(number))
            self.store.put("deal", dict(id=key, owner_id="demo-1", account="demo-1",
                                        own_closed=True, peer_closed=False, modified=1, thread_id=str(number),
                                        sync_pending=True))
        self.add_message()
        self.sink.archive = AsyncMock(side_effect=self.stalled_list)
        await self.service.scan("demo-1")
        workers = self.polling.queues["demo-1"].workers
        await asyncio.wait_for(workers["messages-1"], 1)
        self.sink.incoming.assert_awaited_once()
        self.assertFalse(workers["maintenance"].done())

    async def test_reconnect_discards_old_result(self):
        """После смены ключей результат прошлого чтения не доставляется."""
        entered, release = asyncio.Event(), asyncio.Event()
        original = self.first.messages

        async def messages(*args):
            """Ожидает повторного подключения с другим приложением."""
            entered.set()
            await release.wait()
            return await original(*args)

        self.first.messages = messages
        self.add_message()
        await self.service.scan("demo-1")
        await asyncio.wait_for(entered.wait(), 1)
        await self.service.connect("demo-1", "demo-1", "different-token")
        release.set()
        await self.drain()
        self.sink.incoming.assert_not_awaited()
        await self.service.scan("demo-1")
        await self.drain()
        self.sink.incoming.assert_awaited_once()

    async def test_slow_delivery_preserves_order_and_deduplicates(self):
        """Повторные списки во время перевода не дублируют сообщения одной ветки."""
        entered, release = asyncio.Event(), asyncio.Event()

        async def translate(*args, **kwargs):
            """Имитирует задержку перевода до появления второго сообщения."""
            entered.set()
            await release.wait()
            return IncomingTranslation("ответ", "en")

        self.service.translator.translate_incoming.side_effect = translate
        self.add_message()
        await self.service.scan("demo-1")
        await asyncio.wait_for(entered.wait(), 1)
        self.add_message(2)
        await self.service.scan("demo-1")
        release.set()
        await self.drain()
        await self.service.scan("demo-1")
        await self.drain()
        ids = [call.args[1]["external_id"] for call in self.sink.incoming.await_args_list]
        self.assertEqual(ids, ["1", "2"])

    async def test_reply_overtakes_queued_maintenance_and_cancel_is_safe(self):
        """Освободившийся слот получает ответ, отменённый запрос не мешает остальным."""
        async with self.first._rate_lock:
            listing = asyncio.create_task(self.first.listing_active("3"))
            cancelled = asyncio.create_task(self.first.negotiations({}, "demo-1"))
            sending = asyncio.create_task(self.first.send({}, "demo-1", "1", "reply"))
            await asyncio.sleep(0)
            cancelled.cancel()
            await asyncio.gather(cancelled, return_exceptions=True)
        await asyncio.wait_for(asyncio.gather(listing, sending), 1)
        self.assertEqual(self.calls, [("POST", "marketplace_negotiations_messages"), ("GET", "marketplace_listings")])
        self.assertFalse(self.first._waiting)

    async def test_quota_only_pauses_this_token_and_recovers(self):
        """Отказ 429 соблюдает Retry-After, сосед продолжает опрос, отправка не повторяется."""
        with patch.object(self.client, "request", return_value=httpx.Response(429, headers={"Retry-After": "75"})) as api:
            with self.assertRaisesRegex(MarketError, "requests_limit_reached"):
                await self.first.send({}, "demo-1", "1", "reply")
            self.assertGreater(self.first.paused_seconds, 74)
            with self.assertRaises(MarketError):
                await self.first.negotiations({}, "demo-1")
            api.assert_awaited_once()
        self.assertEqual(await self.second.negotiations({}, "demo-2"), [])
        self.assertEqual(self.service.diagnostics()["uex_quota"]["paused_apps"], 1)
        self.first._paused_until = 0
        self.assertEqual(await self.first.negotiations({}, "demo-1"), self.rows)
        self.assertEqual(self.service.diagnostics()["uex_quota"]["paused_apps"], 0)
