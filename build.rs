use std::{env, path::PathBuf, process::Command};

fn main() {
    println!("cargo:rerun-if-changed=native/platform.m");
    println!("cargo:rerun-if-changed=native/platform.h");

    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }

    let arch = match env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
        Ok("aarch64") => "arm64",
        Ok("x86_64") => "x86_64",
        _ => panic!("unsupported macOS target architecture"),
    };
    let out = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo OUT_DIR"));
    let object = out.join("platform.o");
    let archive = out.join("libscreen_inset_platform.a");
    let status = Command::new("xcrun")
        .args([
            "--sdk",
            "macosx",
            "clang",
            "-arch",
            arch,
            "-mmacosx-version-min=13.0",
            "-fobjc-arc",
            "-fmodules",
            "-Wall",
            "-Wextra",
        ])
        .arg(format!(
            "-fmodules-cache-path={}",
            out.join("clang-modules").display()
        ))
        .args(["-c", "native/platform.m", "-o"])
        .arg(&object)
        .status()
        .expect("run Apple clang from the Xcode Command Line Tools");
    assert!(status.success(), "could not compile the macOS bridge");
    let status = Command::new("xcrun")
        .args(["--sdk", "macosx", "libtool", "-static", "-o"])
        .arg(&archive)
        .arg(&object)
        .status()
        .expect("run Apple libtool");
    assert!(status.success(), "could not archive the macOS bridge");

    println!("cargo:rustc-link-search=native={}", out.display());
    println!("cargo:rustc-link-lib=static=screen_inset_platform");
    for framework in [
        "AppKit",
        "Carbon",
        "CoreGraphics",
        "CoreImage",
        "CoreMedia",
        "CoreVideo",
        "Foundation",
        "Metal",
        "MetalKit",
        "QuartzCore",
        "ScreenCaptureKit",
    ] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
    println!("cargo:rustc-link-lib=objc");
}
