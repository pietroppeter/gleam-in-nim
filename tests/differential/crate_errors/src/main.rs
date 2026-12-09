// Builds every variant of `gleam_core::Error` that no command of the reference can be made to
// return in a test, with fixed values, and prints one JSON line per error: its name and
// `Error::pretty_string`. tests/test_crate_errors.nim builds the same values in the port and
// compares with tests/golden/crate_errors/cases.jsonl, which run.sh writes from this output.
use camino::Utf8PathBuf;
use src_span::SrcSpan;
use gleam_core::error::{Error, UnknownImportDetails};
use std::path::PathBuf;

fn main() {
    let src = "import wibble/wobble\n\npub fn main() { Nil }\n";
    let cases: Vec<(&str, Error)> = vec![
        ("UnknownImport", Error::UnknownImport {
            import: "wibble/wobble".into(),
            details: Box::new(UnknownImportDetails {
                module: "app".into(),
                location: SrcSpan { start: 7, end: 20 },
                path: Utf8PathBuf::from("src/app.gleam"),
                src: src.into(),
                modules: vec!["wibble/wobbles".into(), "gleam/io".into()],
            }),
        }),
        ("UnknownImportNoSuggestion", Error::UnknownImport {
            import: "wibble/wobble".into(),
            details: Box::new(UnknownImportDetails {
                module: "app".into(),
                location: SrcSpan { start: 7, end: 20 },
                path: Utf8PathBuf::from("src/app.gleam"),
                src: src.into(),
                modules: vec!["gleam/io".into(), "gleam/list".into()],
            }),
        }),
        ("NonUtf8Path", Error::NonUtf8Path { path: PathBuf::from("/home/user/project") }),
        ("ZipFinish", Error::ZipFinish("invalid archive".into())),
        ("ProjectRootAlreadyExist", Error::ProjectRootAlreadyExist { path: "my_project".into() }),
        ("VersionDoesNotMatch", Error::VersionDoesNotMatch {
            toml_ver: "1.0.0".into(), app_ver: "1.0.1".into() }),
        ("DependencyCanonicalizationFailed", Error::DependencyCanonicalizationFailed("wibble".into())),
        ("JavaScriptPreludeRequired", Error::JavaScriptPreludeRequired),
        ("CannotPublishLeakedInternalType", Error::CannotPublishLeakedInternalType {
            unfinished: vec!["app/one".into(), "app/two".into()] }),
        ("CorruptManifest", Error::CorruptManifest),
        ("IncompatibleLockedVersion", Error::IncompatibleLockedVersion {
            error: "An incompatible version of wibble is locked".into() }),
        ("DependencyResolutionError", Error::DependencyResolutionError(
            "An error occurred while choosing the version of wibble: boom".into())),
    ];
    for (name, error) in cases {
        let line = serde_json::json!({"name": name, "pretty": error.pretty_string()});
        println!("{line}");
    }
}
