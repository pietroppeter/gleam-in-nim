
impl Names {
    /// The names, one per line, sorted: added to a copy of the pinned checkout
    /// by the errors oracle (tests/differential/errors/build.sh).
    ///
    ///   type MODULE NAME ALIAS
    ///   module NAME ALIAS START END
    ///   variable ID NAME
    ///   value MODULE NAME ALIAS
    ///   reexport MODULE NAME ALIAS_MODULE ALIAS
    pub fn oracle_dump(&self) -> String {
        let mut lines = Vec::new();
        for ((module, name), alias) in self.local_types.iter() {
            lines.push(format!("type {module} {name} {alias}"));
        }
        for (name, (alias, location)) in &self.imported_modules {
            lines.push(format!("module {name} {alias} {} {}", location.start, location.end));
        }
        for (id, name) in &self.type_variables {
            lines.push(format!("variable {id} {name}"));
        }
        for ((module, name), alias) in self.local_value_constructors.iter() {
            lines.push(format!("value {module} {name} {alias}"));
        }
        for ((module, name), (alias_module, alias)) in &self.reexport_aliases {
            lines.push(format!("reexport {module} {name} {alias_module} {alias}"));
        }
        lines.sort();
        lines.join("\n")
    }
}
