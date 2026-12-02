//# sourceMappingURL=mod.mjs.map
function add_3_to_result(i, f) {
  return f(i) + 3;
}

export function go(x) {
  return add_3_to_result(1, (a) => { return a + 2; });
}
