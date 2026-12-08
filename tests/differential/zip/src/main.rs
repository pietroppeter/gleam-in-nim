// The Rust half: for each spec given (lines `PATH<TAB>NAME`), the archive that
// compiler-cli/src/fs.rs's ZipArchive writes (`add_file_from_disc` for each
// line, then `finish`), as SPEC.rs.out.
use std::fs::File;
use std::io::{self, Cursor, Write};

// A refused name gives `ERROR ` and zip's error as displayed.
fn run(spec: &str) -> Vec<u8> {
    let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
    for line in spec.lines().filter(|l| !l.is_empty()) {
        let (path, name) = line.split_once('\t').unwrap();
        if let Err(e) = zip.start_file(name.to_string(), zip::write::SimpleFileOptions::default()) {
            return format!("ERROR {e}\n").into_bytes();
        }
        let mut file = File::open(path).unwrap();
        let _: u64 = io::copy(&mut file, &mut zip).unwrap();
    }
    zip.finish().unwrap().into_inner()
}

fn main() {
    for path in std::env::args().skip(1) {
        let spec = std::fs::read_to_string(&path).unwrap();
        let mut out = File::create(format!("{path}.rs.out")).unwrap();
        out.write_all(&run(&spec)).unwrap();
    }
}
