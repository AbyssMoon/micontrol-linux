//! Сведения о системе из DMI (аналог страницы «System info» оригинала).

use std::fs;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SysInfo {
    pub vendor: String,
    pub product: String,
    pub sku: String,
    #[serde(default)]
    pub board: String,
    pub bios_version: String,
    pub bios_date: String,
    /// Читается только от root, поэтому заполняется демоном.
    pub serial: String,
}

fn dmi(name: &str) -> String {
    fs::read_to_string(format!("/sys/class/dmi/id/{name}"))
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

impl SysInfo {
    pub fn read() -> Self {
        Self {
            vendor: dmi("sys_vendor"),
            product: dmi("product_name"),
            sku: dmi("product_sku"),
            board: dmi("board_name"),
            bios_version: dmi("bios_version"),
            bios_date: dmi("bios_date"),
            serial: dmi("product_serial"),
        }
    }

    pub fn is_xiaomi(&self) -> bool {
        let v = self.vendor.to_lowercase();
        v.contains("xiaomi") || v.contains("timi")
    }

    pub fn is_tm2121(&self) -> bool {
        self.is_xiaomi() && [&self.board, &self.sku].iter().any(|id| {
            id.split(|c: char| !c.is_ascii_alphanumeric())
                .any(|token| token.eq_ignore_ascii_case("TM2121"))
        })
    }

    /// RedmiBook 2025 (SKU `TM24*`): нет режима «баланс», есть «авто».
    pub fn is_redmibook_2025(&self) -> bool {
        self.sku.starts_with("TM24")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redmibook_2025_detection_is_independent_of_bios() {
        for sku in ["TM2411", "TM2411-63081", "TM2409"] {
            for bios in ["", "unknown"] {
                let info = SysInfo {
                    vendor: "XIAOMI".into(),
                    sku: sku.into(),
                    bios_version: bios.into(),
                    ..Default::default()
                };
                assert!(info.is_redmibook_2025(), "SKU {sku}, BIOS {bios:?}");
                assert!(!info.is_tm2121());
            }
        }
    }

    #[test]
    fn tm2121_by_board_or_sku_independent_of_bios() {
        let mut info = SysInfo {
            vendor: "TIMI".into(),
            board: "TM2121".into(),
            bios_version: "XMAAD6B0P1717".into(),
            ..Default::default()
        };
        assert!(info.is_tm2121());
        info.bios_version.clear();
        info.board.clear();
        info.sku = "TM2121 / V54N1".into();
        assert!(info.is_tm2121());
        info.vendor = "Other".into();
        assert!(!info.is_tm2121());
        info.vendor = "Xiaomi".into();
        info.sku = "TM21210".into();
        assert!(!info.is_tm2121());
        info.sku = "TM2409".into();
        assert!(!info.is_tm2121());
        assert!(info.is_redmibook_2025());
    }
}
