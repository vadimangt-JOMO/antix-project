#!/bin/sh
# status.sh - краткая сводка состояния системы для antix1 (antiX/runit, i386)
# POSIX sh, без зависимостей от systemd.

set -eu

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

section() {
    printf '\n== %s ==\n' "$1"
}

have_cmd() {
    command -v "$1" >/dev/null 2>&1
}

print_kv() {
    printf '%-14s %s\n' "$1:" "$2"
}

section "Система"
print_kv "Хост" "$(hostname 2>/dev/null || echo 'unknown')"
print_kv "Время" "$(date 2>/dev/null || echo 'unknown')"
if [ -r /proc/uptime ]; then
    uptime_s=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo '')
    if [ -n "$uptime_s" ]; then
        uptime_d=$((uptime_s / 86400))
        uptime_h=$(((uptime_s % 86400) / 3600))
        uptime_m=$(((uptime_s % 3600) / 60))
        print_kv "Uptime" "${uptime_d}d ${uptime_h}h ${uptime_m}m"
    fi
fi

section "chronyd"
if have_cmd sv; then
    if [ -d /etc/sv/chronyd ]; then
        sv status chronyd 2>&1 || true
    elif [ -d /etc/sv/chrony ]; then
        sv status chrony 2>&1 || true
    else
        echo "Сервис chronyd/chrony не найден в /etc/sv/"
    fi
else
    echo "Команда sv не найдена"
fi
if have_cmd chronyc; then
    chronyc tracking 2>/dev/null | awk -F: '
        /Reference ID|Stratum|Last offset|RMS offset|System time/ {
            gsub(/^[ \t]+|[ \t]+$/, "", $2);
            print $1 ": " $2
        }
    ' || true
fi

section "Память (ОЗУ / swap)"
if have_cmd free; then
    free -m 2>/dev/null || free 2>/dev/null || echo "Не удалось получить данные free"
elif [ -r /proc/meminfo ]; then
    awk '
        /^(MemTotal|MemAvailable|MemFree|Buffers|Cached|SwapTotal|SwapFree):/ {
            printf "%-14s %s kB\n", $1, $2
        }
    ' /proc/meminfo
else
    echo "Нет free и /proc/meminfo недоступен"
fi

section "Диск (/)"
if have_cmd df; then
    df -h / 2>/dev/null || df / 2>/dev/null || echo "Не удалось получить данные df"
else
    echo "Команда df не найдена"
fi

section "Температура CPU"
found_temp=0
if [ -d /sys/class/thermal ]; then
    for zone in /sys/class/thermal/thermal_zone*; do
        [ -e "$zone/temp" ] || continue
        found_temp=1
        temp_raw=$(cat "$zone/temp" 2>/dev/null || true)
        type_name=$(cat "$zone/type" 2>/dev/null || basename "$zone")
        [ -n "$temp_raw" ] || continue
        case "$temp_raw" in
            *[!0-9-]*|'')
                printf '%s: %s\n' "$type_name" "$temp_raw"
                ;;
            *)
                if [ "$temp_raw" -gt 1000 ] 2>/dev/null; then
                    temp_c=$((temp_raw / 1000))
                    temp_frac=$(((temp_raw % 1000) / 100))
                    printf '%s: %s.%s C\n' "$type_name" "$temp_c" "$temp_frac"
                else
                    printf '%s: %s C\n' "$type_name" "$temp_raw"
                fi
                ;;
        esac
    done
fi
if [ "$found_temp" -eq 0 ]; then
    echo "Температурные датчики в /sys/class/thermal не найдены"
fi

section "Сервисы runit (autostart)"
runit_dir="/etc/runit/runsvdir/default"
if [ -d "$runit_dir" ]; then
    # Сначала попробуем показать статус через sv, если доступен
    if have_cmd sv; then
        for svc in "$runit_dir"/*; do
            [ -e "$svc" ] || continue
            name=$(basename "$svc")
            sv status "$name" 2>/dev/null || echo "$name: (нет статуса)"
        done
    else
        ls -1 "$runit_dir" 2>/dev/null || echo "Не удалось прочитать каталог"
    fi
else
    echo "Каталог $runit_dir не найден"
fi
