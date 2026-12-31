#!/bin/sh
# Общий для DEB и RPM сценарий после распаковки. Запускается от root.
set -u
version=$1
upgrade=$2
tree=/var/lib/dkms/acpi_call

warn() {
    echo "micontrol: $*" >&2
}

# До 0.1.6 пакет поставлял acpi_call 1.2.2. Убираем только эту регистрацию
# после успешной замены. Другие версии и сторонние исходники оставляем.
retire_legacy_module() (
    old=1.2.2
    src=/usr/src/acpi_call-$old
    [ "$upgrade" = yes ] && [ "$version" != "$old" ] || exit 0
    [ "$(readlink "$tree/$old/source")" = "$src" ] || exit 0
    old_dir=$(readlink -f "$tree/$old") || exit 1
    for link in "$tree"/kernel-*; do
        [ -L "$link" ] || continue
        target=$(readlink -m "$link") || exit 1
        case "$target" in
            "$old_dir"/*)
                warn "acpi_call $old ещё используется для ${link##*/}, оставляем его в DKMS"
                exit 0 ;;
        esac
    done

    # RPM ещё может видеть старые исходники. При обновлении DEB dpkg уже
    # удалил их, и DKMS отказывается удалять запись с оборванной ссылкой.
    # Временно воссоздаём только прежний dkms.conf, без сборки старого модуля.
    legacy_conf() {
        sed "s/^PACKAGE_VERSION=.*/PACKAGE_VERSION=\"$old\"/" "/usr/src/acpi_call-$version/dkms.conf"
    }
    if [ -e "$src" ] || [ -L "$src" ]; then
        [ ! -L "$src" ] && [ -f "$src/dkms.conf" ] || exit 0
        [ "$(legacy_conf)" = "$(cat "$src/dkms.conf")" ] || exit 0
    else
        mkdir "$src" || exit 1
        trap 'rm -f "$src/dkms.conf"; rmdir "$src"' EXIT
        legacy_conf > "$src/dkms.conf" || exit 1
    fi
    dkms remove -m acpi_call -v "$old" --all
)

if [ ! -d "$tree/$version/source" ]; then
    dkms add -m acpi_call -v "$version" || {
        warn "не удалось зарегистрировать acpi_call $version в DKMS"
        exit 1
    }
fi

# Повторное выполнение postinst не должно заново устанавливать тот же модуль.
arch=$(uname -m)
install_for_kernel() {
    kernel=$1
    if [ "$(readlink "$tree/kernel-$kernel-$arch")" != "$version/$kernel/$arch" ] ||
        [ "$(modinfo -k "$kernel" -F version acpi_call 2>/dev/null)" != "$version" ]; then
        dkms install -m acpi_call -v "$version" -k "$kernel" || return 1
        [ "$(modinfo -k "$kernel" -F version acpi_call 2>/dev/null)" = "$version" ] || return 1
    fi
}

installed=no
failed=no
for k in /lib/modules/*; do
    [ -d "$k/build" ] || continue
    if install_for_kernel "${k##*/}"; then
        installed=yes
    else
        failed=yes
        warn "не удалось установить acpi_call $version для $kernel. Проверьте dkms status и заголовки ядра."
    fi
done
if [ "$installed" = yes ] && [ "$failed" = no ]; then
    retire_legacy_module || warn "не удалось убрать старую запись acpi_call 1.2.2 из DKMS"
elif [ "$installed" = no ] && [ "$failed" = no ]; then
    warn "нет заголовков ядра для сборки acpi_call. Установите kernel-devel или linux-headers."
fi

# modprobe не заменяет модуль в памяти. Не выгружаем его у работающих клиентов.
if ! modprobe acpi_call; then
    warn "acpi_call не загружен. Проверьте сборку и подпись модуля."
elif [ "$(cat /sys/module/acpi_call/version 2>/dev/null)" != "$version" ]; then
    if [ "$(modinfo -F version acpi_call 2>/dev/null)" = "$version" ]; then
        warn "для загрузки обновлённого acpi_call $version перезагрузите ноутбук"
    else
        warn "для текущего ядра не найден acpi_call $version. Проверьте dkms status."
    fi
fi
