// For each input file, the gzip that flate2 writes, written next to it as
// FILE.rs.gz. A tar file (name ending in .tar) is fed the way tar::Builder
// feeds the encoder: per entry a 512-byte header, the data in pieces of
// 8 KiB (std::io::copy), the padding; then the two zero blocks of `finish`.
// A file whose name ends in .cut is fed in pieces of 1 to 20000 bytes from a
// fixed pseudo-random sequence. Any other file is fed in pieces of 512 and
// 7919 bytes.
use std::io::Write;

fn tar_pieces(data: &[u8]) -> Vec<(usize, usize)> {
    let mut pieces = Vec::new();
    let mut pos = 0;
    while pos + 1024 < data.len() && data[pos..pos + 512].iter().any(|&b| b != 0) {
        let field = &data[pos + 124..pos + 136];
        let text: String = field.iter().take_while(|&&b| b != 0 && b != b' ').map(|&b| b as char).collect();
        let size = usize::from_str_radix(text.trim_start_matches(' '), 8).unwrap_or(0);
        pieces.push((pos, pos + 512));
        pos += 512;
        let mut left = size;
        while left > 0 {
            let n = std::cmp::min(left, 8192);
            pieces.push((pos, pos + n));
            pos += n;
            left -= n;
        }
        let pad = (512 - size % 512) % 512;
        if pad > 0 {
            pieces.push((pos, pos + pad));
            pos += pad;
        }
    }
    pieces.push((pos, data.len()));
    pieces
}

fn main() {
    for path in std::env::args().skip(1) {
        let data = std::fs::read(&path).expect("read");
        let mut out = Vec::new();
        {
            let mut encoder =
                flate2::write::GzEncoder::new(&mut out, flate2::Compression::default());
            if path.ends_with(".tar") {
                for (a, b) in tar_pieces(&data) {
                    encoder.write_all(&data[a..b]).expect("write");
                }
            } else if path.ends_with(".cut") {
                let mut x: u64 = 1;
                let mut pos = 0;
                while pos < data.len() {
                    x = (x * 1103515245 + 12345) % (1 << 31);
                    let end = std::cmp::min(data.len(), pos + 1 + (x % 20000) as usize);
                    encoder.write_all(&data[pos..end]).expect("write");
                    pos = end;
                }
            } else {
                let mut pos = 0;
                let mut piece = 512;
                while pos < data.len() {
                    let end = std::cmp::min(data.len(), pos + piece);
                    encoder.write_all(&data[pos..end]).expect("write");
                    pos = end;
                    piece = if piece == 512 { 7919 } else { 512 };
                }
            }
            encoder.finish().expect("finish");
        }
        std::fs::write(format!("{path}.rs.gz"), out).expect("write");
    }
}
