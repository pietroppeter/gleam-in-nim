"""Copies serde-reflection 0.5.2 from the cargo registry into $1 and cuts its
exploration of a list at a depth of 8 lists: `Type::Named`, the first variant
of `Type`, holds `Type`s, and the unpatched tracer recurses into it forever."""
import glob, shutil, sys

src = glob.glob(f"{sys.argv[2]}/registry/src/*/serde-reflection-0.5.2")[0]
dst = sys.argv[1]
shutil.rmtree(dst, ignore_errors=True)
shutil.copytree(src, dst)
path = f"{dst}/src/de.rs"
s = open(path).read()
old = """        if format.is_unknown() {
            // Simulate vector of size 1.
            let inner =
                SeqDeserializer::new(self.tracer, self.samples, std::iter::once(&mut format));
            visitor.visit_seq(inner)
        }"""
new = """        if format.is_unknown() && DEPTH.with(|d| d.get()) < 8 {
            // Simulate vector of size 1.
            DEPTH.with(|d| d.set(d.get() + 1));
            let inner =
                SeqDeserializer::new(self.tracer, self.samples, std::iter::once(&mut format));
            let result = visitor.visit_seq(inner);
            DEPTH.with(|d| d.set(d.get() - 1));
            result
        }"""
assert old in s
s = s.replace(old, new)
s += "\nthread_local! { static DEPTH: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }\n"
open(path, "w").write(s)
