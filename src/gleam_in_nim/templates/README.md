# Templates

Files copied unchanged from `compiler-core/templates/` of Gleam v1.19.2 (commit ed41eace),
read at compile time with `staticRead`:

- `prelude.mjs`, `prelude.d.mts`, `echo.mjs`, `gleam@@main.erl`, `gleam@@compile.erl`: the
  code generators and the build.
- `documentation_layout.html`, `documentation_module.html`, `documentation_page.html`: the
  askama templates of `gleam docs build`, interpreted by `docs/askama.nim`.
- `docs-css/`, `docs-js/`, `docs-fonts/`: the styles, scripts (highlight.js, lunr.js, the
  search) and fonts (Karla, Ubuntu Mono) that the documentation writes next to its pages. See
  `NOTICE` for their licences.
