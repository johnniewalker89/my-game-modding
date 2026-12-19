"""Подтверждения LIVE из Dev Tracker и точные ссылки на патчноуты CIG."""

import re
from html.parser import HTMLParser
from urllib.parse import urljoin, urlsplit
from urllib.request import Request, urlopen

from patch_alerts.events import NOTES_URL

MAX_INDEX_BYTES = 1024 * 1024
TRACKER_URL = "https://robertsspaceindustries.com/en/community/devtracker"
VERSION = r"\d+\.\d+(?:\.\d+)?"
EXCLUDED = re.compile(r"\b(?:[A-Z]*PTU|Evocati|hotfix(?:es)?|RC\d*)\b", re.I)


class NotesLinks(HTMLParser):
    """Собирает видимый текст ссылок, не исполняя HTML или скрипты."""

    def __init__(self):
        """Создаёт пустой список ссылок официального индекса."""
        super().__init__(convert_charrefs=True)
        self.links = []
        self.href = None
        self.text = []

    def handle_starttag(self, tag, attrs):
        """Запоминает href начала ссылки из attrs."""
        if tag == "a":
            self.href = dict(attrs).get("href")
            self.text = []

    def handle_data(self, data):
        """Собирает видимые части data внутри ссылки."""
        if self.href:
            self.text.append(data)

    def handle_endtag(self, tag):
        """Сохраняет закончившуюся ссылку и её текст."""
        if tag == "a" and self.href:
            self.links.append((self.href, " ".join(self.text)))
            self.href = None


def version_tuple(value: str) -> tuple[int, ...]:
    """Сравнивает версии value, считая 4.10 и 4.10.0 одной версией."""
    parts = [int(part) for part in value.split(".")]
    while len(parts) > 2 and parts[-1] == 0:
        parts.pop()
    return tuple(parts)


def find_notes(html: str, version: str) -> str:
    """Возвращает только официальную ссылку с точной version; пустую при неоднозначности."""
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", version):
        return ""
    parser = NotesLinks()
    parser.feed(html)
    matches = set()
    for href, text in parser.links:
        found = re.search(r"Star\s+Citizen\s+Alpha\s+(\d+\.\d+(?:\.\d+)?)(?![\d.])", text, re.I)
        url = urljoin(NOTES_URL, href)
        parsed = urlsplit(url)
        if (not found or EXCLUDED.search(text) or EXCLUDED.search(parsed.path)
                or version_tuple(found[1]) != version_tuple(version)):
            continue
        if (parsed.scheme == "https" and parsed.netloc == "robertsspaceindustries.com"
                and re.fullmatch(r"/(?:en/)?comm-link/Patch-Notes/\d+-[A-Za-z0-9-]+", parsed.path)
                and not parsed.query and not parsed.fragment):
            matches.add(url)
    return next(iter(matches)) if len(matches) == 1 else ""


def latest_live(html: str) -> tuple[str, str] | None:
    """Ищет в HTML Dev Tracker явное объявление LIVE с согласованной версией."""
    parser = NotesLinks()
    parser.feed(html)
    posts = []
    for href, text in parser.links:
        url = urljoin(TRACKER_URL, href)
        if re.fullmatch(r"https://robertsspaceindustries\.com/spectrum/community/SC/forum/\d+/thread/[\w-]+/\d+/?", url):
            posts.append((url, " ".join(text.split())))
    if not posts:
        raise ValueError("invalid_devtracker_page")
    releases = []
    for url, text in posts:
        if "/forum/190048/" not in url or EXCLUDED.search(text) or EXCLUDED.search(url):
            continue
        title = re.search(rf"\bPatch Notes Star Citizen Alpha ({VERSION}) LIVE (?:Release|Patch) Notes\b", text, re.I)
        confirmation = re.search(
            rf"\bAlpha Patch ({VERSION}) has (?:now )?been released (?:on|onto|to) the LIVE Environment\b",
            text, re.I,
        )
        if not title or not confirmation:
            continue
        version = title[1]
        launcher = re.search(rf"\bVERSION\s+({VERSION})-LIVE\b", text, re.I)
        if version_tuple(confirmation[1]) != version_tuple(version):
            continue
        if launcher and version_tuple(launcher[1]) != version_tuple(version):
            continue
        releases.append((version, url))
    return max(releases, key=lambda pair: version_tuple(pair[0]), default=None)


def _read_page(url: str) -> str:
    """Читает ограниченную по размеру публичную страницу CIG по заданному URL."""
    request = Request(url, headers={"User-Agent": "SC-Companion/0.1"})
    with urlopen(request, timeout=8) as response:
        if response.geturl().rstrip("/") != url:
            raise ValueError("unexpected_cig_redirect")
        raw = response.read(MAX_INDEX_BYTES + 1)
    if len(raw) > MAX_INDEX_BYTES:
        raise ValueError("notes_index_too_large")
    return raw.decode("utf-8")


def fetch_live() -> tuple[str, str] | None:
    """Возвращает версию и ссылку на подтверждение из текущей ленты разработчиков."""
    return latest_live(_read_page(TRACKER_URL))


def fetch_notes(version: str) -> str:
    """Ищет version в публичном индексе и отличает недоступную страницу от отсутствия версии."""
    html = _read_page(NOTES_URL)
    if "/comm-link/Patch-Notes/" not in html:
        raise ValueError("invalid_notes_page")
    return find_notes(html, version)
