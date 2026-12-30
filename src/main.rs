mod geometry;
mod session;

#[cfg(target_os = "macos")]
mod macos {
    use crate::geometry::{calculate, Invalid, Layout, Panel, Settings};
    use crate::session::{Action, Phase, Session};
    use std::cell::RefCell;
    use std::ffi::{c_char, CStr};

    unsafe extern "C" {
        fn dk_run_app() -> i32;
        fn dk_probe_display(width: u32, height: u32, hidpi: u8) -> i32;
        fn dk_find_panel(panel: *mut Panel) -> u8;
        fn dk_status(text: *const c_char, running: u8);
        fn dk_start(token: u64, panel: Panel, layout: Layout);
        fn dk_present(token: u64);
        fn dk_pause();
        fn dk_stop();
    }

    #[derive(Default)]
    struct App {
        session: Session,
        settings: Option<Settings>,
    }

    thread_local! {
        static APP: RefCell<App> = RefCell::new(App::default());
    }

    fn panel() -> Panel {
        let mut panel = Panel::default();
        unsafe { dk_find_panel(&mut panel) };
        panel
    }

    fn status(message: &CStr, running: bool) {
        unsafe { dk_status(message.as_ptr(), u8::from(running)) };
    }

    fn validation_message(error: Invalid) -> &'static CStr {
        match error {
            Invalid::Panel => c"Panel bawaan MacBook tidak bisa dideteksi.",
            Invalid::Margin => {
                c"Margin kiri terlalu besar atau tidak valid. Sisakan ruang untuk desktop."
            }
            Invalid::Measurement => {
                c"Ukuran fisik panel tidak tersedia. Masukkan margin dalam poin."
            }
            Invalid::Mode => {
                c"Resolusi di luar rentang yang dapat dicoba. Periksa lebar, tinggi, dan HiDPI."
            }
        }
    }

    fn apply(action: Action) {
        match action {
            Action::None => {}
            Action::Start(token) => {
                let Some(settings) = APP.with_borrow(|app| app.settings) else {
                    return;
                };
                let panel = panel();
                match calculate(panel, settings) {
                    Ok(layout) => {
                        status(c"Menyiapkan layar virtual dan menunggu gambar…", true);
                        unsafe { dk_start(token, panel, layout) };
                    }
                    Err(error) => dk_rust_failed(token, validation_message(error).as_ptr()),
                }
            }
            Action::Present(token) => unsafe { dk_present(token) },
            Action::Pause => {
                unsafe { dk_pause() };
                status(
                    c"Dijeda. Tampilan akan pulih setelah Mac bisa dipakai lagi.",
                    true,
                );
            }
            Action::Restore => unsafe { dk_stop() },
        }
    }

    #[no_mangle]
    extern "C" fn dk_rust_layout(panel: Panel, settings: Settings, result: *mut Layout) -> u32 {
        match calculate(panel, settings) {
            Ok(layout) if !result.is_null() => {
                unsafe { result.write(layout) };
                0
            }
            Ok(_) => Invalid::Panel as u32,
            Err(error) => error as u32,
        }
    }

    #[no_mangle]
    extern "C" fn dk_rust_activate(settings: Settings) {
        let action = APP.with_borrow_mut(|app| {
            let action = app.session.activate();
            if matches!(action, Action::Start(_)) {
                app.settings = Some(settings);
            }
            action
        });
        apply(action);
    }

    #[no_mangle]
    extern "C" fn dk_rust_first_frame(token: u64) {
        let action = APP.with_borrow_mut(|app| app.session.first_frame(token));
        apply(action);
    }

    #[no_mangle]
    extern "C" fn dk_rust_failed(token: u64, message: *const c_char) {
        let action = APP.with_borrow_mut(|app| {
            let action = app.session.failed(token);
            if action == Action::Restore {
                app.settings = None;
            }
            action
        });
        if action == Action::Restore {
            let message = if message.is_null() {
                c"Stream berhenti. Desktop bawaan tersedia lagi."
            } else {
                unsafe { CStr::from_ptr(message) }
            };
            apply(action);
            status(message, false);
        }
    }

    #[no_mangle]
    extern "C" fn dk_rust_stop() {
        let action = APP.with_borrow_mut(|app| {
            app.settings = None;
            app.session.stop()
        });
        if action == Action::Restore {
            apply(action);
            status(c"Mode berhenti. Desktop bawaan tersedia lagi.", false);
        }
    }

    #[no_mangle]
    extern "C" fn dk_rust_blocker(mask: u8, blocked: u8) {
        let action = APP.with_borrow_mut(|app| app.session.set_blocker(mask, blocked != 0));
        apply(action);
    }

    #[no_mangle]
    extern "C" fn dk_rust_current(token: u64) -> u8 {
        u8::from(APP.with_borrow(|app| {
            matches!(app.session.phase(), Phase::Starting(x) | Phase::Showing(x) if x == token)
        }))
    }

    pub fn run() -> i32 {
        let args: Vec<_> = std::env::args().skip(1).collect();
        match args.as_slice() {
            [] => unsafe { dk_run_app() },
            [flag] if flag == "--diagnose" => {
                let panel = panel();
                if panel.id == 0 {
                    eprintln!("Panel bawaan tidak tersedia di sesi ini.");
                    return 1;
                }
                println!(
                    "panel_id={} logical={}x{} backing_scale={} width_mm={}",
                    panel.id, panel.width, panel.height, panel.scale, panel.width_mm
                );
                0
            }
            [flag, width, height] if flag == "--probe-display" => {
                let (Ok(width), Ok(height)) = (width.parse(), height.parse()) else {
                    return usage();
                };
                if !(64..=8192).contains(&width) || !(64..=8192).contains(&height) {
                    return usage();
                }
                unsafe { dk_probe_display(width, height, 1) }
            }
            _ => usage(),
        }
    }

    fn usage() -> i32 {
        eprintln!("screen-inset | --diagnose | --probe-display WIDTH HEIGHT");
        2
    }
}

fn main() {
    #[cfg(target_os = "macos")]
    std::process::exit(macos::run());
    #[cfg(not(target_os = "macos"))]
    {
        eprintln!("ScreenInset membutuhkan macOS.");
        std::process::exit(2);
    }
}
