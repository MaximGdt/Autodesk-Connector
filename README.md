# Autodesk Connector: Claude ↔ AutoCAD 2025

Локальный коннектор, через который Claude Desktop чертит в запущенном AutoCAD 2025: по описанию, эскизу или референсу, с нуля или правками существующего чертежа. Работает только на этом компьютере: не открывает портов, ничего не отправляет в сеть и выполняет только фиксированный список безопасных действий.

```
Claude Desktop ──► autocad-mcp-server.exe ──named pipe──► надстройка в AutoCAD ──► чертёж
```

## Кто что делает

| Роль | Где | Что делает |
| --- | --- | --- |
| Разработчик (Максим) с агентом Claude Code | Мак | Код, сборка, автотесты, отправка в ветку `dev` |
| GitHub Actions | серверы GitHub с Windows | Сборка и тесты на Windows (`windows`), установщик и расширение для тестировщика (`package`) |
| Тестировщик | Windows с полным AutoCAD 2025 | Ставит сборку, проходит сценарии в AutoCAD и Claude Desktop, присылает результат |

## С чего начать

| Кто ты | Что читать |
| --- | --- |
| Разработчик на Маке | Открыть эту папку в Claude Code и написать «Начинаем». Агент читает `CLAUDE.md` → `PLAN.md` |
| Тестировщик на Windows | Инструкция для тестировщика (ссылку прислал Максим) |
| Ревьюер | `docs/SECURITY.md`, `docs/ARCHITECTURE.md` |

## Что внутри

| Путь | Что это |
| --- | --- |
| `src/AutocadMcp.Core` | Общие правила: протокол, проверка запросов, безопасные пути, журнал, настройки |
| `src/AutocadMcp.Plugin` | Надстройка для AutoCAD 2025 (.NET 8) |
| `src/AutocadMcp.Server` | MCP-сервер для Claude Desktop + самопроверка `--smoke` |
| `tests/` | Автотесты: логика, скорость, безопасность |
| `packaging/`, `scripts/` | Установщик, расширение `.mcpb`, проверка Мака (`check-env.sh`), упаковка (`package.ps1`, запускает GitHub Actions) |
| `docs/` | Инструменты, безопасность, приёмка, решение проблем |
| `skill/` | Навык «Черчение» для Claude: знания по ДСТУ/ДБН (`autocad-drafting/`), задачи для проверки (`evals/`), как работать с навыком (`README.md`) |
| `.claude/` | Права агента и скиллы `/check-env`, `/build-test`, `/live-test`, `/add-tool`, `/package`, `/rollback`, `/help-request` |

## Команды

На Маке, из папки проекта:
```
bash scripts/check-env.sh
dotnet build AutocadMcp.sln -c Release
dotnet test AutocadMcp.sln -c Release --no-build
```

Установщик собирает GitHub Actions при каждой отправке в GitHub (задание `package`), его забирают со страницы сборки. Это один файл: он проверяет компьютер (AutoCAD закрыт, версия 2025, права), ставит надстройку и в конце подключает расширение к Claude Desktop.

У тестировщика на Windows, с запущенным AutoCAD и новым пустым чертежом:
```
.\autocad-mcp-server.exe --smoke
```

В AutoCAD: `MCPSTATUS` — состояние, `MCPSTOP` — немедленно выключить доступ Claude, `MCPSTART` — включить, `MCPLOG` — архив журналов на Рабочий стол, чтобы прислать разработчику.
