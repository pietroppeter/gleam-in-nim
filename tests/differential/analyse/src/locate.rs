//! The `locate` section of the oracle: what `find_node` and `find_statement`
//! answer at every byte of a module, in one line each, with runs of bytes that
//! get the same answer collapsed into one line `START-END answer`.
//!
//! An answer names the variant of `Located`, its span, the few fields that set
//! it apart (a label, a module name, the position of an expression), and the
//! definition location the language server would jump to. tools/locatedump.nim
//! prints the same for the Nim port.

use gleam_core::ast::{TypedModule, TypedStatement};
use src_span::SrcSpan;
use gleam_core::build::{ExpressionPosition, Located};
use gleam_core::type_::ModuleInterface;

fn span(s: &SrcSpan) -> String {
    format!("{}..{}", s.start, s.end)
}

fn describe(located: &Located<'_>, modules: &imbl::HashMap<ecow::EcoString, ModuleInterface>) -> String {
    let body = match located {
        Located::Pattern(p) => format!("Pattern {}", span(&p.location())),
        Located::PatternSpread { spread_location, pattern } => {
            format!("PatternSpread {} {}", span(spread_location), span(&pattern.location()))
        }
        Located::StringPrefixPatternPrefixAlias { name_start_position, location, name } => {
            format!("StringPrefixPatternPrefixAlias {} {} {}", name_start_position, span(location), name)
        }
        Located::StringPrefixPatternSuffix { location, name } => {
            format!("StringPrefixPatternSuffix {} {}", span(location), name)
        }
        Located::Statement(s) => format!("Statement {}", span(&s.location())),
        Located::Expression { expression, position } => {
            let position = match position {
                ExpressionPosition::Expression => "Expression".to_string(),
                ExpressionPosition::ArgumentOrLabel { called_function, function_arguments } => format!(
                    "ArgumentOrLabel {} {}",
                    span(&called_function.location()),
                    function_arguments.len()
                ),
                ExpressionPosition::UpdatedRecord { unchanged_record_fields } => format!(
                    "UpdatedRecord [{}]",
                    unchanged_record_fields.iter().map(|(n, _)| n.as_str()).collect::<Vec<_>>().join(",")
                ),
            };
            format!("Expression {} {}", span(&expression.location()), position)
        }
        Located::VariantConstructorDefinition(r) => {
            format!("VariantConstructorDefinition {} {}", span(&r.location), r.name)
        }
        Located::FunctionBody(f) => format!("FunctionBody {}", span(&f.location)),
        Located::Arg(a) => format!("Arg {}", span(&a.location)),
        Located::Annotation { ast, .. } => format!("Annotation {}", span(&ast.location())),
        Located::TypeVariable { name, location } => format!("TypeVariable {} {}", span(location), name),
        Located::UnqualifiedImport(i) => format!(
            "UnqualifiedImport {} {} {} {} {:?} {} {}",
            span(i.location),
            i.module,
            i.name,
            i.name_position,
            i.as_name,
            i.is_type(),
            i.used_name_position()
        ),
        Located::Label { location, .. } => format!("Label {}", span(location)),
        Located::FunctionLabelDefinition { location, label, function_name, .. } => {
            format!("FunctionLabelDefinition {} {} {}", span(location), label, function_name)
        }
        Located::FunctionLabelUsage { location, label, function_module, function_name, .. } => format!(
            "FunctionLabelUsage {} {} {} {}",
            span(location),
            label,
            function_module,
            function_name
        ),
        Located::RecordLabelDefinition { location, label, type_name, .. } => {
            format!("RecordLabelDefinition {} {} {}", span(location), label, type_name)
        }
        Located::RecordLabelUsage { location, label, variant, .. } => {
            format!("RecordLabelUsage {} {} {}", span(location), label, variant)
        }
        Located::RecordAccessLabel { location, label, documentation, .. } => {
            format!("RecordAccessLabel {} {} {:?}", span(location), label, documentation)
        }
        Located::ModuleName { location, module_name, module_alias, layer } => {
            format!("ModuleName {} {} {} {:?}", span(location), module_name, module_alias, layer)
        }
        Located::Constant(c) => format!("Constant {}", span(&c.location())),
        Located::ClauseGuard(g) => format!("ClauseGuard {}", span(&g.location())),
        Located::ModuleFunction(f) => format!("ModuleFunction {}", span(&f.location)),
        Located::ModuleConstant(c) => format!("ModuleConstant {}", span(&c.location)),
        Located::ModuleImport(i) => format!("ModuleImport {}", span(&i.location)),
        Located::ModuleCustomType(t) => format!("ModuleCustomType {}", span(&t.location)),
        Located::ModuleTypeAlias(t) => format!("ModuleTypeAlias {}", span(&t.location)),
    };
    let definition = match located.definition_location(modules) {
        None => "-".to_string(),
        Some(d) => format!("{}@{}", d.module.as_deref().unwrap_or(""), span(&d.span)),
    };
    let type_definitions = match located.type_definition_locations(modules) {
        None => "-".to_string(),
        Some(ds) => ds
            .iter()
            .map(|d| format!("{}@{}", d.module.as_deref().unwrap_or(""), span(&d.span)))
            .collect::<Vec<_>>()
            .join(","),
    };
    format!("{body} => {definition} types {type_definitions}")
}

fn statement(s: Option<&TypedStatement>) -> String {
    match s {
        None => "-".to_string(),
        Some(s) => span(&s.location()),
    }
}

pub fn dump(
    module: &TypedModule,
    length: usize,
    modules: &imbl::HashMap<ecow::EcoString, ModuleInterface>,
    out: &mut impl std::io::Write,
) {
    let mut start = 0;
    let mut previous: Option<String> = None;
    for index in 0..=length {
        let node = match module.find_node(index as u32) {
            None => "None".to_string(),
            Some(located) => describe(&located, modules),
        };
        let line = format!("{node} | statement {}", statement(module.find_statement(index as u32)));
        if previous.as_ref() != Some(&line) {
            if let Some(p) = previous {
                writeln!(out, "{start}-{} {p}", index - 1).expect("write");
            }
            start = index;
            previous = Some(line);
        }
    }
    if let Some(p) = previous {
        writeln!(out, "{start}-{length} {p}").expect("write");
    }
}
