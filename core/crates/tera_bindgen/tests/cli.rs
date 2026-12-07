use std::process::Command;

#[test]
fn generate_help_exposes_the_binding_options_used_by_the_producer() {
    let output = Command::new(env!("CARGO_BIN_EXE_tera_bindgen"))
        .args(["generate", "--help"])
        .output()
        .expect("launch binding generator");
    assert!(output.status.success());
    let help = String::from_utf8(output.stdout).expect("UTF-8 generator help");
    for argument in ["--language", "--out-dir", "--metadata-no-deps"] {
        assert!(
            help.contains(argument),
            "missing producer option {argument}"
        );
    }
}

#[test]
fn rejects_unknown_generator_subcommand() {
    let unknown = "unrecognized_tera_bindgen_command";
    let output = Command::new(env!("CARGO_BIN_EXE_tera_bindgen"))
        .arg(unknown)
        .output()
        .expect("launch binding generator");
    assert_eq!(output.status.code(), Some(2));
    let diagnostic = String::from_utf8(output.stderr).expect("UTF-8 generator diagnostic");
    assert!(diagnostic.contains("unrecognized subcommand"));
    assert!(diagnostic.contains(unknown));
}
