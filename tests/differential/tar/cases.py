# Makes the cases of the differential test of unpacking (run.sh), into
# WORK/xdg/gleam/hex/hexpm/packages (Gleam's global package cache), and
# prints `CHECKSUM<TAB>KIND<TAB>NAME` lines:
#
# - real: every tarball fetch.sh downloaded, as it is;
# - broken: a real tarball with bytes changed or cut, in the outer tar, in the
#   gzip file inside, or in the tar inside the gzip file (with its header
#   checksum fixed or not), seed SEED;
# - crafted: packages written here, whose inner tar holds what Hex packages
#   rarely hold: `..` and absolute paths, links (some pointing outside),
#   long names (GNU and pax), modes, mtime 0, duplicates, odd entry types,
#   old-style headers.
#
#   python3 cases.py SEED WORK CACHE_DIR
import gzip, hashlib, io, os, random, sys, tarfile

seed, work, cache = int(sys.argv[1]), sys.argv[2], sys.argv[3]
r = random.Random(seed)
packages = os.path.join(work, "xdg", "gleam", "hex", "hexpm", "packages")
os.makedirs(packages, exist_ok=True)
out = []

def store(kind, name, data):
    checksum = hashlib.sha256(data).hexdigest().upper()
    with open(os.path.join(packages, checksum + ".tar"), "wb") as f:
        f.write(data)
    out.append((checksum, kind, name))
    return len(out)  # the case's number: run.sh unpacks it into WORK/p/<number>

def outer(contents, extra_first=None, name="contents.tar.gz"):
    # A Hex tarball: VERSION, metadata.config, contents.tar.gz, CHECKSUM.
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w", format=tarfile.USTAR_FORMAT) as t:
        for n, d in (extra_first or []) + [("VERSION", b"3"), ("metadata.config", b"{}\n"), (name, contents), ("CHECKSUM", b"00")]:
            i = tarfile.TarInfo(n); i.size = len(d); i.mtime = 0
            t.addfile(i, io.BytesIO(d))
    return b.getvalue()

def gz(data):
    return gzip.compress(data, mtime=0)

def members(data):
    # (name, offset of data, size) of a tar file's members
    t = tarfile.open(fileobj=io.BytesIO(data))
    return [(m.name, m.offset_data, m.size) for m in t.getmembers()]

real = sorted(os.listdir(cache))
for f in real:
    store("real", f[:-4], open(os.path.join(cache, f), "rb").read())

# -- broken ------------------------------------------------------------------------
def flip(data, lo, hi, n=1):
    data = bytearray(data)
    for _ in range(n):
        if hi <= lo: break
        i = r.randrange(lo, hi)
        data[i] = r.choice([data[i] ^ (1 << r.randrange(8)), r.randrange(256), 0])
    return bytes(data)

for k in range(int(os.environ.get("BROKEN", "600"))):
    f = r.choice(real)
    data = open(os.path.join(cache, f), "rb").read()
    try:
        m = {n: (o, s) for n, o, s in members(data)}
    except Exception:
        continue
    if "contents.tar.gz" not in m: continue
    o, s = m["contents.tar.gz"]
    contents = data[o:o + s]
    kind = r.choice(["outer-bytes", "outer-cut", "gzip-bytes", "gzip-cut", "gzip-trailer",
                     "inner-bytes", "inner-header", "inner-header-fixed", "inner-cut"])
    if kind == "outer-bytes":
        data = flip(data, 0, len(data), r.randint(1, 3))
    elif kind == "outer-cut":
        data = data[:r.randrange(len(data))]
    elif kind == "gzip-bytes":
        data = flip(data, o, o + s, r.randint(1, 2))
    elif kind == "gzip-cut":
        data = outer(contents[:r.randrange(len(contents))])
    elif kind == "gzip-trailer":
        data = outer(flip(contents, len(contents) - 8, len(contents)))
    else:
        try:
            inner = gzip.decompress(contents)
        except Exception:
            continue
        if kind == "inner-bytes":
            inner = flip(inner, 0, len(inner), r.randint(1, 4))
        elif kind == "inner-cut":
            inner = inner[:r.randrange(len(inner))]
        else:
            headers = [o2 - 512 for _, o2, _ in members(inner)] or [0]
            h = r.choice(headers)
            # a field of the header: name, mode, uid, gid, size, mtime, typeflag, linkname, magic, prefix
            field = r.choice([(0, 100), (100, 108), (108, 116), (124, 136), (136, 148), (156, 157),
                              (157, 257), (257, 265), (345, 500)])
            block = bytearray(inner[h:h + 512])
            for _ in range(r.randint(1, 3)):
                i = r.randrange(*field)
                block[i] = r.choice([0, 0x20, ord("/"), ord("."), ord("7"), ord("x"), 0x80, r.randrange(256)])
            if kind == "inner-header-fixed":
                block[148:156] = b" " * 8
                block[148:156] = b"%06o\0 " % sum(block)
            inner = inner[:h] + bytes(block) + inner[h + 512:]
        data = outer(gz(inner))
    store("broken:" + kind, f[:-4], data)

# -- crafted -----------------------------------------------------------------------
def info(name, type=tarfile.REGTYPE, data=b"", mode=0o644, mtime=1700000000, link=""):
    i = tarfile.TarInfo(name); i.type = type; i.size = len(data) if type in (tarfile.REGTYPE, tarfile.AREGTYPE) else 0
    i.mode = mode; i.mtime = mtime; i.linkname = link
    return i, data

def inner_tar(entries, format=tarfile.GNU_FORMAT):
    b = io.BytesIO()
    with tarfile.open(fileobj=b, mode="w", format=format) as t:
        for i, d in entries:
            t.addfile(i, io.BytesIO(d) if i.size else None)
    return b.getvalue()

src = lambda n, text=b"pub fn main() { Nil }\n", **kw: info(n, data=text, **kw)
crafted = {
    "plain": [info("src", tarfile.DIRTYPE, mode=0o755), src("src/a.gleam"), src("gleam.toml", b"name = \"a\"\n")],
    "dot-dot": [src("../escape.gleam"), src("src/../../x.gleam"), src("src/ok.gleam")],
    "absolute": [src("/src/abs.gleam"), src("//src//double.gleam"), src("./src/./dot.gleam")],
    "symlink-out": [info("src", tarfile.DIRTYPE), info("src/link", tarfile.SYMTYPE, link="../../.."), src("src/link/pwned.gleam")],
    "symlink-in": [src("src/a.gleam"), info("src/b.gleam", tarfile.SYMTYPE, link="a.gleam"), info("src/c.gleam", tarfile.SYMTYPE, link="/etc/hostname")],
    "hardlink": [src("src/a.gleam"), info("src/b.gleam", tarfile.LNKTYPE, link="src/a.gleam")],
    "hardlink-out": [info("src/b.gleam", tarfile.LNKTYPE, link="../../../../etc/hostname")],
    "hardlink-missing": [info("src/b.gleam", tarfile.LNKTYPE, link="src/nothere.gleam")],
    "modes": [info("bin", tarfile.DIRTYPE, mode=0o555), src("bin/run", mode=0o4755), src("ro.gleam", mode=0o400), src("all.gleam", mode=0o777)],
    "ro-dir-before-file": [info("src", tarfile.DIRTYPE, mode=0o500), src("src/a.gleam")],
    "mtime-zero": [src("src/zero.gleam", mtime=0), src("src/old.gleam", mtime=1)],
    "duplicate": [src("src/a.gleam", b"first\n"), src("src/a.gleam", b"second, longer\n")],
    "dir-then-file": [info("src/x", tarfile.DIRTYPE), src("src/x")],
    "file-then-dir": [src("src/x"), info("src/x", tarfile.DIRTYPE)],
    "long-gnu": [src("src/" + "very_long_module_name_" * 8 + ".gleam"), info("src/l", tarfile.SYMTYPE, link="x" * 150)],
    "odd-types": [info("src/fifo", tarfile.FIFOTYPE), info("src/chr", tarfile.CHRTYPE), info("src/weird", b"Z", data=b""), src("src/a.gleam")],
    "empty-name": [src("."), src("./"), src("src/a.gleam")],
    "only-dirs": [info("a/b/c", tarfile.DIRTYPE, mode=0o700), info("a", tarfile.DIRTYPE, mode=0o750), info("a/b", tarfile.DIRTYPE, mode=0o711)],
    "empty": [],
}
indices = {}
for name, entries in crafted.items():
    indices[name] = store("crafted:" + name, name, outer(gz(inner_tar(entries))))
store("crafted:long-pax", "long-pax", outer(gz(inner_tar([src("src/" + "ü" * 120 + ".gleam"), src("src/p.gleam")], tarfile.PAX_FORMAT))))
store("crafted:ustar-prefix", "ustar-prefix", outer(gz(inner_tar([src("d" * 90 + "/" + "e" * 60 + "/f.gleam")], tarfile.USTAR_FORMAT))))
v7 = bytearray(inner_tar([info("olddir/", tarfile.REGTYPE, mode=0o755), src("olddir/a.gleam")], tarfile.USTAR_FORMAT))
for h in (0, 1024):  # make both headers v7: no magic, fixed checksum
    v7[h + 257:h + 265] = b"\0" * 8
    v7[h + 148:h + 156] = b" " * 8
    v7[h + 148:h + 156] = b"%06o\0 " % sum(v7[h:h + 512])
store("crafted:v7-trailing-slash", "v7", outer(gz(bytes(v7))))
store("crafted:no-contents", "nocontents", outer(gz(b""), name="other.tar.gz"))
store("crafted:dot-contents", "dotcontents", outer(gz(inner_tar([src("src/a.gleam")])), name="./contents.tar.gz"))
store("crafted:not-gzip", "notgzip", outer(inner_tar([src("src/a.gleam")])))
store("crafted:empty-outer", "emptyouter", b"")
# A hard link to a file that exists outside the package: the file "plain" wrote, in its own
# project (WORK/p/<number>), reached from build/packages/<name> by going up four times.
plain = f"../../../../{indices['plain']}/build/packages/plain/src/a.gleam"
store("crafted:hardlink-out-exists", "hardlinkout", outer(gz(inner_tar([info("b.gleam", tarfile.LNKTYPE, link=plain)]))))
# A read-only directory, and an empty one inside it: made in the wrong order, the inner one
# cannot be created (run.sh unpacks as an unprivileged user, so that modes are enforced).
store("crafted:ro-dir-empty-child", "roempty", outer(gz(inner_tar([
    info("ro", tarfile.DIRTYPE, mode=0o555), info("ro/empty", tarfile.DIRTYPE, mode=0o755)]))))
# A GNU long name that fails (a file where a directory is): the error names the path.
long = "c/" + "n" * 120
store("crafted:long-gnu-clash", "longclash", outer(gz(inner_tar([src(long + "/f.gleam"), src(long)]))))
# Numbers too big for octal: GNU tar writes them in base 256.
store("crafted:base256-mtime", "base256", outer(gz(inner_tar([src("src/future.gleam", mtime=9_000_000_000)]))))
store("crafted:contents-trailing-slash", "slash", outer(gz(inner_tar([src("src/a.gleam")])), name="contents.tar.gz/"))
# An inner tar without its end blocks: the tar reader reads to the end of the gzip data, where
# the gzip reader checks the CRC-32.
def no_end(data):
    last = members(data)[-1]
    return data[:last[1] + (last[2] + 511) // 512 * 512]
plain_tar = no_end(inner_tar([src("src/a.gleam"), src("src/b.gleam")]))
store("crafted:no-end", "noend", outer(gz(plain_tar)))
bad = bytearray(gz(plain_tar)); bad[-5] ^= 0xff
store("crafted:no-end-bad-crc", "noendcrc", outer(bytes(bad)))
store("crafted:zeros-outer", "zeros", b"\0" * 1024)

for checksum, kind, name in out:
    print(f"{checksum}\t{kind}\t{name}")
