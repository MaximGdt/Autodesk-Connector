#!/usr/bin/env bash
# Собирает навык для Claude в ZIP на Маке, чтобы быстро отдать новую версию знаний
# без полной сборки коннектора. Полная сборка для тестировщика (GitHub Actions) кладёт
# такой же ZIP в архив сборки сама.
# Запуск из любой папки: bash /Users/gm/Autodesk-Connector/scripts/pack-skill.sh
# Результат: artifacts/autocad-drafting-skill.zip (папка artifacts/ не попадает в Git).
# Загрузка в Claude: Настройки → Customize → Skills → «+» → «Upload a skill» → этот ZIP.

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL="autocad-drafting"
OUT="$ROOT/artifacts/$SKILL-skill.zip"

[ -f "$ROOT/skill/$SKILL/SKILL.md" ] || { echo "Нет $ROOT/skill/$SKILL/SKILL.md" >&2; exit 1; }
mkdir -p "$ROOT/artifacts"
rm -f "$OUT"
# В корне архива должна быть папка навыка с тем же именем, что и в SKILL.md (требование Claude).
(cd "$ROOT/skill" && zip -q -r -X "$OUT" "$SKILL" -x '*.DS_Store')
echo "Готово: $OUT ($(du -h "$OUT" | cut -f1))"
unzip -l "$OUT" | sed -n '4,$p' | sed '$d' | sed '$d' | awk '{print "  " $4}'
