#!/bin/sh
# fix-resolution.sh - восстановление родного 1024x600 на antix1 через 915resolution
# POSIX sh, antiX-26.1 (runit, i386), без systemd.
# Использование: ./fix-resolution.sh [hex-номер_режима], например ./fix-resolution.sh 5c

set -eu

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

TARGET_W=1024
TARGET_H=600
CKPT_ROOT=/var/backups/antix-checkpoints
RC_LOCAL=/etc/rc.local
REQUESTED_MODE=${1:-}

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

have_cmd() {
    command -v "$1" >/dev/null 2>&1
}

die() {
    printf 'ОШИБКА: %s\n' "$*" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || die "скрипт должен запускаться от root (id -u = 0)"

# --- 1. Контрольная точка ---
mkdir -p "$CKPT_ROOT"
ckpt="$CKPT_ROOT/$(date +%Y%m%d-%H%M%S)-resolution"
mkdir -p "$ckpt"
printf '%s\n' "$ckpt" > "$CKPT_ROOT/LATEST"
: > "$ckpt/files.list"

rc_was_present=0
if [ -e "$RC_LOCAL" ] || [ -L "$RC_LOCAL" ]; then
    rc_was_present=1
    ( cd / && cp --parents -p "etc/rc.local" "$ckpt/" ) || die "не удалось сохранить $RC_LOCAL"
    printf 'saved %s\n' "$RC_LOCAL" >> "$ckpt/files.list"
else
    # Файла не было: помечаем, что он создаётся с нуля (rollback удалит его).
    printf 'created %s\n' "$RC_LOCAL" >> "$ckpt/files.list"
fi
printf 'Контрольная точка: %s\n' "$ckpt"

# --- 2. Утилита 915resolution ---
if ! have_cmd 915resolution; then
    printf '915resolution не установлена, выполняю apt-get update && apt-get install...\n'
    apt-get update && apt-get install -y 915resolution || die "не удалось установить 915resolution"
fi
res_cmd=$(command -v 915resolution)
[ -n "$res_cmd" ] || die "915resolution не найдена в PATH"

# --- 3. Выбор режима VBIOS ---
pick_mode() {
    "$res_cmd" -l 2>/dev/null | awk '
        function hex2dec(s,   i, c, d, v) {
            v = 0
            s = tolower(s)
            for (i = 1; i <= length(s); i++) {
                c = substr(s, i, 1)
                if (c ~ /^[0-9]$/) d = c + 0
                else if (c ~ /^[a-f]$/) d = index("abcdef", c) + 9
                else return -1
                v = v * 16 + d
            }
            return v
        }
        tolower($1) == "mode" {
            m = tolower($2)
            dec = hex2dec(m)
            if (dec < 0) next
            w = 0; h = 0; bpp = 0
            for (i = 3; i <= NF; i++) {
                if (w == 0 && $i ~ /^[0-9]+x[0-9]+/) {
                    split($i, wh, "x")
                    w = wh[1] + 0; h = wh[2] + 0
                }
                if (bpp == 0 && $i ~ /^[0-9]+$/) bpp = $i + 0
            }
            if (w == 0 || h == 0) next
            # Приоритет: 32 bpp, уже 1024x600, более высокие (свободные) номера режимов;
            # штраф для стандартных VGA-режимов 0x30-0x39.
            score = dec
            if (bpp == 32) score += 1000
            if (w == 1024 && h == 600) score += 5000
            if (dec < 58) score -= 2000
            printf "%s %s\n", score, m
        }
    ' | sort -rn | head -n 1 | awk '{print $2}'
}

if [ -n "$REQUESTED_MODE" ]; then
    mode=$(printf '%s' "$REQUESTED_MODE" | tr 'A-F' 'a-f')
    case "$mode" in
        ''|*[!0-9a-f]*) die "некорректный номер режима: $REQUESTED_MODE (ожидается hex, например 5c)" ;;
    esac
    printf 'Выбран режим из аргумента: %s\n' "$mode"
else
    mode=$(pick_mode)
    if [ -z "$mode" ]; then
        printf 'Предупреждение: не удалось разобрать 915resolution -l, пробую режим 5c\n' >&2
        mode=5c
    else
        printf 'Автоматически выбран режим: %s\n' "$mode"
    fi
fi

# --- 4. Применение режима ---
printf 'Применяю: %s %s %s %s\n' "$res_cmd" "$mode" "$TARGET_W" "$TARGET_H"
"$res_cmd" "$mode" "$TARGET_W" "$TARGET_H" || printf 'Предупреждение: 915resolution вернула ненулевой код\n' >&2

# --- 5. Прописываем в /etc/rc.local перед exit 0 без дублирования ---
rc_line="$res_cmd $mode $TARGET_W $TARGET_H"

if [ "$rc_was_present" -eq 0 ]; then
    cat > "$RC_LOCAL" <<'EOF'
#!/bin/sh
# Локальный запуск (antiX / runit)

exit 0
EOF
fi

tmp=$(mktemp "${RC_LOCAL}.XXXXXX") || die "не удалось создать временный файл"
awk -v line="$rc_line" -v bin="$res_cmd" '
    function is_res_line(s,    b) {
        if (s == bin || substr(s, 1, length(bin) + 1) == bin " ") return 1
        b = "/usr/sbin/915resolution"
        if (s == b || substr(s, 1, length(b) + 1) == b " ") return 1
        return 0
    }
    {
        s = $0
        sub(/^[ \t]+/, "", s)
        if (is_res_line(s)) next
    }
    !done && /^[ \t]*exit[ \t]+0([ \t]*#.*)?$/ {
        print line
        done = 1
    }
    { print }
    END { if (!done) print line }
' "$RC_LOCAL" > "$tmp" || { rm -f "$tmp"; die "не удалось обновить $RC_LOCAL"; }
cat "$tmp" > "$RC_LOCAL" || { rm -f "$tmp"; die "не удалось записать $RC_LOCAL"; }
rm -f "$tmp"
chmod +x "$RC_LOCAL"

# --- 6. Самопроверка ---
verify_mode() {
    "$res_cmd" -l 2>/dev/null | awk -v m="$mode" -v w="$TARGET_W" -v h="$TARGET_H" '
        tolower($1) == "mode" && tolower($2) == tolower(m) {
            cw = 0; ch = 0
            for (i = 3; i <= NF; i++) {
                if ($i ~ /^[0-9]+x[0-9]+/) {
                    split($i, wh, "x")
                    cw = wh[1] + 0; ch = wh[2] + 0
                }
            }
            if (cw == w && ch == h) ok = 1
        }
        END { exit(ok ? 0 : 1) }
    '
}

if ! verify_mode; then
    printf 'ОШИБКА: 915resolution -l не подтвердила %sx%s для режима %s\n' \
        "$TARGET_W" "$TARGET_H" "$mode" >&2
    rollback_script="$script_dir/rollback.sh"
    if [ -x "$rollback_script" ]; then
        printf 'Выполняю откат: %s %s\n' "$rollback_script" "$ckpt" >&2
        "$rollback_script" "$ckpt" || printf 'Предупреждение: откат завершился с ошибкой\n' >&2
    else
        printf 'Предупреждение: %s не найден или не исполняем, откат не выполнен\n' \
            "$rollback_script" >&2
    fi
    exit 1
fi
printf 'Проверка 915resolution -l: режим %s = %sx%s подтверждён\n' "$mode" "$TARGET_W" "$TARGET_H"

if [ -S /tmp/.X11-unix/X0 ] && have_cmd xrandr; then
    cur=$(DISPLAY=:0 xrandr 2>/dev/null | awk '/\*/ {print $1; exit}')
    if [ -n "$cur" ]; then
        printf 'X (DISPLAY=:0): текущий режим %s\n' "$cur"
        if [ "$cur" != "${TARGET_W}x${TARGET_H}" ]; then
            printf 'Примечание: для применения в X перезапустите X-сервер\n'
        fi
    else
        printf 'X (DISPLAY=:0): не удалось определить текущий режим\n'
    fi
elif have_cmd xrandr; then
    printf 'X (DISPLAY=:0): не запущен (сокет /tmp/.X11-unix/X0 отсутствует)\n'
fi

printf 'Готово: строка "%s" прописана в %s\n' "$rc_line" "$RC_LOCAL"
