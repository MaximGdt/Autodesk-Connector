#!/usr/bin/env bash
# Проверка Мака разработчика перед работой. Ничего не устанавливает и не меняет, только смотрит.
# Запуск из корня репозитория: bash scripts/check-env.sh
# Код выхода 0 = можно работать, 1 = чего-то обязательного не хватает.
# Компьютер тестировщика (Windows, AutoCAD 2025) этот скрипт не проверяет.

set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="MaximGdt/Autodesk-Connector"
missing=()

# printf pads by bytes, not letters: pad by hand so Cyrillic columns line up.
pad() { local s="$1" w="$2"; printf '%s%*s' "$s" $(( w > ${#s} ? w - ${#s} : 0 )) ''; }
row() { printf '%s %s %s\n' "$(pad "$1" 9)" "$(pad "$2" 30)" "$3"; if [ -n "${4:-}" ]; then printf '          как исправить: %s\n' "$4"; fi; }
ok() { row "[OK]" "$1" "$2"; }
no() { row "[НЕТ]" "$1" "$2" "$3"; missing+=("$1"); }

echo
echo "ПРОВЕРКА МАКА"
printf -- '-%.0s' $(seq 1 90); echo

# 1. macOS
if [ "$(uname -s)" = "Darwin" ]; then
  ok "macOS" "$(sw_vers -productVersion) $(uname -m)"
else
  no "macOS" "это не Мак" "этот скрипт для Мака; на Windows есть scripts/check-env.ps1"
fi

# 2. .NET 8 SDK (сборка и тесты; надстройку для AutoCAD тоже собирает, но запустить её на Маке нельзя)
if command -v dotnet >/dev/null 2>&1 && dotnet --list-sdks 2>/dev/null | grep -q '^8\.'; then
  ok ".NET 8 SDK" "$(dotnet --list-sdks | grep '^8\.' | tail -1)"
elif [ -x "$HOME/.dotnet/dotnet" ] && "$HOME/.dotnet/dotnet" --list-sdks 2>/dev/null | grep -q '^8\.'; then
  no ".NET 8 SDK в терминале" "стоит в ~/.dotnet, но команда dotnet не находится" \
     "человек сам добавляет в ~/.zprofile строки: export DOTNET_ROOT=\"\$HOME/.dotnet\" / export PATH=\"\$HOME/.dotnet:\$PATH\" / export DOTNET_CLI_TELEMETRY_OPTOUT=1 — и открывает новый терминал"
else
  no ".NET 8 SDK" "не найден" "официальный архив Microsoft в ~/.dotnet (около 0,6 ГБ); агент ставит только с разрешения"
fi

# 3. Git и автор коммитов
if command -v git >/dev/null 2>&1; then
  ok "Git" "$(git --version)"
  name="$(git config user.name 2>/dev/null)"
  email="$(git config user.email 2>/dev/null)"
  if [ -n "$name" ] && [ -n "$email" ]; then
    ok "Git: автор коммитов" "$name <$email>"
  else
    no "Git: автор коммитов" "Git не знает имя или почту" "человек сам: git config --global user.name \"Имя Фамилия\" и git config --global user.email \"почта из GitHub\""
  fi
else
  no "Git" "не найден" "xcode-select --install"
fi

# 4. Папка проекта — клон с историей, а не распакованный ZIP
if [ "$(git -C "$ROOT" rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ]; then
  ok "Папка проекта в Git" "$ROOT"
else
  no "Папка проекта в Git" "нет истории Git (распакован ZIP?)" "git clone https://github.com/$REPO.git ~/Autodesk-Connector"
fi

# 5. GitHub CLI: следить за сборками в GitHub Actions
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  ok "GitHub CLI (gh)" "есть, вход выполнен"
else
  no "GitHub CLI (gh)" "нет или не выполнен вход" "brew install gh, затем человек сам: gh auth login --web"
fi

# 6. Право отправлять изменения в GitHub (пробная отправка, ничего не меняет)
if GIT_TERMINAL_PROMPT=0 git -C "$ROOT" push --dry-run origin HEAD >/dev/null 2>&1; then
  ok "Отправка в GitHub" "пробная отправка (--dry-run) прошла"
else
  no "Отправка в GitHub" "GitHub не пустил на запись" "см. docs/TROUBLESHOOTING.md, строка «Отправка в GitHub»"
fi

# 7. Свободное место: .NET (~0,6 ГБ), пакеты (~0,1 ГБ), сборка (~0,1 ГБ) с запасом
free_gb="$(df -g "$ROOT" | awk 'NR==2 {print $4}')"
if [ "${free_gb:-0}" -ge 2 ]; then
  ok "Свободное место" "${free_gb} ГБ"
else
  no "Свободное место" "${free_gb:-?} ГБ, нужно минимум 2" "освободи место на диске"
fi

printf -- '-%.0s' $(seq 1 90); echo
if [ "${#missing[@]}" -eq 0 ]; then
  echo "ИТОГ: всё обязательное на месте, можно работать."
  exit 0
else
  printf 'ИТОГ: не хватает обязательного: %s.\n' "$(IFS=,; echo "${missing[*]}" | sed 's/,/, /g')"
  exit 1
fi
