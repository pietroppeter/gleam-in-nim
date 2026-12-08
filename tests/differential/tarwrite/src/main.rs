// For each spec file given, the archive it describes, written to SPEC.rs.out.
// A spec is lines of tab-separated fields:
//   gzip                      compress the archive (as contents.tar.gz)
//   file  PATH  NAME          add_to_tar_from_file_system: append_path_with_name
//   data  NAME  PATH          add_to_tar_from_memory: the bytes of PATH as NAME
// and `finish` at the end, as publish.rs does.
use std::io::Write;

fn add<W: Write>(builder: &mut tar::Builder<W>, line: &str) -> Result<(), String> {
    let fields: Vec<&str> = line.split('\t').collect();
    match fields[0] {
        "file" => builder
            .append_path_with_name(fields[1], fields[2])
            .map_err(|e| e.to_string()),
        "data" => {
            let data = std::fs::read(fields[2]).expect("read data");
            let mut header = tar::Header::new_gnu();
            header.set_mode(0o600);
            header.set_size(data.len() as u64);
            header.set_cksum();
            builder
                .append_data(&mut header, fields[1], data.as_slice())
                .map_err(|e| e.to_string())
        }
        _ => Ok(()),
    }
}

fn run(spec: &str) -> Result<Vec<u8>, String> {
    let lines: Vec<&str> = spec.lines().filter(|l| !l.is_empty()).collect();
    let mut out = Vec::new();
    if lines.first() == Some(&"gzip") {
        let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(
            &mut out,
            flate2::Compression::default(),
        ));
        for line in &lines[1..] {
            add(&mut builder, line)?;
        }
        builder.finish().map_err(|e| e.to_string())?;
        builder.into_inner().unwrap().finish().unwrap();
    } else {
        let mut builder = tar::Builder::new(&mut out);
        for line in &lines {
            add(&mut builder, line)?;
        }
        builder.finish().map_err(|e| e.to_string())?;
    }
    Ok(out)
}

fn main() {
    for path in std::env::args().skip(1) {
        let spec = std::fs::read_to_string(&path).expect("read spec");
        let out = match run(&spec) {
            Ok(bytes) => bytes,
            Err(message) => format!("ERROR {message}\n").into_bytes(),
        };
        std::fs::write(format!("{path}.rs.out"), out).expect("write");
    }
}
