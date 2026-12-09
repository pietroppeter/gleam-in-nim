// Differential test driver for the API side of the hexpm crate. Reads cases,
// one per line, tab-separated, every argument hex-encoded (`-` is None), and
// prints for each a block that driver.nim prints the same:
//
//   request:  `R METHOD URI`, `H NAME: VALUE` per header (HeaderMap order),
//             `B HEX_OF_BODY`
//   answer:   `O ...` (what was read), or `E KIND DISPLAY` for an error
//             (`E Json` alone: serde_json's message says where, the port's
//             does not; docs/divergences.md)
//
//   a panic: `P MESSAGE`
//
// then a line `.`. See run.sh for the cases.
use ecow::EcoString;
use hexpm::{ApiError, Config, Credentials, OwnerLevel, RetirementReason, WriteActionCredentials};
use std::io::{self, BufRead, Write};

fn unhex(s: &str) -> String {
    let bytes: Vec<u8> = (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap())
        .collect();
    String::from_utf8(bytes).unwrap()
}

fn unhex_bytes(s: &str) -> Vec<u8> {
    (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).unwrap())
        .collect()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn opt(s: &str) -> Option<String> {
    if s == "-" { None } else { Some(unhex(s)) }
}

fn write_credentials(s: &str) -> WriteActionCredentials {
    let parts: Vec<&str> = s.split(':').collect();
    match parts[0] {
        "k" => WriteActionCredentials::ApiKey(EcoString::from(unhex(parts[1]))),
        _ => WriteActionCredentials::OAuthAccessToken {
            access_token: EcoString::from(unhex(parts[1])),
            one_time_password: EcoString::from(unhex(parts[2])),
        },
    }
}

fn read_credentials(s: &str) -> Credentials {
    let parts: Vec<&str> = s.split(':').collect();
    match parts[0] {
        "k" => Credentials::ApiKey(EcoString::from(unhex(parts[1]))),
        _ => Credentials::OAuthAccessToken(EcoString::from(unhex(parts[1]))),
    }
}

fn reason(s: &str) -> RetirementReason {
    match s {
        "other" => RetirementReason::Other,
        "invalid" => RetirementReason::Invalid,
        "security" => RetirementReason::Security,
        "deprecated" => RetirementReason::Deprecated,
        _ => RetirementReason::Renamed,
    }
}

fn error_kind(error: &ApiError) -> &'static str {
    use ApiError::*;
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
        Forbidden => "Forbidden",
        NotReplacing => "NotReplacing",
        LateModification => "LateModification",
        LateDeletion => "LateDeletion",
        OAuthTimeout => "OAuthTimeout",
        OAuthAccessDenied => "OAuthAccessDenied",
        ExpiredToken => "ExpiredToken",
        OAuthRefreshTokenRejected => "OAuthRefreshTokenRejected",
        IncorrectOneTimePassword => "IncorrectOneTimePassword",
    }
}

fn error(e: &ApiError) -> String {
    match e {
        ApiError::Json(_) => "E Json\n".into(),
        _ => format!("E {} {}\n", error_kind(e), hex(e.to_string().as_bytes())),
    }
}

fn request(r: &http::Request<Vec<u8>>) -> String {
    let mut out = format!("R {} {}\n", r.method(), r.uri());
    for (name, value) in r.headers() {
        out += &format!("H {}: {}\n", name, value.to_str().unwrap_or("?"));
    }
    out += &format!("B {}\n", hex(r.body()));
    out
}

fn request_or_error(r: Result<http::Request<Vec<u8>>, ApiError>) -> String {
    match r {
        Ok(r) => request(&r),
        Err(e) => error(&e),
    }
}

fn unit(r: Result<(), ApiError>) -> String {
    match r {
        Ok(()) => "O ok\n".into(),
        Err(e) => error(&e),
    }
}

fn response(status: &str, authenticate: &str, body: &str) -> http::Response<Vec<u8>> {
    let mut builder = http::Response::builder().status(status.parse::<u16>().unwrap());
    if let Some(value) = opt(authenticate) {
        builder = builder.header("www-authenticate", value);
    }
    builder.body(unhex_bytes(body)).unwrap()
}

fn run(f: &[&str]) -> String {
    let config = Config::new();
    match f[0] {
        "remove_api_key" => request(&hexpm::api_remove_api_key_request(
            &unhex(f[1]), &write_credentials(f[2]), &config)),
        "retire" => request(&hexpm::api_retire_release_request(
            &unhex(f[1]), &unhex(f[2]), reason(f[3]), opt(f[4]).as_deref(),
            &write_credentials(f[5]), &config)),
        "unretire" => request(&hexpm::api_unretire_release_request(
            &unhex(f[1]), &unhex(f[2]), &write_credentials(f[3]), &config)),
        "remove_docs" => request_or_error(hexpm::api_remove_docs_request(
            &unhex(f[1]), &unhex(f[2]), &write_credentials(f[3]), &config)),
        "publish_docs" => request_or_error(hexpm::api_publish_docs_request(
            &unhex(f[1]), &unhex(f[2]), unhex_bytes(f[3]), &write_credentials(f[4]), &config)),
        "publish_package" => request(&hexpm::api_publish_package_request(
            unhex_bytes(f[1]), &write_credentials(f[2]), &config, f[3] == "true")),
        "revert" => request_or_error(hexpm::api_revert_release_request(
            &unhex(f[1]), &unhex(f[2]), &write_credentials(f[3]), &config)),
        "add_owner" => request(&hexpm::api_add_owner_request(
            &unhex(f[1]), &unhex(f[2]),
            if f[3] == "full" { OwnerLevel::Full } else { OwnerLevel::Maintainer },
            &write_credentials(f[4]), &config)),
        "transfer_owner" => request(&hexpm::api_transfer_owner_request(
            &unhex(f[1]), &unhex(f[2]), &write_credentials(f[3]), &config)),
        "remove_owner" => request(&hexpm::api_remove_owner_request(
            &unhex(f[1]), &unhex(f[2]), &write_credentials(f[3]), &config)),
        "device_auth" => request(&hexpm::oauth_device_authorisation_request(
            &unhex(f[1]), &unhex(f[2]), &config)),
        "refresh" => request(&hexpm::oauth_refresh_token_request(
            &unhex(f[1]), &unhex(f[2]), &config)),
        "me" => request(&hexpm::get_me_request(&read_credentials(f[1]), &config)),
        "revoke" => request(&hexpm::revoke_oauth_token_by_hash_request(
            &unhex(f[1]), &write_credentials(f[2]), &config)),
        "resp" => {
            let r = response(f[2], f[3], f[4]);
            match f[1] {
                "remove_api_key" => unit(hexpm::api_remove_api_key_response(r)),
                "retire" => unit(hexpm::api_retire_release_response(r)),
                "unretire" => unit(hexpm::api_unretire_release_response(r)),
                "remove_docs" => unit(hexpm::api_remove_docs_response(r)),
                "publish_docs" => unit(hexpm::api_publish_docs_response(r)),
                "publish_package" => unit(hexpm::api_publish_package_response(r)),
                "revert" => unit(hexpm::api_revert_release_response(r)),
                "add_owner" => unit(hexpm::api_add_owner_response(r)),
                "transfer_owner" => unit(hexpm::api_transfer_owner_response(r)),
                "remove_owner" => unit(hexpm::api_remove_owner_response(r)),
                "revoke" => unit(hexpm::revoke_oauth_token_by_hash_response(r)),
                "refresh" => match hexpm::oauth_refresh_token_response(r) {
                    Ok(t) => format!("O {} {}\n", hex(t.access_token.as_bytes()),
                        hex(t.refresh_token.as_bytes())),
                    Err(e) => error(&e),
                },
                "me" => match hexpm::get_me_response(r) {
                    Ok(me) => format!("O {}\n", hex(me.username.as_bytes())),
                    Err(e) => error(&e),
                },
                // A device authorisation, then the polls of f[5..] (STATUS:BODY each)
                _ => match hexpm::oauth_device_authorisation_response("the-client".into(), r) {
                    Err(e) => error(&e),
                    Ok(mut auth) => {
                        let mut out = format!("O {} {}\n", hex(auth.user_code.as_bytes()),
                            hex(auth.verification_uri.as_bytes()));
                        out += &request(&auth.poll_token_request(&config));
                        for poll in &f[5..] {
                            let (status, body) = poll.split_once(':').unwrap();
                            match auth.poll_token_response(response(status, "-", body)) {
                                Ok(hexpm::PollStep::Done(t)) => out += &format!("O done {} {}\n",
                                    hex(t.access_token.as_bytes()), hex(t.refresh_token.as_bytes())),
                                Ok(hexpm::PollStep::SleepThenPollAgain(d)) =>
                                    out += &format!("O sleep {}\n", d.as_secs()),
                                Err(e) => out += &error(&e),
                            }
                        }
                        out
                    }
                },
            }
        }
        other => panic!("unknown case {other}"),
    }
}

fn panic_message(payload: Box<dyn std::any::Any + Send>) -> String {
    match (payload.downcast_ref::<&str>(), payload.downcast_ref::<String>()) {
        (Some(s), _) => (*s).to_string(),
        (_, Some(s)) => s.clone(),
        _ => "unknown".into(),
    }
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let stdin = io::stdin();
    let mut out = io::BufWriter::new(io::stdout());
    for line in stdin.lock().lines() {
        let line = line.unwrap();
        if line.is_empty() { continue; }
        let fields: Vec<&str> = line.split('\t').collect();
        let result = std::panic::catch_unwind(|| run(&fields))
            .unwrap_or_else(|payload| format!("P {}\n", panic_message(payload)));
        write!(out, "{}.\n", result).unwrap();
    }
}
