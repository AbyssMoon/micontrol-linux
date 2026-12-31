#!/bin/bash
# Диагностика на ноутбуке: ТОЛЬКО ЧТЕНИЕ (DPTF на TM2121, иначе команды 0xFA), ничего не меняет.
# Запуск: sudo ./scripts/probe-hw.sh
# Результат: build/probe/ (состояние профиля или ответы WMAA и копия ACPI-таблиц).
set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
OUT="$ROOT/build/probe"
KO="$ROOT/build/acpi_call/acpi_call.ko"
[ "$(id -u)" = 0 ] || { echo "нужен root: sudo $0" >&2; exit 1; }

tm2121=no
if grep -Eiq 'xiaomi|timi' /sys/class/dmi/id/sys_vendor 2>/dev/null &&
   grep -Eiq '(^|[^[:alnum:]])TM2121([^[:alnum:]]|$)' /sys/class/dmi/id/{board_name,product_sku} 2>/dev/null; then
    tm2121=yes
fi

# Путь к WMAA — как в демоне: устройство WMI (PNP0C14) с именем WMID.
# Корень у платформ разный: PC00 у Intel, PCI0 у AMD и т. п.
METHOD=""
for d in /sys/bus/acpi/devices/*; do
    [ "$(cat "$d/hid" 2>/dev/null)" = PNP0C14 ] || continue
    p="$(cat "$d/path" 2>/dev/null)"
    case "$p" in *.WMID) METHOD="$p.WMAA"; break ;; esac
done
METHOD="${METHOD:-\_SB.PC00.WMID.WMAA}"
mkdir -p "$OUT/tables"

LOADED=""
if [ "$tm2121" = no ] && [ ! -e /proc/acpi/call ]; then
    insmod "$KO" || { echo "не удалось загрузить $KO" >&2; exit 1; }
    LOADED=1
fi
trap '[ -n "$LOADED" ] && rmmod acpi_call; chown -R "${SUDO_UID:-0}:${SUDO_GID:-0}" "$OUT"' EXIT

call() { # op cmd arg arg2
    local buf="0x00 $1 0x00 $2 $3 0x00 $4 0x00"
    for _ in $(seq 24); do buf="$buf 0x00"; done
    echo "$METHOD 0x0 0x1 {$buf}" > /proc/acpi/call
    printf '%s cmd=%s arg=%s arg2=%s -> %s\n' "$1" "$2" "$3" "$4" "$(tr -d '\0' < /proc/acpi/call)"
}

{
    echo "== $(date -Is) $(uname -r)"
    cat /sys/class/dmi/id/{sys_vendor,product_name,product_sku,board_name,bios_version}
    echo "acpi_call: $(cat /sys/module/acpi_call/version 2>/dev/null || echo 'версия недоступна')"
    echo "AC: $(cat /sys/class/power_supply/{ADP*,AC*}/online 2>/dev/null | head -1)  BAT: $(cat /sys/class/power_supply/BAT0/{capacity,status} 2>/dev/null | tr '\n' ' ')"
    echo "wpctl: $(sudo -u "#${SUDO_UID:-0}" XDG_RUNTIME_DIR=/run/user/${SUDO_UID:-0} wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>&1)"
    if [ "$tm2121" = yes ]; then
        echo "== TM2121 / Intel DPTF"
        bits=()
        for file in /sys/bus/platform/devices/INTC1041:00/odvp{1,2,3}; do
            value="$(cat "$file" 2>/dev/null || echo '?')"
            echo "${file##*/}=$value"
            bits+=("$value")
        done
        case "${bits[*]}" in
            "0 1 0") echo "Режим: Баланс (1)" ;;
            "1 0 0") echo "Режим: Тихий (2)" ;;
            "0 0 1") echo "Режим: Турбо (3)" ;;
            *) echo "Режим не определён, проверьте Intel DPTF" ;;
        esac
    else
        echo "WMAA: $METHOD"
        echo "== известные команды"
        call 0xfa 0x08 0x00 0x00
        call 0xfa 0x0a 0x05 0x00
        call 0xfa 0x10 0x02 0x00
        echo "== подкоманды 0x0A и 0x10"
        for a in 0x00 0x01 0x02 0x03 0x04 0x06; do call 0xfa 0x0a $a 0x00; done
        for a in 0x00 0x01 0x03 0x04; do call 0xfa 0x10 $a 0x00; done
        echo "== функции, которые читает драйвер ядра bitland-mifs-wmi"
        for c in 0x09 0x0d 0x10 0x12 0x13 0x16; do call 0xfa $c 0x00 0x00; done
    fi
} 2>&1 | tee "$OUT/calls.txt"

for t in /sys/firmware/acpi/tables/{DSDT,SSDT*}; do cp "$t" "$OUT/tables/"; done
echo
echo "Готово: $OUT"
