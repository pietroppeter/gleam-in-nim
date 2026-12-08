// The reference side of tests/differential/tar: for each line of stdin,
// `CHECKSUM<TAB>PROJECT_ROOT<TAB>PACKAGE`, unpack the tarball
// `$XDG_CACHE_HOME/gleam/hex/hexpm/packages/CHECKSUM.tar` into the project's
// build/packages/PACKAGE with gleam-core's `Downloader`, and print one line:
// `ok true|false`, or `error` and the error as `gleam` prints it (escaped).
use std::io::BufRead;

use camino::Utf8PathBuf;
use flate2::read::GzDecoder;
use gleam_cli::fs::ProjectIO;
use gleam_core::{
    Error, Result,
    hex::Downloader,
    io::{HttpClient, TarUnpacker, WrappedReader},
    manifest::{Base16Checksum, ManifestPackage, ManifestPackageSource},
    paths::ProjectPaths,
};

// compiler-cli/src/dependencies.rs, `Untar`
struct Untar;

impl TarUnpacker for Untar {
    fn io_result_entries<'a>(
        &self,
        archive: &'a mut tar::Archive<WrappedReader>,
    ) -> std::io::Result<tar::Entries<'a, WrappedReader>> {
        archive.entries()
    }

    fn io_result_unpack(
        &self,
        path: &camino::Utf8Path,
        mut archive: tar::Archive<GzDecoder<tar::Entry<'_, WrappedReader>>>,
    ) -> std::io::Result<()> {
        archive.unpack(path)
    }
}

struct NoHttp;

#[async_trait::async_trait]
impl HttpClient for NoHttp {
    async fn send(&self, _: http::Request<Vec<u8>>) -> Result<http::Response<Vec<u8>>, Error> {
        panic!("no HTTP in this test")
    }
}

fn unhex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn main() {
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut parts = line.split('\t');
        let (checksum, root, name) = (parts.next().unwrap(), parts.next().unwrap(), parts.next().unwrap());
        let downloader = Downloader::new(
            ProjectIO::boxed(),
            ProjectIO::boxed(),
            Box::new(NoHttp),
            Box::new(Untar),
            None,
            ProjectPaths::new(Utf8PathBuf::from(root)),
        );
        let package = ManifestPackage {
            name: name.into(),
            version: hexpm::version::Version::new(1, 0, 0),
            build_tools: vec!["gleam".into()],
            otp_app: None,
            requirements: vec![],
            source: ManifestPackageSource::Hex { outer_checksum: Base16Checksum(unhex(checksum)) },
        };
        match downloader.extract_package_from_cache(&package) {
            Ok(done) => println!("ok {done}"),
            Err(error) => println!("error {}", error.pretty_string().escape_default()),
        }
    }
}
