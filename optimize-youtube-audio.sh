#!/bin/sh
# optimize-youtube-audio.sh - лёгкая настройка звука и Firefox ESR для antix1
# (ASUS Eee PC 1008P, i386, 1 ГБ ОЗУ, antiX-26.1/runit, PipeWire)
# POSIX sh, без systemd. Совместим с существующим rollback.sh.

set -eu

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

CKPT_ROOT=/var/backups/antix-checkpoints
PROFILE_REL=.mozilla/firefox/ye8y47ra.default-esr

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

# Определяем целевого пользователя (корректно при запуске через sudo).
target_uid=$(id -u)
target_home=$HOME
if [ "$target_uid" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    target_home=$(getent passwd "$SUDO_USER" | cut -d: -f7)
    [ -n "$target_home" ] || die "не удалось определить HOME для $SUDO_USER"
    target_uid=$(id -u "$SUDO_USER")
fi
[ -n "$target_home" ] || die "не удалось определить домашний каталог"

startup="$target_home/.desktop-session/startup"
userjs="$target_home/$PROFILE_REL/user.js"
pw_line='XDG_RUNTIME_DIR=/run/user/$(id -u) pipewire &'

# --- 1. Контрольная точка (совместима с rollback.sh) ---
if [ ! -w "$CKPT_ROOT" ] && [ "$(id -u)" -ne 0 ]; then
    die "нет прав на запись в $CKPT_ROOT (нужен доступ root или права на каталог)"
fi
mkdir -p "$CKPT_ROOT"
ckpt="$CKPT_ROOT/$(date +%Y%m%d-%H%M%S)-youtube-audio"
mkdir -p "$ckpt"
printf '%s\n' "$ckpt" > "$CKPT_ROOT/LATEST"
: > "$ckpt/files.list"

backup_file() {
    path=$1
    rel=${path#/}
    if [ -e "$path" ] || [ -L "$path" ]; then
        ( cd / && cp --parents -p "$rel" "$ckpt/" ) || die "не удалось сохранить $path"
        printf 'saved %s\n' "$path" >> "$ckpt/files.list"
    else
        printf 'created %s\n' "$path" >> "$ckpt/files.list"
    fi
}

backup_file "$startup"
backup_file "$userjs"
printf 'Контрольная точка: %s\n' "$ckpt"

# --- 2. Убираем дубли автозапуска PipeWire в ~/.desktop-session/startup ---
if [ ! -e "$startup" ]; then
    cat > "$startup" <<'EOF'
#!/bin/bash

EOF
fi

tmp=$(mktemp "${startup}.XXXXXX") || die "не удалось создать временный файл"
awk -v line="$pw_line" '
    {
        s = $0
        sub(/^[ \t]+/, "", s)
        # Удаляем только активные строки запуска pipewire / wireplumber / pipewire-pulse.
        # Закомментированные строки и прочие параметры не трогаем.
        if (substr(s, 1, 1) != "#" &&
            s ~ /(^|[ \t/=])(pipewire|wireplumber|pipewire-pulse)([ \t]|$)/) {
            removed++
            next
        }
        # Размещаем единственный запуск перед volumeicon (как указано в комментарии antiX).
        if (!inserted && substr(s, 1, 1) != "#" && s ~ /volumeicon/) {
            print line
            inserted = 1
        }
        print
    }
    END {
        if (!inserted) print line
        if (removed > 1) printf "Удалено активных строк автозапуска: %d\n", removed > "/dev/stderr"
    }
' "$startup" > "$tmp" || { rm -f "$tmp"; die "не удалось обработать $startup"; }
cat "$tmp" > "$startup" || { rm -f "$tmp"; die "не удалось записать $startup"; }
rm -f "$tmp"
chmod +x "$startup"
printf 'Автозапуск звука: один чистый запуск pipewire в %s\n' "$startup"

# --- 3. Громкость Master / Speaker 85% unmute, проверка default sink ---
if have_cmd amixer; then
    amixer -c 0 sset 'Master' 85% unmute >/dev/null || warn "не удалось выставить Master"
    amixer -c 0 sset 'Speaker' 85% unmute >/dev/null || warn "не удалось выставить Speaker"
    printf 'ALSA Master:  %s\n' "$(amixer -c 0 sget 'Master' 2>/dev/null | grep 'Mono:' | head -n 1 || true)"
    printf 'ALSA Speaker: %s\n' "$(amixer -c 0 sget 'Speaker' 2>/dev/null | grep 'Front Left:' | head -n 1 || true)"
else
    warn "amixer не найден"
fi

if have_cmd wpctl; then
    # Громкость задаём через ALSA, чтобы Master/Speaker на card 0 были ровно 85%;
    # здесь только проверяем и снимаем mute с default sink.
    sink_status=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || true)
    case "$sink_status" in
        *'[MUTED]'*)
            wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 2>/dev/null || warn "не удалось снять mute с default sink"
            ;;
    esac
    sink_status=$(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null || true)
    printf 'PipeWire default sink: %s\n' "$(printf '%s' "$sink_status" | tr -d '\r\n')"
    case "$sink_status" in
        *'[MUTED]'*) warn "default sink остался в mute" ;;
    esac
fi

# --- 4. Лёгкие проверенные префы Firefox ESR (не удаляем существующие строки) ---
if [ ! -e "$userjs" ]; then
    : > "$userjs"
fi

new_prefs=$(mktemp "${userjs}.XXXXXX") || die "не удалось создать временный файл"
add_pref() {
    name=$1
    value=$2
    comment=$3
    if grep -Fq "user_pref(\"$name\"" "$userjs"; then
        return 0
    fi
    printf 'user_pref("%s", %s); /* %s */\n' "$name" "$value" "$comment" >> "$new_prefs"
    added=$((added + 1))
}
added=0

# Проверено по greprefs.js Firefox 153.9.0esr: доменные процессы по умолчанию 8 / 4.
add_pref 'dom.ipc.processCount' '1' '1 ГБ ОЗУ: один процесс контента вместо 8'
add_pref 'dom.ipc.processCount.webIsolated' '1' '1 ГБ ОЗУ: один изолированный процесс вместо 4'
add_pref 'browser.cache.disk.enable' 'false' 'без дискового кэша (экономит I/O Atom N450)'
add_pref 'browser.cache.memory.enable' 'true' 'кэш в ОЗУ'
add_pref 'browser.cache.memory.capacity' '32768' 'умеренный memory cache: 32 МБ'
add_pref 'media.autoplay.default' '5' 'блокировать автовоспроизведение (0=разрешить, 1=со звуком, 5=всё)'

if [ "$added" -gt 0 ]; then
    printf '\n# Оптимизация под 1 ГБ ОЗУ / Atom N450 (YouTube)\n' >> "$userjs"
    cat "$new_prefs" >> "$userjs"
    printf 'Добавлено префов в user.js: %d\n' "$added"
else
    printf 'Все нужные префы уже присутствуют в user.js\n'
fi
rm -f "$new_prefs"

printf 'Готово.\n'
