// Differential test driver: reads paths, one per line, of files that hold the
// body of a response of repo.hex.pm (`/packages/NAME`, gzipped and signed),
// parses each with upstream's `repository_v2_get_package_response` and prints
// what it got in a fixed text form (driver.nim prints the same):
//
//   package NAME REPOSITORY
//   advisory ID|SUMMARY|HTML_URL|RATING|SCORE_BITS|API_URL|ALIASES
//   release VERSION OUTER_CHECKSUM RETIREMENT ADVISORY_IDS
//     dependency NAME REQUIREMENT OPTIONAL APP REPOSITORY      (sorted by name)
//
// or one line `error KIND`. The first argument is the file of the public key.
use std::io::{self, BufRead, Write};

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn opt(value: &Option<String>) -> String {
    value.clone().unwrap_or_else(|| "-".into())
}

fn kind(error: &hexpm::ApiError) -> &'static str {
    use hexpm::ApiError::*;
    match error {
        Json(_) => "Json",
        Io(_) => "Io",
        RateLimited => "RateLimited",
        InvalidCredentials => "InvalidCredentials",
        UnexpectedResponse(_, _) => "UnexpectedResponse",
        InvalidPackageNameFormat(_) => "InvalidPackageNameFormat",
        IncorrectPayloadSignature => "IncorrectPayloadSignature",
        InvalidProtobuf(_) => "InvalidProtobuf",
        InvalidVersionFormat(_) => "InvalidVersionFormat",
        NotFound => "NotFound",
        InvalidVersionRequirementFormat(_) => "InvalidVersionRequirementFormat",
        IncorrectChecksum => "IncorrectChecksum",
        _ => "Other",
    }
}

fn describe(package: &hexpm::Package) -> String {
    let mut out = format!("package {} {}\n", package.name, package.repository);
    for a in &package.advisories {
        out += &format!(
            "advisory {}|{}|{}|{}|{}|{}|{}\n",
            a.id,
            a.summary,
            a.html_url,
            a.cvss_rating.as_ref().map(|r| r.to_str()).unwrap_or("-"),
            a.cvss_score.map(|s| format!("{:08x}", s.to_bits())).unwrap_or_else(|| "-".into()),
            a.api_url,
            a.aliases.join(","),
        );
    }
    for r in &package.releases {
        let retirement = match &r.retirement_status {
            Some(status) => format!("{}:{}", status.reason.to_str(), status.message),
            None => "-".into(),
        };
        let advisories: Vec<&str> = r.security_advisories.iter().map(|a| a.id.as_str()).collect();
        out += &format!("release {} {} {} [{}]\n", r.version, hex(&r.outer_checksum), retirement, advisories.join(","));
        let mut names: Vec<&String> = r.requirements.keys().collect();
        names.sort();
        for name in names {
            let d = &r.requirements[name];
            out += &format!("  dependency {} {} {} {} {}\n", name, d.requirement, d.optional, opt(&d.app), opt(&d.repository));
        }
    }
    out
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let key = std::fs::read(std::env::args().nth(1).expect("the key file")).expect("the key");
    let stdin = io::stdin();
    let mut out = io::BufWriter::new(io::stdout().lock());
    for line in stdin.lock().lines() {
        let path = line.unwrap();
        let body = std::fs::read(&path).expect("a body");
        let response = http::Response::builder().status(200).body(body).unwrap();
        let text = match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| hexpm::repository_v2_get_package_response(response, &key))) {
            Ok(Ok(package)) => describe(&package),
            Ok(Err(error)) => format!("error {}\n", kind(&error)),
            Err(_) => "panic\n".into(),
        };
        write!(out, "{text}").unwrap();
    }
}
