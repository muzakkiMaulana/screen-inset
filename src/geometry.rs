#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Panel {
    pub id: u32,
    pub width: u32,
    pub height: u32,
    pub scale: f64,
    pub width_mm: f64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Settings {
    pub margin_value: f64,
    pub margin_in_cm: u8,
    pub custom_mode: u8,
    pub hidpi: u8,
    pub width: u32,
    pub height: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Layout {
    pub width: u32,
    pub height: u32,
    pub pixel_width: u32,
    pub pixel_height: u32,
    pub margin: u32,
    pub x: f64,
    pub y: f64,
    pub view_width: f64,
    pub view_height: f64,
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Invalid {
    Panel = 1,
    Margin = 2,
    Measurement = 3,
    Mode = 4,
}

pub fn calculate(panel: Panel, settings: Settings) -> Result<Layout, Invalid> {
    if panel.id == 0 || panel.width == 0 || panel.height == 0 || panel.scale <= 0.0 {
        return Err(Invalid::Panel);
    }
    if !settings.margin_value.is_finite() || settings.margin_value < 0.0 {
        return Err(Invalid::Margin);
    }

    let mut margin = settings.margin_value;
    if settings.margin_in_cm != 0 {
        if !panel.width_mm.is_finite() || panel.width_mm <= 0.0 {
            return Err(Invalid::Measurement);
        }
        margin = margin * 10.0 * f64::from(panel.width) / panel.width_mm;
    }
    let margin = margin.round();
    if margin >= f64::from(panel.width) {
        return Err(Invalid::Margin);
    }
    let margin = margin as u32;
    let usable_width = panel.width - margin;
    if usable_width < 64 {
        return Err(Invalid::Margin);
    }

    let (width, height) = if settings.custom_mode != 0 {
        (settings.width, settings.height)
    } else {
        (usable_width, panel.height)
    };
    let scale = if settings.hidpi != 0 { 2 } else { 1 };
    // A single capture texture cannot exceed Metal's supported texture dimensions.
    if !(64..=16384 / scale).contains(&width) || !(64..=16384 / scale).contains(&height) {
        return Err(Invalid::Mode);
    }

    let fit_scale = (f64::from(usable_width) / f64::from(width))
        .min(f64::from(panel.height) / f64::from(height));
    let view_width = f64::from(width) * fit_scale;
    let view_height = f64::from(height) * fit_scale;

    Ok(Layout {
        width,
        height,
        pixel_width: width * scale,
        pixel_height: height * scale,
        margin,
        x: (f64::from(panel.width) - view_width).max(f64::from(margin)),
        y: ((f64::from(panel.height) - view_height) / 2.0).max(0.0),
        view_width,
        view_height,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const MACBOOK: Panel = Panel {
        id: 1,
        width: 1440,
        height: 900,
        scale: 2.0,
        width_mm: 286.5,
    };

    #[test]
    fn automatic_mode_matches_the_macbook_preset() {
        let settings = Settings {
            margin_value: 136.0,
            hidpi: 1,
            ..Settings::default()
        };
        let layout = calculate(MACBOOK, settings).unwrap();
        assert_eq!(
            (layout.width, layout.height, layout.x, layout.y),
            (1304, 900, 136.0, 0.0)
        );
        assert_eq!((layout.pixel_width, layout.pixel_height), (2608, 1800));
    }

    #[test]
    fn custom_mode_keeps_all_edges_and_its_aspect_ratio() {
        let settings = Settings {
            margin_value: 136.0,
            custom_mode: 1,
            width: 1280,
            height: 800,
            hidpi: 1,
            ..Settings::default()
        };
        let layout = calculate(MACBOOK, settings).unwrap();
        assert_eq!(
            (layout.x, layout.y, layout.view_width, layout.view_height),
            (136.0, 42.5, 1304.0, 815.0)
        );
    }

    #[test]
    fn physical_estimate_is_calibrated_against_panel_width() {
        let settings = Settings {
            margin_value: 2.7,
            margin_in_cm: 1,
            ..Settings::default()
        };
        assert_eq!(calculate(MACBOOK, settings).unwrap().margin, 136);
        assert_eq!(
            calculate(
                Panel {
                    width_mm: 0.0,
                    ..MACBOOK
                },
                settings
            ),
            Err(Invalid::Measurement)
        );
        assert_eq!(
            calculate(
                Panel {
                    width: 1728,
                    width_mm: 340.0,
                    ..MACBOOK
                },
                settings
            )
            .unwrap()
            .margin,
            137
        );
    }

    #[test]
    fn invalid_margin_and_unrepresentable_backing_mode_are_rejected() {
        let invalid = Settings {
            margin_value: f64::NAN,
            ..Settings::default()
        };
        assert_eq!(calculate(MACBOOK, invalid), Err(Invalid::Margin));
        let too_wide = Settings {
            custom_mode: 1,
            hidpi: 1,
            width: 8193,
            height: 800,
            ..Settings::default()
        };
        assert_eq!(calculate(MACBOOK, too_wide), Err(Invalid::Mode));
    }
}
