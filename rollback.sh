#!/bin/sh
# rollback.sh - откат изменений fix-resolution.sh по контрольной точке
# POSIX sh, antiX-26.1 (runit, i386), без systemd.
# Использование: ./rollback.sh [путь_к_контрольной_точке]

set -eu

PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH

CKPT_ROOT=/var/backups/antix-checkpoints
LATEST="$CKPT_ROOT/LATEST"
GRUB_DEFAULT=/etc/default/grub

die() {
    printf 'ОШИБКА: %s\n' "$*" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || die "скрипт должен запускаться от root (id -u = 0)"

if [ "$#" -ge 1 ] && [ -n "${1:-}" ]; then
    ckpt=$1
else
    [ -r "$LATEST" ] || die "не найден $LATEST и не указан путь к контрольной точке"
    ckpt=$(sed -n '1p' "$LATEST" | tr -d '\r\n')
fi

[ -n "$ckpt" ] || die "путь к контрольной точке пуст"
[ -d "$ckpt" ] || die "каталог контрольной точки не найден: $ckpt"
[ -r "$ckpt/files.list" ] || die "в $ckpt отсутствует files.list"

printf 'Откат из контрольной точки: %s\n' "$ckpt"

grub_touched=0

while read -r status path rest; do
    case "$status" in
        ''|'#'*) continue ;;
    esac
    [ -n "$path" ] || continue
    case "$path" in
        /*) ;;
        *) die "некорректный путь в files.list: $path" ;;
    esac
    if [ "$path" = "$GRUB_DEFAULT" ]; then
        grub_touched=1
    fi
    rel=${path#/}
    case "$status" in
        saved)
            src="$ckpt/$rel"
            [ -e "$src" ] || [ -L "$src" ] || die "нет сохранённой копии: $src"
            mkdir -p "$(dirname "$path")"
            cp -p "$src" "$path" || die "не удалось восстановить $path"
            printf 'Восстановлено: %s\n' "$path"
            ;;
        created)
            rm -f "$path" || die "не удалось удалить $path"
            printf 'Удалено (создано с нуля): %s\n' "$path"
            ;;
        *)
            die "неизвестный статус в files.list: $status"
            ;;
    esac
done < "$ckpt/files.list"

if [ "$grub_touched" -eq 1 ]; then
    printf 'Обнаружен %s, выполняю update-grub...\n' "$GRUB_DEFAULT"
    update-grub || die "update-grub завершился с ошибкой после отката"
fi

printf 'Откат завершён.\n'
