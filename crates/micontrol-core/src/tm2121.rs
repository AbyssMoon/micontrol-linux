//! Xiaomi Book Pro 16 2022. DSDT NTDP(STNM) → SSDT1 ODVP.
//! SSDT12 EV20() меняет STNM в ветке EVFN = 0x16 при чтении события _WED(0x20).
use crate::backend::{parse_acpi_call_int, AcpiCall, Backend, Error, Result, ACPI_CALL_PATH};
use crate::protocol::{PerfMode, BUF_LEN};
use std::{fs, thread, time::Duration};

pub struct Tm2121;
const DPTF: &str = "/sys/bus/platform/devices/INTC1041:00";

fn decode(bits: [u8; 3]) -> Result<u8> {
    match bits {
        [1, 0, 0] => Ok(2),
        [0, 1, 0] => Ok(1),
        [0, 0, 1] => Ok(3),
        _ => Err(Error::BadReply(format!("DPTF odvp1…3: {bits:?}"))),
    }
}

fn read_mode() -> Result<u8> {
    let mut bits = [0; 3];
    for (i, v) in bits.iter_mut().enumerate() {
        let path = format!("{DPTF}/odvp{}", i + 1);
        let value = fs::read_to_string(&path).map_err(|e| Error::Acpi(format!("{path}: {e}")))?;
        *v = value.trim().parse().map_err(|_| Error::BadReply(path))?;
    }
    decode(bits)
}

fn select(target: u8, mut current: u8, mut step: impl FnMut(u8) -> Result<u8>) -> Result<()> {
    if !(1..=3).contains(&target) {
        return Err(Error::Acpi("TM2121 поддерживает только режимы 1–3".into()));
    }
    for _ in 0..2 {
        if current == target {
            return Ok(());
        }
        let next = step(current)?;
        if next == current {
            break;
        }
        current = next;
    }
    if current == target {
        Ok(())
    } else {
        Err(Error::Acpi(format!(
            "TM2121: запрошен режим {target}, остался {current}. Проверьте Fn+K и питание."
        )))
    }
}

fn check_module(available: bool, version: &str) -> Result<()> {
    let required = include_str!("../../../third_party/acpi_call/VERSION").trim();
    if !available {
        return Err(Error::Acpi(format!(
            "Для смены профиля из MI Control нужен acpi_call {required}. Проверьте сборку и загрузку модуля."
        )));
    }
    // Старый acpi_call разыменовывает NULL для методов без Return.
    if version.trim() != required {
        return Err(Error::Acpi(format!(
            "Загружен другой acpi_call. Установите комплектный модуль {required} и перезагрузите ноутбук."
        )));
    }
    Ok(())
}

/// Чтение через DPTF доступно независимо от состояния модуля.
pub fn check_switching() -> Result<()> {
    check_module(
        std::path::Path::new(ACPI_CALL_PATH).exists(),
        &fs::read_to_string("/sys/module/acpi_call/version").unwrap_or_default(),
    )
}

fn cycle(current: u8) -> Result<u8> {
    check_switching()?;
    let acpi = AcpiCall::new(None)?;
    let ec = || parse_acpi_call_int(&acpi.eval(r"\_SB.PC00.LPCB.H_EC.FUNR 0x16")?);
    if ec()? != u64::from(current) || read_mode()? != current {
        return Err(Error::Acpi(
            "TM2121: EC и DPTF расходятся, переключение отменено".into(),
        ));
    }
    let reply = acpi.eval(r"\_SB.PC00.LPCB.H_EC._Q24")?;
    parse_acpi_call_int(&reply)?;
    // Уведомление WMI обрабатывается асинхронно. Не повторять при таймауте.
    for _ in 0..15 {
        thread::sleep(Duration::from_millis(100));
        if let Ok(next) = read_mode() {
            if next != current && ec()? == u64::from(next) && read_mode()? == next {
                return Ok(next);
            }
        }
    }
    Err(Error::Acpi(
        "TM2121: EC и DPTF не подтвердили переключение. Проверьте Fn+K.".into(),
    ))
}

impl Backend for Tm2121 {
    fn describe(&self) -> String {
        "TM2121 / Intel DPTF (INTC1041:00)".into()
    }
    fn call(&mut self, _: &[u8; BUF_LEN]) -> Result<Vec<u8>> {
        Err(Error::Acpi("WMAA на TM2121 не поддерживается".into()))
    }
    fn perf_mode(&mut self) -> Result<u8> {
        read_mode()
    }
    fn set_perf_mode(&mut self, mode: PerfMode) -> Result<()> {
        select(mode.raw(), read_mode()?, cycle)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn switching_requires_the_bundled_module() {
        let version = include_str!("../../../third_party/acpi_call/VERSION");
        assert!(check_module(true, version).is_ok());
        assert!(check_module(false, version).is_err());
        assert!(check_module(true, "").is_err());
        assert!(check_module(true, "1.2.2").is_err());
        let source = include_str!("../../../third_party/acpi_call/acpi_call.c");
        assert!(source.contains(&format!("MODULE_VERSION(\"{}\")", version.trim())));
    }

    #[test]
    fn fn_k_snapshots() {
        let modes = [[0, 0, 1], [1, 0, 0], [0, 1, 0], [0, 0, 1]].map(|b| decode(b).unwrap());
        assert_eq!(modes, [3, 2, 1, 3]);
        for bad in [
            [0, 0, 0],
            [1, 1, 0],
            [1, 0, 1],
            [0, 1, 1],
            [1, 1, 1],
            [2, 0, 0],
        ] {
            assert!(decode(bad).is_err());
        }
    }
    #[test]
    fn selection_is_bounded() {
        for start in 1..=3 {
            for target in 1..=3 {
                let mut count = 0;
                select(target, start, |m| {
                    count += 1;
                    Ok(if m == 1 { 3 } else { m - 1 })
                })
                .unwrap();
                assert_eq!(count, (start + 3 - target) % 3);
            }
        }
        for bad in [0, 4, 9] {
            assert!(select(bad, 1, |_| panic!()).is_err());
        }
        let mut count = 0;
        assert!(select(3, 1, |m| {
            count += 1;
            Ok(3 - m)
        })
        .is_err());
        assert_eq!(count, 2);
        assert!(select(2, 1, |m| Ok(m)).is_err());
        assert!(select(2, 1, |_| Err(Error::Acpi("timeout".into()))).is_err());
    }
}
