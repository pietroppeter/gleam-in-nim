// For each input file, the gzip that flate2 writes, fed in pieces the way
// tar::Builder feeds it (a 512-byte header, then the data in pieces of
// varying size), written next to it as FILE.rs.gz.
use std::io::Write;

fn main() {
    for path in std::env::args().skip(1) {
        let data = std::fs::read(&path).expect("read");
        let mut out = Vec::new();
        {
            let mut encoder =
                flate2::write::GzEncoder::new(&mut out, flate2::Compression::default());
            let mut pos = 0;
            let mut piece = 512;
            while pos < data.len() {
                let end = std::cmp::min(data.len(), pos + piece);
                encoder.write_all(&data[pos..end]).expect("write");
                pos = end;
                piece = if piece == 512 { 7919 } else { 512 };
            }
            encoder.finish().expect("finish");
        }
        std::fs::write(format!("{path}.rs.gz"), out).expect("write");
    }
}
