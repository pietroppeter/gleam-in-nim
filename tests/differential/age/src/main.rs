// The Rust half of tests/differential/age: one command per line on stdin,
// arguments as "x" then hex, one answer line per command on stdout.
//
//   enc LOGN PLAINTEXT PASSPHRASE  ->  ARMORED (hex)
//   dec MAXLOGN CIPHERTEXT PASSPHRASE  ->  OK PLAINTEXT (hex) | ERR Kind
//
// Encryption is age::encrypt_and_armor with an scrypt recipient whose work
// factor is set (upstream measures about a second), decryption age::decrypt
// with an scrypt identity whose maximum work factor is set.
use std::io::{BufRead, Write};

fn unhex(s: &str) -> Vec<u8> {
    let s = &s[1..];
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

fn hex(b: &[u8]) -> String {
    std::iter::once("x".to_string()).chain(b.iter().map(|x| format!("{x:02x}"))).collect()
}

fn kind(e: &age::DecryptError) -> &'static str {
    use age::DecryptError::*;
    match e {
        DecryptionFailed => "DecryptionFailed",
        ExcessiveWork { .. } => "ExcessiveWork",
        InvalidHeader => "InvalidHeader",
        InvalidMac => "InvalidMac",
        Io(_) => "Io",
        NoMatchingKeys => "NoMatchingKeys",
        UnknownFormat => "UnknownFormat",
        _ => "Other",
    }
}

fn main() {
    let stdin = std::io::stdin();
    let mut out = std::io::stdout().lock();
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        let parts: Vec<&str> = line.split(' ').collect();
        let passphrase = String::from_utf8(unhex(parts[3])).unwrap();
        let secret = age::secrecy::SecretString::from(passphrase);
        match parts[0] {
            "enc" => {
                let mut recipient = age::scrypt::Recipient::new(secret);
                recipient.set_work_factor(parts[1].parse().unwrap());
                let armored = age::encrypt_and_armor(&recipient, &unhex(parts[2])).unwrap();
                writeln!(out, "{}", hex(armored.as_bytes())).unwrap();
            }
            "dec" => {
                let mut identity = age::scrypt::Identity::new(secret);
                identity.set_max_work_factor(parts[1].parse().unwrap());
                match age::decrypt(&identity, &unhex(parts[2])) {
                    Ok(plain) => writeln!(out, "OK {}", hex(&plain)).unwrap(),
                    Err(e) => writeln!(out, "ERR {}", kind(&e)).unwrap(),
                }
            }
            _ => panic!("unknown command"),
        }
        out.flush().unwrap();
    }
}
