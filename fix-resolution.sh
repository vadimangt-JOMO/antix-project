#!/bin/sh
# fix-resolution.sh - восстановление родного 1024x600 на antix1 через штатный i915
# POSIX sh, antiX-26.1 (runit, i386), без systemd, без 915resolution.
# Использование: ./fix-resolution.sh | ./fix-resolution.sh --verify

set -eu

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

TARGET_MODE=1024x600
CKPT_ROOT=/var/backups/antix-checkpoints
GRUB_DEFAULT=/etc/default/grub

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

have_cmd() {
    command -v "$1" >/dev/null 2>&1
}

die() {
    printf 'ОШИБКА: %s\n' "$*" >&2
    exit 1
}

warn() {
    printf 'ПРЕДУПРЕЖДЕНИЕ: %s\n' "$*" >&2
}

verify_resolution() {
    i915_ok=0
    if [ -d /sys/module/i915 ]; then
        i915_ok=1
    elif have_cmd lsmod && lsmod 2>/dev/null | awk '$1 == "i915" {found=1} END {exit !found}'; then
        i915_ok=1
    fi

    if [ "$i915_ok" -eq 1 ]; then
        printf 'Проверка i915: модуль загружен\n'
    else
        printf 'Проверка i915: модуль НЕ загружен\n'
    fi

    x_ok=0
    if [ -S /tmp/.X11-unix/X0 ] && have_cmd xrandr; then
        if DISPLAY=:0 xrandr 2>/dev/null | awk -v m="$TARGET_MODE" '
            $1 == m { found = 1 }
            /\*/ { active = $1 }
            END { exit !found }
        '; then
            x_ok=1
            active=$(DISPLAY=:0 xrandr 2>/dev/null | awk '/\*/ {print $1; exit}')
            printf 'Проверка X (DISPLAY=:0): режим %s есть в списке, активный: %s\n' \
                "$TARGET_MODE" "${active:-не определён}"
        else
            printf 'Проверка X (DISPLAY=:0): режим %s не найден\n' "$TARGET_MODE"
        fi
    else
        printf 'Проверка X (DISPLAY=:0): X-сервер не запущен или xrandr недоступен\n'
    fi

    if [ "$i915_ok" -eq 1 ] && [ "$x_ok" -eq 1 ]; then
        printf 'Проверка пройдена: i915 активен, %s доступен\n' "$TARGET_MODE"
        return 0
    fi
    printf '\nПроверка не пройдена. Для отката выполните: sudo ./rollback.sh\n' >&2
    return 1
}

case "${1:-}" in
    --verify)
        verify_resolution
        exit $?
        ;;
    -h|--help)
        printf 'Использование: %s [--verify]\n' "$0"
        exit 0
        ;;
    '')
        ;;
    *)
        die "неизвестный аргумент: $1 (допустимо: --verify)"
        ;;
esac

[ "$(id -u)" -eq 0 ] || die "скрипт должен запускаться от root (id -u = 0)"

# --- 1. Контрольная точка ---
mkdir -p "$CKPT_ROOT"
ckpt="$CKPT_ROOT/$(date +%Y%m%d-%H%M%S)-resolution"
mkdir -p "$ckpt"
printf '%s\n' "$ckpt" > "$CKPT_ROOT/LATEST"
: > "$ckpt/files.list"

grub_was_present=0
if [ -e "$GRUB_DEFAULT" ] || [ -L "$GRUB_DEFAULT" ]; then
    grub_was_present=1
    ( cd / && cp --parents -p "etc/default/grub" "$ckpt/" ) || die "не удалось сохранить $GRUB_DEFAULT"
    printf 'saved %s\n' "$GRUB_DEFAULT" >> "$ckpt/files.list"
else
    printf 'created %s\n' "$GRUB_DEFAULT" >> "$ckpt/files.list"
fi
printf 'Контрольная точка: %s\n' "$ckpt"

# --- 2. Прошивка Intel (необязательно) ---
if ! dpkg-query -W -f='${Status}' firmware-intel-graphics 2>/dev/null | grep -q 'install ok installed'; then
    printf 'Устанавливаю firmware-intel-graphics...\n'
    if ! apt-get install -y firmware-intel-graphics; then
        warn "пакет firmware-intel-graphics недоступен (проверьте non-free-firmware), продолжаю без него"
    fi
fi

# --- 3. Удаление токена nomodeset из GRUB_CMDLINE_LINUX_DEFAULT ---
if [ "$grub_was_present" -eq 0 ]; then
    cat > "$GRUB_DEFAULT" <<'EOF'
# If you change this file, run 'update-grub' afterwards to update
# /boot/grub/grub.cfg.
GRUB_CMDLINE_LINUX_DEFAULT="quiet"
EOF
fi

tmp=$(mktemp "${GRUB_DEFAULT}.XXXXXX") || die "не удалось создать временный файл"
awk '
    /^[ \t]*GRUB_CMDLINE_LINUX_DEFAULT=/ {
        eq = index($0, "=")
        prefix = substr($0, 1, eq)
        rest = substr($0, eq + 1)

        q = ""
        c1 = substr(rest, 1, 1)
        if (c1 == "\"") q = "\""
        else if (c1 == "\047") q = "\047"
        if (q != "") rest = substr(rest, 2)

        suffix = ""
        if (q != "") {
            cq = index(rest, q)
            if (cq > 0) {
                suffix = substr(rest, cq)
                rest = substr(rest, 1, cq - 1)
            }
        } else {
            cq = index(rest, "#")
            if (cq > 0) {
                suffix = substr(rest, cq)
                rest = substr(rest, 1, cq - 1)
            }
        }

        n = split(rest, tok, /[ \t]+/)
        content = ""
        for (i = 1; i <= n; i++) {
            if (tok[i] == "") continue
            # Удаляем только nomodeset / nomodeset=..., остальные параметры не трогаем.
            if (tok[i] == "nomodeset" || tok[i] ~ /^nomodeset=/) continue
            content = content (content == "" ? "" : " ") tok[i]
        }
        print prefix q content suffix
        next
    }
    { print }
' "$GRUB_DEFAULT" > "$tmp" || { rm -f "$tmp"; die "не удалось обработать $GRUB_DEFAULT"; }

if cmp -s "$GRUB_DEFAULT" "$tmp"; then
    printf 'Токен nomodeset в GRUB_CMDLINE_LINUX_DEFAULT не найден (изменений нет)\n'
else
    cat "$tmp" > "$GRUB_DEFAULT" || { rm -f "$tmp"; die "не удалось записать $GRUB_DEFAULT"; }
    printf 'Токен nomodeset удалён из GRUB_CMDLINE_LINUX_DEFAULT\n'
fi
rm -f "$tmp"

# --- 4. Перегенерация конфигурации GRUB ---
printf 'Выполняю update-grub...\n'
if ! update-grub; then
    printf 'ОШИБКА: update-grub завершился с ошибкой\n' >&2
    rollback_script="$script_dir/rollback.sh"
    if [ -x "$rollback_script" ]; then
        printf 'Выполняю откат: %s %s\n' "$rollback_script" "$ckpt" >&2
        "$rollback_script" "$ckpt" || warn "откат завершился с ошибкой"
    else
        warn "$rollback_script не найден или не исполняем, откат не выполнен"
    fi
    exit 1
fi

printf 'Готово. После перезагрузки проверьте: %s --verify\n' "$0"
