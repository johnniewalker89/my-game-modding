"""Настройки одного локального экземпляра сервиса."""

import os
import re
from dataclasses import dataclass, field
from datetime import time
from pathlib import Path


@dataclass(frozen=True)
class Settings:
    """Хранит режим, пути и подключения; секреты исключены из repr."""

    mode: str = "demo"
    data_dir: Path = Path("data")
    translator: str = "libretranslate"
    translate_url: str = "http://translator:5000"
    discord_token: str = field(default="", repr=False)
    uex_app_token: str = field(default="", repr=False)
    guild_id: int = 0
    channel_id: int = 0
    role_id: int = 0
    send_mode: str = "test"
    listing_mode: str = "test"
    azure_key: str = field(default="", repr=False)
    azure_region: str = ""
    groq_key: str = field(default="", repr=False)
    groq_model: str = "openai/gpt-oss-120b"
    cloudflare_account_id: str = field(default="", repr=False)
    cloudflare_api_token: str = field(default="", repr=False)
    hosting_reminder_user_id: int = 0
    hosting_reminder_url: str = ""
    backup_time: str = ""

    @classmethod
    def from_env(cls) -> "Settings":
        """Читает только собственные TRADER_* переменные и проверяет режим."""
        settings = cls(
            mode=os.getenv("TRADER_MODE", "demo"),
            data_dir=Path(os.getenv("TRADER_DATA_DIR", "data")),
            translator=os.getenv("TRADER_TRANSLATOR", "libretranslate"),
            translate_url=os.getenv("TRADER_TRANSLATE_URL", "http://translator:5000"),
            discord_token=os.getenv("TRADER_DISCORD_TOKEN", ""),
            uex_app_token=os.getenv("TRADER_UEX_APP_TOKEN", ""),
            guild_id=int(os.getenv("TRADER_GUILD_ID") or 0),
            channel_id=int(os.getenv("TRADER_CHANNEL_ID") or 0),
            role_id=int(os.getenv("TRADER_ROLE_ID") or 0),
            send_mode=os.getenv("TRADER_UEX_SEND_MODE", "test"),
            listing_mode=os.getenv("TRADER_UEX_LISTING_MODE", "test"),
            azure_key=os.getenv("TRADER_AZURE_KEY", ""),
            azure_region=os.getenv("TRADER_AZURE_REGION", ""),
            groq_key=os.getenv("TRADER_GROQ_API_KEY", ""),
            groq_model=os.getenv("TRADER_GROQ_MODEL", "openai/gpt-oss-120b"),
            cloudflare_account_id=os.getenv("TRADER_CLOUDFLARE_ACCOUNT_ID", "").strip(),
            cloudflare_api_token=os.getenv("TRADER_CLOUDFLARE_API_TOKEN", "").strip(),
            hosting_reminder_user_id=int(os.getenv("TRADER_HOSTING_REMINDER_USER_ID") or 0),
            hosting_reminder_url=os.getenv("TRADER_HOSTING_REMINDER_URL", ""),
            backup_time=os.getenv("TRADER_BACKUP_TIME", ""),
        )
        if settings.mode not in {"demo", "live"}:
            raise ValueError("TRADER_MODE должен быть demo или live")
        if settings.translator not in {"libretranslate", "azure", "groq", "cloudflare"}:
            raise ValueError("Неизвестный переводчик")
        if settings.send_mode not in {"test", "production"}:
            raise ValueError("TRADER_UEX_SEND_MODE должен быть test или production")
        if settings.listing_mode not in {"test", "production"}:
            raise ValueError("TRADER_UEX_LISTING_MODE должен быть test или production")
        if settings.mode == "live" and not all(
            [settings.discord_token, settings.uex_app_token, settings.guild_id,
             settings.channel_id, settings.role_id]
        ):
            raise ValueError("Для live нужны токены Discord/UEX и ID сервера, канала, роли")
        if settings.translator == "azure" and not settings.azure_key:
            raise ValueError("Для Azure нужен TRADER_AZURE_KEY")
        if settings.translator == "groq" and not (settings.groq_key and settings.groq_model):
            raise ValueError("Для Groq нужны TRADER_GROQ_API_KEY и TRADER_GROQ_MODEL")
        if settings.translator == "cloudflare" and not (
            re.fullmatch(r"[a-fA-F0-9]{32}", settings.cloudflare_account_id)
            and re.fullmatch(r"[!-~]+", settings.cloudflare_api_token)
        ):
            raise ValueError("Для Workers AI нужны TRADER_CLOUDFLARE_ACCOUNT_ID и TRADER_CLOUDFLARE_API_TOKEN")
        if bool(settings.hosting_reminder_user_id) != bool(settings.hosting_reminder_url):
            raise ValueError("Для напоминания нужны TRADER_HOSTING_REMINDER_USER_ID и TRADER_HOSTING_REMINDER_URL")
        if settings.backup_time:
            if len(settings.backup_time) != 5:
                raise ValueError("TRADER_BACKUP_TIME задаётся как ЧЧ:ММ в часовом поясе процесса")
            time.fromisoformat(settings.backup_time)
        return settings
