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

is_number() {
    case "$1" in
        '') return 1 ;;
        -*) n=${1#-} ;;
        *) n=$1 ;;
    esac
    case "$n" in
        ''|*[!0-9]*) return 1 ;;
    esac
    return 0
}

print_temp() {
    label=$1
    raw=$2
    if ! is_number "$raw"; then
        printf '%s: %s\n' "$label" "$raw"
        return 0
    fi
    if [ "$raw" -ge 1000 ] 2>/dev/null; then
        temp_c=$((raw / 1000))
        temp_frac=$(((raw % 1000) / 100))
        printf '%s: %s.%s °C\n' "$label" "$temp_c" "$temp_frac"
    elif [ "$raw" -le -1000 ] 2>/dev/null; then
        temp_c=$((-raw / 1000))
        temp_frac=$(((-raw % 1000) / 100))
        printf '%s: -%s.%s °C\n' "$label" "$temp_c" "$temp_frac"
    else
        printf '%s: %s °C\n' "$label" "$raw"
    fi
}

read_file() {
    # Безопасное чтение однострочного sysfs-файла (POSIX-октальные \015\012).
    cat "$1" 2>/dev/null | tr -d '\015\012' || true
}

if [ "$(id -u)" -eq 0 ]; then
    is_root=1
else
    is_root=0
fi

sudo_status_failed=0

# Статус runit-сервиса без предупреждений supervise/ok при запуске не от root.
sv_status_line() {
    name=$1
    out=''
    if [ "$is_root" -eq 1 ]; then
        out=$(sv status "$name" 2>/dev/null || true)
    elif have_cmd sudo; then
        out=$(sudo -n sv status "$name" 2>/dev/null || true)
        if [ -z "$out" ]; then
            sudo_status_failed=1
        fi
    else
        sudo_status_failed=1
    fi
    if [ -n "$out" ]; then
        printf '%s\n' "$out"
    elif [ "$is_root" -eq 1 ]; then
        printf '%s: (нет статуса)\n' "$name"
    else
        printf '%s\n' "$name"
    fi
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
        sv_status_line chronyd
    elif [ -d /etc/sv/chrony ]; then
        sv_status_line chrony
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
        [ -r "$zone/temp" ] || continue
        temp_raw=$(read_file "$zone/temp")
        [ -n "$temp_raw" ] || continue
        found_temp=1
        type_name=$(read_file "$zone/type")
        [ -n "$type_name" ] || type_name=$(basename "$zone")
        print_temp "$type_name" "$temp_raw"
    done
fi
# Fallback: датчики hwmon, если /sys/class/thermal не дал показаний.
if [ "$found_temp" -eq 0 ] && [ -d /sys/class/hwmon ]; then
    for hwmon in /sys/class/hwmon/hwmon*; do
        [ -d "$hwmon" ] || continue
        chip_name=$(read_file "$hwmon/name")
        [ -n "$chip_name" ] || chip_name=$(basename "$hwmon")
        for input in "$hwmon"/temp*_input; do
            [ -r "$input" ] || continue
            temp_raw=$(read_file "$input")
            [ -n "$temp_raw" ] || continue
            found_temp=1
            base=${input%.input}
            label=$(read_file "${base}_label")
            sensor=${base##*/}
            if [ -n "$label" ]; then
                print_temp "${chip_name}: ${label}" "$temp_raw"
            else
                print_temp "${chip_name}: ${sensor}" "$temp_raw"
            fi
        done
    done
fi
if [ "$found_temp" -eq 0 ]; then
    echo "Температурные датчики не найдены (/sys/class/thermal, /sys/class/hwmon)"
fi

section "Сервисы runit (autostart)"
runit_dir="/etc/runit/runsvdir/default"
if [ -d "$runit_dir" ]; then
    if have_cmd sv; then
        for svc in "$runit_dir"/*; do
            [ -e "$svc" ] || continue
            name=$(basename "$svc")
            sv_status_line "$name"
        done
    else
        ls -1 "$runit_dir" 2>/dev/null || echo "Не удалось прочитать каталог"
    fi
else
    echo "Каталог $runit_dir не найден"
fi

if [ "$is_root" -eq 0 ] && [ "$sudo_status_failed" -eq 1 ]; then
    printf '\nПодсказка: для полного статуса сервисов запустите через sudo ./status.sh\n'
fi
