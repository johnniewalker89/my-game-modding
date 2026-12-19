"""Контроль пропуска 5.0 на границе CIG, RSS, постоянной очереди и Discord."""

import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

from patch_alerts.config import NewsSettings
from patch_alerts.delivery import WebhookClient, WebhookError
from patch_alerts.events import parse_feed
from patch_alerts.notes import find_notes, latest_live
from patch_alerts.scanner import observe, read_state, scan_live, scan_once, write_json
from patch_alerts.worker import NewsWorker, drain_once

NOW = datetime(2026, 12, 19, 8, tzinfo=timezone.utc)
POST = "/spectrum/community/SC/forum/190048/thread/star-citizen-alpha-5-0-live-release-notes/9313430"
ARTICLE = "/comm-link/Patch-Notes/21486-Star-Citizen-Alpha-50"
HOST = "https://robertsspaceindustries.com"
TRACKER = f"""<a href="{POST}" class="devpost">
    <span>Patch Notes</span><span>Star Citizen Alpha 5.0 LIVE Release Notes</span>
    <p>Alpha Patch 5.0 has now been released onto the LIVE Environment!
    VERSION 5.0.0-LIVE</p></a>"""
INDEX = f'<a href="{ARTICLE}"><div>Star Citizen Alpha 5.0</div></a>'
RSS = b"""<rss><channel><item><title>[Resolved] Live Deployment</title>
<link>https://status.robertsspaceindustries.com/issues/late-deployment/</link>
<pubDate>Sat, 19 Dec 2026 07:55:00 GMT</pubDate><category>2026-12-19 07:55:00</category>
<description>Alpha 5.0.0-live.123 was deployed.</description></item></channel></rss>"""
OLD_RSS = (Path(__file__).parent / "fixtures/rsi-status-2026-11-14.xml").read_bytes()


class LiveTests(unittest.TestCase):
    """Проверяет рабочий цикл в изолированной папке без сети и реального вебхука."""

    def setUp(self):
        """Готовит прежнюю активную историю, как при установке поверх 0.1.3."""
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.path = self.root / "state.json"
        self.client = Mock(spec=WebhookClient)
        self.client.send.return_value = "123"
        self.config = NewsSettings(True, self.root, 60, mention_role_id="4")
        seed = NOW - timedelta(days=10)
        state, _ = observe({"delivery_started_at": seed.isoformat()}, parse_feed(OLD_RSS, seed), seed)
        write_json(self.path, {**state, "last_modified": "fixture"})

    def test_tracker_filters_unconfirmed_test_hotfix_and_mismatched_builds(self):
        """Сигналом служит подтверждённый выпуск в официальной теме этой же версии."""
        self.assertEqual(latest_live(TRACKER), ("5.0", HOST + POST))
        self.assertEqual(find_notes(INDEX, "5.0.0"), HOST + ARTICLE)
        for html in (TRACKER.replace(" LIVE Release", " PTU Release"),
                     TRACKER.replace("has now been", "will be"),
                     TRACKER.replace("5.0.0-LIVE", "5.0.1-LIVE"),
                     TRACKER.replace("Patch 5.0", "Patch 5.1"),
                     TRACKER.replace("190048", "3"),
                     TRACKER.replace("LIVE Release", "LIVE Client Hotfix Release")):
            with self.subTest(html=html):
                self.assertIsNone(latest_live(html))
        for page in ("<html>login</html>", TRACKER.replace(POST, "https://example.invalid" + POST)):
            with self.assertRaises(ValueError):
                latest_live(page)
        for marker in ("Hotfix", "PTU", "Evocati", "EPTU", "RC1"):
            self.assertEqual(find_notes(INDEX.replace("5.0</", f"5.0 {marker}</"), "5.0"), "")

    def test_delivery_on_304_and_restart_with_late_rss(self):
        """Реальная цепочка разбора 5.0 даёт одну карточку с ролью даже после позднего RSS."""
        with patch("patch_alerts.scanner.datetime", wraps=datetime) as clock, \
                patch("patch_alerts.scanner.fetch_feed", side_effect=[(None, "fixture"), (RSS, "late")]), \
                patch("patch_alerts.notes._read_page", side_effect=[TRACKER, INDEX]) as get:
            clock.now.return_value = NOW
            first = NewsWorker(self.config, self.client).cycle()
            second = NewsWorker(self.config, self.client).cycle()
        self.assertEqual([first["state"], second["state"]], ["ok", "ok"])
        self.assertEqual(first["source"]["source_response"], 304)
        self.assertEqual(second["source"]["new_notices"], 0)
        self.assertEqual(get.call_count, 2)
        self.client.send.assert_called_once()
        payload = self.client.send.call_args.args[0]
        self.assertEqual(payload["content"], "<@&4>")
        self.assertEqual(payload["allowed_mentions"], {"parse": [], "roles": ["4"]})
        embed = payload["embeds"][0]
        self.assertEqual(embed["title"], "✅ Вышел патч LIVE · 5.0")
        self.assertEqual(embed["url"], HOST + POST)
        self.assertIn(HOST + ARTICLE, embed["description"])
        self.assertEqual(read_state(self.path)["notice_sequence"], 1)
        self.assertIn("https://status.robertsspaceindustries.com/issues/late-deployment/", read_state(self.path)["known"])

    def test_client_hotfix_without_maintenance_is_quiet(self):
        """Хотфикс клиента без обслуживания не создаёт ещё одну карточку релиза."""
        raw = RSS.replace(b"Alpha 5.0.0", b"Client hotfix Alpha 5.0.1")
        self.assertIsNone(parse_feed(raw, NOW)[0][1])

    def test_rss_first_and_repeated_tracker(self):
        """Первая запись RSS исключает повтор по Dev Tracker, включая запись с другой точностью."""
        with patch("patch_alerts.scanner.fetch_feed", return_value=(RSS, "late")):
            scan_once(self.root, NOW, activate=True)
        with patch("patch_alerts.notes._read_page", return_value=TRACKER) as get:
            scan_live(self.root, NOW)
            scan_live(self.root, NOW + timedelta(minutes=6))
        self.assertEqual(get.call_count, 2)
        self.assertEqual(read_state(self.path)["notice_sequence"], 1)

    def test_delayed_index_and_tracker_rollover(self):
        """Пост уходит с первой страницы до появления статьи, подтверждение остаётся на диске."""
        with patch("patch_alerts.notes.fetch_live", side_effect=[("5.0", HOST + POST), None]), \
                patch("patch_alerts.notes.fetch_notes", side_effect=["", HOST + ARTICLE]):
            scan_live(self.root, NOW)
            self.assertEqual(read_state(self.path)["notices"], [])
            scan_live(self.root, NOW + timedelta(minutes=6))
        self.assertEqual(read_state(self.path)["notices"][0]["delivery"], "pending")

    def test_initial_activation_silent_even_if_notes_are_late(self):
        """Первая установка запоминает текущую версию без рассылки старого релиза."""
        self.path.unlink()
        with patch("patch_alerts.scanner.fetch_feed", side_effect=[(OLD_RSS, "old"), (RSS, "late")]), \
                patch("patch_alerts.notes.fetch_live", return_value=("5.0", HOST + POST)), \
                patch("patch_alerts.notes.fetch_notes", side_effect=["", HOST + ARTICLE]):
            scan_once(self.root, NOW, activate=True)
            scan_live(self.root, NOW)
            scan_live(self.root, NOW + timedelta(minutes=6))
            scan_once(self.root, NOW + timedelta(minutes=7), activate=True)
        self.assertEqual(read_state(self.path)["notices"], [])

    def test_rss_timeout_does_not_block_live_and_unknown_is_not_replayed(self):
        """При сбое RSS подтверждённый выпуск обрабатывается, неизвестный исход не повторяется."""
        self.client.send.side_effect = WebhookError("timeout")
        with patch("patch_alerts.scanner.fetch_feed", side_effect=[TimeoutError(), (RSS, "late")]), \
                patch("patch_alerts.notes._read_page", side_effect=[TRACKER, INDEX]):
            first = NewsWorker(self.config, self.client).cycle()
            second = NewsWorker(self.config, self.client).cycle()
        self.assertEqual(first["source"]["state"], "degraded")
        self.assertEqual(first["live"]["state"], "ok")
        self.assertEqual(second["delivery"]["unknown"], 1)
        self.client.send.assert_called_once()

    def test_tracker_rate_limit_does_not_delay_maintenance(self):
        """Пауза CIG сохраняется после перезапуска, RSS продолжает сообщать об обслуживании."""
        error = HTTPError(HOST, 429, "busy", {"Retry-After": "720"}, None)
        with patch("patch_alerts.notes.fetch_live", side_effect=error) as get:
            status = scan_live(self.root, NOW)
            self.assertEqual(status["error"], "http_429")
            scan_live(self.root, NOW + timedelta(minutes=10))
            get.assert_called_once()
        maintenance = RSS.replace(b"Alpha 5.0.0-live.123 was deployed.", b"Maintenance complete.")
        with patch("patch_alerts.scanner.fetch_feed", return_value=(maintenance, "maintenance")):
            scan_once(self.root, NOW, activate=True)
        drain_once(self.root, self.client, NOW)
        self.assertEqual(self.client.send.call_args.args[0]["embeds"][0]["title"], "✅ Работы завершены")
