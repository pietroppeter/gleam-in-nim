The test files of upstream's hexpm crate (`hexpm/test/` at Gleam v1.19.2), copied unchanged:
a registry record (`package_exfmt`), the list of versions (`versions`), the key they are signed
with (`public_key`), a tarball (`gleam_stdlib-0.14.0.tar`) and the gzipped tar the API tests send (`example.tar.gz`).

`package_exfmt.expected` is what the crate reads from `package_exfmt`, in the text form of
`tests/differential/hexpm/src/main.rs`, made by that driver; do not edit.
