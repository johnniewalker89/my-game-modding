"""Контракт Workers AI и поведение при отказах без сети и рабочих ключей."""

import asyncio
import json
import os
import tempfile
import time
import unittest
from email.utils import formatdate
from pathlib import Path
from unittest.mock import patch

import httpx

from trader.config import Settings
from trader.store import Store
from trader.translation import IncomingTranslation, TranslationError, Translator


def completion(text, language=None):
    result = {"translation": text}
    if language:
        result["source_language"] = language
    return httpx.Response(200, json={"usage": {"neurons": 21.25}, "choices": [
        {"finish_reason": "stop", "message": {"content": json.dumps(result)}}]})


class WorkersAITests(unittest.IsolatedAsyncioTestCase):
    """Использует один и тот же адаптер для ответов и определения языка."""

    def adapter(self, handler, store=None):
        client = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        self.addAsyncCleanup(client.aclose)
        return Translator(client, "cloudflare", "http://unused", cloudflare_account_id="a" * 32,
                          cloudflare_api_token="private-test-token", store=store)

    async def test_short_han_language_requires_provider_confirmation(self):
        """Два иероглифа при уверенном zh дают язык ответа. Неопределённый ответ его не меняет."""
        for raw, detected, expected in (("可以", "zh", "zh"), ("山 山", "und", None), ("山 山", "ja", None)):
            with self.subTest(detected=detected):
                translator = self.adapter(lambda req: completion("Можно", detected))
                self.assertEqual((await translator.translate_incoming(raw)).language, expected)

    def test_requires_scoped_configuration(self):
        with patch.dict(os.environ, {"TRADER_TRANSLATOR": "cloudflare"}, clear=True):
            with self.assertRaises(ValueError):
                Settings.from_env()
            os.environ["TRADER_CLOUDFLARE_API_TOKEN"] = "private-test-token"
            for value in ("invalid/path", "a" * 31, ""):
                os.environ["TRADER_CLOUDFLARE_ACCOUNT_ID"] = value
                with self.assertRaises(ValueError):
                    Settings.from_env()
            os.environ["TRADER_CLOUDFLARE_ACCOUNT_ID"] = "a" * 32
            settings = Settings.from_env()
            self.assertNotIn("private-test-token", repr(settings))
            self.assertNotIn("a" * 32, repr(settings))

    async def test_chinese_both_ways_and_short_ambiguous_reply(self):
        def respond(request):
            self.assertEqual(str(request.url), "https://api.cloudflare.com/client/v4/accounts/"
                             + "a" * 32 + "/ai/v1/chat/completions")
            self.assertEqual(request.headers["Authorization"], "Bearer private-test-token")
            self.assertNotIn(b"private-test-token", request.content)
            data = json.loads(request.content)
            self.assertEqual(data["model"], "@cf/openai/gpt-oss-120b")
            self.assertEqual(data["response_format"]["type"], "json_schema")
            msg = json.loads(data["messages"][-1]["content"])
            if msg["source_language"] == "ru":
                self.assertEqual(msg["target_language"], "zh")
                self.assertEqual(list(msg["placeholders"].values()), ["30,000 aUEC", "1 SCU Copper"])
                return completion("价格为 ZXQ0QXZ，对应 ZXQ1QXZ。")
            self.assertEqual(msg["source_language"], "auto")
            if msg["text"] == "OK":
                return completion("ОК", "en")
            self.assertEqual(list(msg["placeholders"].values()), ["Q971"])
            return completion("Есть ZXQ0QXZ?", "zh")

        tr = self.adapter(respond)
        self.assertEqual(await tr.translate_incoming("还有Q971吗？"), IncomingTranslation("Есть Q971?", "zh"))
        self.assertIsNone((await tr.translate_incoming("OK")).language)
        self.assertEqual(await tr.translate("Цена 30,000 aUEC за 1 SCU Copper.", "ru", "zh", ("Copper",)),
                         "价格为 30,000 aUEC，对应 1 SCU Copper。")
        self.assertEqual(tr.diagnostics()["neurons"], 63.75)

    async def test_quota_shared_across_directions_restart_and_one_probe(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        store = Store(Path(temp.name) / "test.sqlite3")
        self.addCleanup(store.close)
        started, release = asyncio.Event(), asyncio.Event()
        calls = []

        async def handler(request):
            calls.append(request)
            if len(calls) == 1:
                return httpx.Response(429, headers={"Retry-After": "864"}, json={"error": "private text"})
            started.set()
            await release.wait()
            return completion("Готово", "fr")

        tr = self.adapter(handler, store)
        with self.assertRaises(TranslationError):
            await tr.translate_incoming("Bonjour")
        self.assertEqual(tr.diagnostics()["limited"], 1)
        resume = tr.diagnostics()["resume_at"]
        self.assertAlmostEqual(resume, time.time() + 864, delta=2)
        tr = self.adapter(handler, store)
        with self.assertRaises(TranslationError):
            await tr.translate("Куплю", "ru", "en")
        self.assertEqual(len(calls), 1)
        with patch("trader.translation_http.time.time", return_value=resume + 1):
            task = asyncio.create_task(tr.translate_incoming("Bonjour"))
            await asyncio.wait_for(started.wait(), 1)
            with self.assertRaises(TranslationError):
                await tr.translate_incoming("Bonjour")
            release.set()
            self.assertEqual((await task).text, "Готово")
        self.assertEqual(len(calls), 2)
        self.assertIsNone(self.adapter(handler, store).diagnostics()["resume_at"])
        self.assertNotIn("private", str(store.all("translation_limit")))

    async def test_http_date_and_retry_after_on_busy_server(self):
        deadline = int(time.time()) + 600
        tr = self.adapter(lambda req: httpx.Response(503, headers={"Retry-After": formatdate(deadline, usegmt=True)}))
        with self.assertRaises(TranslationError):
            await tr.translate_incoming("Bonjour")
        self.assertEqual(tr.diagnostics()["resume_at"], deadline)
        self.assertEqual(tr.diagnostics()["attempts"], 1)

    async def test_slow_provider_respects_total_budget_and_cancel(self):
        async def stalled(request):
            await asyncio.Event().wait()

        tr = self.adapter(stalled)
        with patch("trader.translation_http.TRANSLATION_TIMEOUT", 0.02), self.assertRaises(TranslationError):
            await asyncio.wait_for(tr.translate_incoming("你好"), timeout=1)
        task = asyncio.create_task(tr.translate_incoming("你好"))
        await asyncio.sleep(0)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task

    @patch("trader.translation_http.asyncio.sleep")
    async def test_recover_on_fifth_retry(self, sleep):
        responses = iter([httpx.Response(502) for _ in range(5)] + [completion("Готово", "fr")])
        tr = self.adapter(lambda req: next(responses))
        self.assertEqual((await tr.translate_incoming("Bonjour")).text, "Готово")
        self.assertEqual(tr.diagnostics()["retries"], 5)
        self.assertEqual(sleep.await_count, 5)

    async def test_changed_price_rejected_without_retry(self):
        tr = self.adapter(lambda req: completion("Цена 999 aUEC", "zh"))
        with self.assertRaises(TranslationError) as error:
            await tr.translate_incoming("报价为300 aUEC")
        self.assertEqual(error.exception.code, "protected_values_changed")
        self.assertEqual(tr.diagnostics()["attempts"], 1)

    async def test_chinese_price_inversion_rejected_even_with_intact_numbers(self):
        tr = self.adapter(lambda req: completion("ZXQ0QXZ的价格为ZXQ1QXZ。"))
        with self.assertRaises(TranslationError) as error:
            await tr.translate("Цена 30,000 aUEC за 1 SCU Copper.", "ru", "zh", ("Copper",))
        self.assertEqual(error.exception.code, "protected_values_changed")
