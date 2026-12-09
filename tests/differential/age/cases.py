"""Cases for tests/differential/age (see run.sh).

  python3 cases.py encrypt N SEED   -> enc lines for both drivers
  python3 cases.py mutate FILE SEED -> dec lines: every file of FILE ("x" and hex,
                                       one armored file per line) and its mutants
"""
import base64, random, sys

ALPHABET = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"


def passphrase(rng):
    pool = ["", "a", "hunter2", "correct horse battery staple", "pässwörd", "日本語 🦊",
            "x" * 200, "with space ", "\ttab\n"]
    if rng.random() < 0.5:
        return rng.choice(pool)
    return "".join(chr(rng.randrange(32, 127)) for _ in range(rng.randrange(1, 40)))


def encrypt(n, seed):
    rng = random.Random(seed)
    sizes = [0, 1, 2, 15, 16, 17, 31, 32, 33, 47, 48, 63, 64, 65, 100, 1000,
             65535, 65536, 65537, 131071, 131072, 131073, 200000]
    for i in range(n):
        size = sizes[i] if i < len(sizes) else rng.randrange(0, 3000)
        plain = bytes(rng.randrange(256) for _ in range(size))
        log_n = rng.randrange(1, 9)
        print("enc", log_n, "x" + plain.hex(), "x" + passphrase(rng).encode().hex())


def armor(binary, crlf=False):
    nl = b"\r\n" if crlf else b"\n"
    enc = base64.b64encode(binary)
    lines = [enc[i:i + 64] for i in range(0, len(enc), 64)]
    return (b"-----BEGIN AGE ENCRYPTED FILE-----" + nl + nl.join(lines) + nl +
            b"-----END AGE ENCRYPTED FILE-----" + nl)


def dearmor(text):
    lines = text.split(b"\n")[1:-2]
    return base64.b64decode(b"".join(lines))


def split_header(binary):
    end = binary.index(b"\n--- ") + 1
    end = binary.index(b"\n", end) + 1
    return binary[:end], binary[end:]


def armored_mutants(text, rng):
    out = []
    lines = text.split(b"\n")
    for _ in range(6):
        p = rng.randrange(len(text))
        out.append(text[:p] + bytes([rng.choice(ALPHABET)]) + text[p + 1:])
        out.append(text[:p] + text[p + 1:])
        out.append(text[:p] + bytes([rng.choice(ALPHABET + b"=\r\n -")]) + text[p:])
        out.append(text[:p])
    out.append(text.replace(b"\n", b"\r\n"))
    crlf_one = list(lines)
    crlf_one[1] = crlf_one[1] + b"\r"
    out.append(b"\n".join(crlf_one))
    out.append(text + b"  \n\t\n")
    out.append(text + b"garbage")
    out.append(text[:-1])
    out.append(text + b"\n\n")
    out.append(b"\n".join(lines[:-2]) + b"\n")
    out.append(b"\n".join(lines[:2] + [b""] + lines[2:]))
    out.append(b" " + text)
    out.append(text.replace(b"-----BEGIN AGE ENCRYPTED FILE-----\n",
                            b"-----BEGIN AGE ENCRYPTED FILE-----\r\r"))
    out.append(text.replace(b"-----END AGE ENCRYPTED FILE-----\n",
                            b"-----END AGE ENCRYPTED FILE-----"))
    if len(lines) > 4:
        swapped = list(lines)
        swapped[1], swapped[2] = swapped[2], swapped[1]
        out.append(b"\n".join(swapped))
        rewrapped = list(lines)
        rewrapped[1] = rewrapped[1][:60]
        rewrapped[2] = lines[1][60:] + rewrapped[2]
        out.append(b"\n".join(rewrapped))
    return out


def binary_mutants(binary, rng):
    header, payload = split_header(binary)
    hl = header.split(b"\n")
    # hl: magic, stanza line, body line, mac line, ''
    stanza = hl[1].split(b" ")
    out = [binary]
    def with_header(lines, rest=payload):
        return b"\n".join(lines) + rest
    for log_n in [b"0", b"01", b"1", b"9", b"20", b"255", b"256", b"x", b""]:
        out.append(with_header([hl[0], b" ".join(stanza[:3] + [log_n])] + hl[2:]))
    out.append(with_header([hl[0], b" ".join(stanza[:3])] + hl[2:]))
    out.append(with_header([hl[0], b" ".join(stanza + [b"extra"])] + hl[2:]))
    out.append(with_header([hl[0], b" ".join(stanza[:2] + [stanza[2] + b"=", stanza[3]])] + hl[2:]))
    out.append(with_header([hl[0], b" ".join(stanza[:2] + [stanza[2][:-1] + b"B", stanza[3]])] + hl[2:]))
    out.append(with_header([hl[0], b" ".join(stanza[:2] + [stanza[2][:-2], stanza[3]])] + hl[2:]))
    out.append(with_header([hl[0], hl[1].replace(b" ", b"  ", 1)] + hl[2:]))
    out.append(with_header([hl[0], hl[1].replace(b"scrypt", b"X25519")] + hl[2:]))
    out.append(with_header([hl[0], hl[1] + b" "] + hl[2:]))
    out.append(with_header([b"age-encryption.org/v2"] + hl[1:]))
    out.append(with_header([b"age-encryption.org/"] + hl[1:]))
    out.append(with_header([b"age-encryption.org"] + hl[1:]))
    out.append(with_header(hl[:3] + [b"-> other-grease a b", b""] + hl[3:]))
    out.append(with_header(hl[:1] + [b"-> other-grease a b", b""] + hl[1:]))
    out.append(with_header(hl[:1] + [b"-> scrypt " + stanza[2] + b" 4", hl[2]] + hl[1:]))
    out.append(with_header(hl[:1] + [b"-> grease", b"AAAA"] + hl[1:]))
    out.append(with_header(hl[:1] + [b"-> grease"] + hl[1:]))
    out.append(with_header(hl[:2] + [hl[2] + b"A"] + hl[3:]))
    out.append(with_header(hl[:2] + [hl[2][:-1]] + hl[3:]))
    out.append(with_header(hl[:2] + [hl[2][:-4]] + hl[3:]))
    out.append(with_header(hl[:2] + [hl[2] + b"="] + hl[3:]))
    out.append(with_header(hl[:2] + [hl[2], b""] + hl[3:]))
    out.append(with_header(hl[:3] + [hl[3][:-1] + b"B"] + hl[4:]))
    out.append(with_header(hl[:3] + [hl[3][:-1]] + hl[4:]))
    out.append(with_header(hl[:3] + [hl[3] + b"A"] + hl[4:]))
    out.append(with_header(hl[:3] + [hl[3].replace(b"--- ", b"---")] + hl[4:]))
    out.append(with_header(hl[:3] + hl[4:]))
    out.append(header)
    out.append(header + payload[:15])
    out.append(header + payload[:16])
    out.append(header + payload[:17])
    out.append(header + payload[:-1])
    out.append(binary + b"\x00")
    out.append(binary + payload[16:])
    for _ in range(4):
        p = rng.randrange(len(binary))
        out.append(binary[:p] + bytes([binary[p] ^ (1 << rng.randrange(8))]) + binary[p + 1:])
    return out


def mutate(path, seed):
    rng = random.Random(seed)
    for line in open(path):
        line = line.strip()
        if not line:
            continue
        name, max_log_n, pp, hexfile = line.split(" ")
        text = bytes.fromhex(hexfile[1:])
        pp = pp[1:]
        cases = [text] + armored_mutants(text, rng)
        binary = dearmor(text)
        for b in binary_mutants(binary, rng):
            cases.append(b)
            cases.append(armor(b))
        cases.append(armor(binary, crlf=True))
        for c in cases:
            print("dec", max_log_n, "x" + c.hex(), "x" + pp)
        print("dec", max_log_n, "x" + text.hex(), "x" + (bytes.fromhex(pp) + b"!").hex())
        print("dec", 1, "x" + text.hex(), "x" + pp)


if __name__ == "__main__":
    if sys.argv[1] == "encrypt":
        encrypt(int(sys.argv[2]), int(sys.argv[3]))
    else:
        mutate(sys.argv[2], int(sys.argv[3]))
