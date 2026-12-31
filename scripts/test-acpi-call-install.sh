#!/bin/bash
# Моделируем обновление DEB и RPM в отдельном дереве, без root и загрузки модулей.
set -euo pipefail
cd "$(dirname "$0")/.."
common=packaging/common
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
version=$(cat third_party/acpi_call/VERSION)
arch=$(uname -m)

check_update() (
    local scenario=$1 root="$tmp/$1" upgrade=yes
    local tree="$root/var/lib/dkms/acpi_call" src="$root/usr/src/acpi_call"
    local log="$root/log"
    mkdir -p "$src-$version" "$root/sys/module/acpi_call" "$tree/1.2.2" "$root/lib/modules/k1/build"
    sed "s/@VERSION@/$version/" "$common/dkms.conf" > "$src-$version/dkms.conf"
    ln -s "$src-1.2.2" "$tree/1.2.2/source"
    echo 1.2.2 > "$root/sys/module/acpi_call/version"
    case "$scenario" in
        rpm|foreign)
            mkdir "$src-1.2.2"
            sed 's/@VERSION@/1.2.2/' "$common/dkms.conf" > "$src-1.2.2/dkms.conf"
            if [ "$scenario" = foreign ]; then echo '# другой пакет' >> "$src-1.2.2/dkms.conf"; fi ;;
        fresh) upgrade=no ;;
        active) ln -s "1.2.2/k0/$arch" "$tree/kernel-k0-$arch" ;;
        failed) mkdir -p "$root/lib/modules/k2/build" ;;
        repeat)
            mkdir "$tree/$version"
            ln -s "$src-$version" "$tree/$version/source"
            ln -s "$version/k1/$arch" "$tree/kernel-k1-$arch" ;;
    esac
    sed -E "s@/(usr/src|var/lib/dkms|lib/modules|sys/module)/@$root/\\1/@g" \
        "$common/install-acpi-call.sh" > "$root/install.sh"

    dkms() {
        echo "$*" >> "$log"
        case "$1" in
            add) [ "$5" = "$version" ] ;;
            install) [ "$5" = "$version" ] && [ "$7" = k1 ] ;;
            remove)
                [ "$*" = "remove -m acpi_call -v 1.2.2 --all" ] &&
                    grep -qx 'PACKAGE_VERSION="1.2.2"' "$tree/1.2.2/source/dkms.conf" &&
                    echo removed >> "$log" ;;
            *) return 1 ;;
        esac
    }
    modprobe() { echo "modprobe $*" >> "$log"; }
    modinfo() { if [ "$scenario" = outdated ]; then echo 1.2.2; else echo "$version"; fi; }

    (set +e; set -- "$version" "$upgrade"; source "$root/install.sh") 2> "$root/errors"
    grep -qx 'modprobe acpi_call' "$log"
    if grep -q 'modprobe -' "$log"; then exit 1; fi
    case "$scenario" in
        deb|rpm|repeat) grep -qx removed "$log" ;;
        *) if grep -q '^remove ' "$log"; then exit 1; fi ;;
    esac
    case "$scenario" in
        deb) [ ! -e "$src-1.2.2" ]; grep -q 'перезагрузите' "$root/errors" ;;
        rpm|foreign) [ -f "$src-1.2.2/dkms.conf" ] ;;
        repeat) if grep -Eq '^(add|install) ' "$log"; then exit 1; fi ;;
        failed|outdated) grep -q 'не удалось установить' "$root/errors" ;;
    esac
    echo "OK $scenario"
)

for scenario in deb rpm repeat fresh active foreign failed outdated; do
    check_update "$scenario"
done
