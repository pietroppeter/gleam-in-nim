// Reads cases from stdin, one per line:
//   secs nanos codegen(0|1) deps source
// where deps is `-` or `name:start:end,...` and source is hex. Prints, per
// case, the XXH3 fingerprint of the source and the bitcode of the metadata, in
// hex: `fingerprint bytes`.
use ecow::EcoString;
use src_span::{LineNumbers, SrcSpan};
use std::io::BufRead;
use std::time::{Duration, SystemTime};

#[derive(Debug, PartialEq, Clone, Copy, serde::Serialize, serde::Deserialize)]
pub struct SourceFingerprint(u64);

#[derive(Debug, serde::Serialize, serde::Deserialize)]
pub(crate) struct CacheMetadata {
    pub mtime: SystemTime,
    pub codegen_performed: bool,
    pub dependencies: Vec<(EcoString, SrcSpan)>,
    pub fingerprint: SourceFingerprint,
    pub line_numbers: LineNumbers,
}

fn unhex(s: &str) -> Vec<u8> {
    (0..s.len() / 2).map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap()).collect()
}

fn main() {
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let parts: Vec<&str> = line.split(' ').collect();
        let secs: u64 = parts[0].parse().unwrap();
        let nanos: u32 = parts[1].parse().unwrap();
        let codegen = parts[2] == "1";
        let dependencies = if parts[3] == "-" {
            vec![]
        } else {
            parts[3]
                .split(',')
                .map(|d| {
                    let f: Vec<&str> = d.split(':').collect();
                    (EcoString::from(f[0]), SrcSpan { start: f[1].parse().unwrap(), end: f[2].parse().unwrap() })
                })
                .collect()
        };
        let source = String::from_utf8(unhex(parts.get(4).copied().unwrap_or(""))).unwrap();
        let fingerprint = SourceFingerprint(xxhash_rust::xxh3::xxh3_64(source.as_bytes()));
        let meta = CacheMetadata {
            mtime: SystemTime::UNIX_EPOCH + Duration::new(secs, nanos),
            codegen_performed: codegen,
            dependencies,
            fingerprint,
            line_numbers: LineNumbers::new(&source),
        };
        let bytes = bitcode::serialize(&meta).unwrap();
        let back: CacheMetadata = bitcode::deserialize(&bytes).unwrap();
        assert_eq!(back.line_numbers, meta.line_numbers);
        let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
        println!("{} {}", fingerprint.0, hex);
    }
}
