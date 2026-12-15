fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").unwrap() == "macos" {
        let out = std::env::var("OUT_DIR").unwrap();
        let arch = std::env::var("CARGO_CFG_TARGET_ARCH")
            .unwrap()
            .replace("aarch64", "arm64");
        let files = ["../../Sources/Selection.swift", "SelectionBridge.swift"];
        for file in files {
            println!("cargo:rerun-if-changed={file}");
        }
        let status = std::process::Command::new("xcrun")
            .args([
                "swiftc",
                "-swift-version",
                "5",
                "-target",
                &format!("{arch}-apple-macos14.0"),
                "-emit-library",
                "-static",
                "-O",
            ])
            .args(files)
            .args(["-o", &format!("{out}/libselection.a")])
            .status()
            .unwrap();
        assert!(status.success());
        println!("cargo:rustc-link-search=native={out}");
        println!("cargo:rustc-link-lib=static=selection");
        println!("cargo:rustc-link-search=native=/usr/lib/swift");
        let sdk = std::process::Command::new("xcrun")
            .arg("--show-sdk-path")
            .output()
            .unwrap();
        println!(
            "cargo:rustc-link-search=native={}/usr/lib/swift",
            String::from_utf8(sdk.stdout).unwrap().trim()
        );
        println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    }
    tauri_build::build()
}
