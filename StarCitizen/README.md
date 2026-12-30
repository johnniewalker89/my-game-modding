# Star Citizen

Моды и инструменты для Star Citizen.

## SC Companion

[SC Companion](SC_Companion/README.md) — Discord-сервис для Star Citizen:
**SC Trader** для торговли и переписок UEX и **SC Patches** для уведомлений о патчах.
Торговый модуль работает в облаке; локальный Docker служит резервом.
SC Patches подготовлен в [локальном модуле](SC_Patch_Alerts/README.md); его облачная доставка
включается при установке общего пакета и отдельной настройке webhook.
Прежние технические пути торгового модуля сохранены.

Лицензия кода бота — [AGPL-3.0-only](SC_Discord_Trader/LICENSE-SCOPE.md);
бренд и сторонние материалы имеют отдельные условия.

## Скачать

### SC Mod Launcher

**[Скачать SC Mod Launcher 2.1.19 для Windows (ZIP)](https://github.com/johnniewalker89/my-game-modding/releases/download/sc-mod-launcher-v2.1.19/SC_Mod_Launcher_2.1.19.zip)** · [Страница релиза](https://github.com/johnniewalker89/my-game-modding/releases/tag/sc-mod-launcher-v2.1.19) · [Подробная инструкция](SC_Mod_Launcher/README.md)

Лаунчер добавляет подсказки прямо в игру на русском или английском языке.

- **Майнинг и крафт** — где добывать ресурсы, что из них собрать, где переработать или продать руду. В описаниях предметов видны состав и ТТХ.
- **Квесты и рецепты** — чертежи в наградах, репутация и выгодные контракты. В заказах Wikelo отдельно показано, сколько предметов нужно для прямой сдачи и для крафта под каждый корабль.

#### Как начать

1. Извлеките из ZIP папку `SC_Mod_Launcher`, запустите в ней `SC_Mod_Launcher.exe` и проверьте путь к `StarCitizen\LIVE`.
2. На вкладке **Локализация** выберите язык игры. Для русского установите или обновите [RuSC](https://github.com/n1ghter/StarCitizenRu). Для английского лаунчер возьмёт текст из игры. Удалять RuSC не нужно.
3. На вкладке **Модули** выберите подсказки. Нажмите **Проверить**, затем **Применить в LIVE**.

Перед применением лаунчер создаёт резервную копию. Откат доступен на вкладке **Backup**. После обновления лаунчера примените модули заново.

<details>
<summary>Сборка игры, источники данных и SHA-256 архива</summary>

Star Citizen `5.0.0-LIVE.13486822` · стартовая копия RuSC `5.0.0-v148`. SCMDB и UEX обновлены перед сборкой. Для ТТХ взяты 474 карточки Star Citizen Wiki от 30 декабря для той же версии игры.

```text
88C75DE1523D130BC5B12D5AFAF38A2FA0BD970F269BBA1AAD8A4D830B2BBB4F
```

</details>

[Лицензия кода лаунчера — GNU GPL v3 only](SC_Mod_Launcher/LICENSE-SCOPE.md). Для брендинга SCM и сторонних материалов действуют отдельные условия.

This is an unofficial Star Citizen fan project, not affiliated with the Cloud Imperium group of companies. All content not authored by the project is property of its respective owners. [Official Star Citizen website](https://robertsspaceindustries.com/).

## Как выглядит SC Mod Launcher в игре

### Квесты и рецепты

В названии контракта видны метки на выбранном языке игры.

| Русский | English | Значение |
| --- | --- | --- |
| `[Ч]` | `[BP]` | В награде есть выбранный чертёж |
| `[Ч?]` | `[BP?]` | Чертёж есть только в части вариантов контракта |
| `[А]` | `[A]` | Контракт для асов-пилотов |
| `[С]` | `[S]` | В награде есть скрипты |

<table>
  <tr>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-contract-recipes.png" alt="Метки контрактов, репутация и список доступных чертежей"></td>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-wikelo-item-orders.png" alt="Wikelo-заказы в описании предмета"></td>
  </tr>
</table>

### Репутация

В контракте видно, сколько репутации даст задание, а в карьере — сколько нужно для следующего ранга.

<table>
  <tr>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-farm-contract-highlight.png" alt="Репутация и скрипты в списке контрактов"></td>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-reputation-ranks.png" alt="Пороги рангов в разделе репутации"></td>
  </tr>
</table>

### Майнинг и крафт

На карте видны ресурсы по способам добычи и доступные рецепты. На станциях — бонусы и штрафы переработки.

<table>
  <tr>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-item-craft-composition.png" alt="Состав предмета в инвентаре"></td>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-mining-map-hints.png" alt="Подсказки добычи и крафта на карте Mobiglas"></td>
  </tr>
  <tr>
    <td colspan="2"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-mining-refinery-ruin.png" alt="Бонусы переработки на станции Ruin"></td>
  </tr>
</table>

### Общие подсказки предметов

ТТХ оружия и корабельных компонентов берутся из Star Citizen Wiki. На скриншотах показан пример оформления.

<table>
  <tr>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-erkul-weapon-passport.png" alt="ТТХ оружия в инвентаре"></td>
    <td width="50%"><img src="SC_Mod_Launcher/docs/images/sc-mod-launcher-erkul-component-passport.png" alt="ТТХ компонентов на корабле"></td>
  </tr>
</table>

## SC Route Helper

Вспомогательный инструмент для диагностики сетевой ошибки `30000` и подготовки zapret bat на основе уже рабочего bat-файла.

1. Установите и настройте [zapret](https://github.com/flowseal/zapret-discord-youtube), чтобы у вас уже был рабочий zapret `.bat`.
2. Скачайте `SC_Route_Helper_v1.0.0.zip` на странице [Releases](https://github.com/johnniewalker89/my-game-modding/releases/tag/sc-route-helper-v1.0.0).
3. Распакуйте архив.
4. Запустите `SC_Route_Helper.bat`.
5. Выберите папку `StarCitizen\LIVE`.
6. Выберите рабочий zapret `.bat`, на основе которого нужно создать новый.
7. Нажмите `Проверить игру`.
8. Нажмите `Начать запись`, запустите Star Citizen и доведите игру до ошибки `30000`.
9. Вернитесь в helper и нажмите `Остановить и разобрать`.
10. Нажмите `Создать bat` и запускайте созданный `_SC_...bat` вместо старого.

Подробности: [SC_Route_Helper/README.md](SC_Route_Helper/README.md).

