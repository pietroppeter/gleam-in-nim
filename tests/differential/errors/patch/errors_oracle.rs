//! Added to a copy of the pinned checkout as `compiler-core/src/type_/errors_oracle.rs`
//! (see build.sh): upstream's type checker test helpers (`type_/tests.rs`, which
//! is compiled only for its tests), run on one case, returning the error and
//! warning values with what upstream prints for them.

use super::*;
use crate::{
    analyse::TargetSupport,
    build::{Origin, Outcome, Target},
    config::PackageConfig,
    error::{Error, FailedModule},
    type_::{build_prelude, expression::FunctionDefinition},
    uid::UniqueIdGenerator,
    warning::{TypeWarningEmitter, VectorWarningEmitterIO, WarningEmitter},
};
use camino::Utf8PathBuf;
use ecow::EcoString;
use std::rc::Rc;
use vec1::Vec1;

/// What one case gives.
#[derive(Default)]
pub struct Recorded {
    /// `{:#?}` of the type errors, if there are any.
    pub errors: Option<String>,
    /// The names the errors are printed with (`Names::oracle_dump`).
    pub names: Option<String>,
    /// `Error::Type { .. }.pretty_string()`, as the tests print it.
    pub pretty: Option<String>,
    /// For each warning: `{:#?}` of it, and `Warning::to_pretty_string`.
    pub warnings: Vec<(String, String)>,
    /// A dependency or the module did not parse, or a dependency did not type check.
    pub failure: Option<String>,
}

fn failed(errors: Vec1<super::Error>, names: printer::Names, src: &str) -> Error {
    Error::Type {
        skipped_modules: vec![],
        failed_modules: std::collections::HashMap::from([(
            EcoString::from("one/two"),
            FailedModule {
                names: Box::new(names),
                src: src.into(),
                path: Utf8PathBuf::from("/src/one/two.gleam"),
                errors,
            },
        )]),
    }
}

/// `compile_module_with_opts` of type_/tests.rs, then what `module_error`,
/// `internal_module_error` and `get_printed_warnings` make of it.
///
/// Upstream's helper analyses every module as `Origin::Src`; here a module can
/// say otherwise (`origin`, and the fourth field of a dependency), to reach
/// the errors of a module importing from the wrong directory.
pub fn module(
    module_name: &str,
    origin: Origin,
    src: &str,
    deps: &[(String, String, String, Origin)],
    target: Target,
    gleam_version: Option<(u32, u32, u32)>,
) -> Recorded {
    let mut recorded = Recorded::default();
    let ids = UniqueIdGenerator::new();
    let mut modules = imbl::HashMap::new();
    let vector = Rc::new(VectorWarningEmitterIO::default());
    let emitter = WarningEmitter::new(vector.clone());
    let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
    let mut direct_dependencies = std::collections::HashMap::new();

    for (package, name, module_src, dep_origin) in deps {
        let Ok(parsed) =
            crate::parse::parse_module(Utf8PathBuf::from("test/path"), module_src, &emitter)
        else {
            recorded.failure = Some(format!("syntax error in {name}"));
            return recorded;
        };
        let mut ast = parsed.module;
        ast.name = name.as_str().into();
        let mut config = PackageConfig::default();
        config.name = package.as_str().into();
        let Ok(module) = crate::analyse::ModuleAnalyzerConstructor::<()> {
            target,
            ids: &ids,
            origin: *dep_origin,
            importable_modules: &modules,
            warnings: &TypeWarningEmitter::null(),
            direct_dependencies: &std::collections::HashMap::new(),
            dev_dependencies: &std::collections::HashSet::new(),
            target_support: TargetSupport::NotEnforced,
            package_config: &config,
        }
        .infer_module(ast, LineNumbers::new(module_src), "".into())
        .into_result() else {
            recorded.failure = Some(format!("type error in {name}"));
            return recorded;
        };
        let _ = modules.insert(name.as_str().into(), module.type_info);
        if package != "non-dependency-package" {
            let _ = direct_dependencies.insert(package.as_str().into(), ());
        }
    }
    // The dependencies' warnings are not the module's.
    let _ = vector.take();

    let Ok(parsed) = crate::parse::parse_module(Utf8PathBuf::from("test/path"), src, &emitter)
    else {
        recorded.failure = Some("syntax error".into());
        return recorded;
    };
    let mut ast = parsed.module;
    ast.name = module_name.into();
    let mut config = PackageConfig::default();
    config.name = "thepackage".into();
    // `assert_warnings_with_gleam_version!`: the range `>= version`.
    config.gleam_version = gleam_version.map(|(major, minor, patch)| {
        crate::config::GleamVersion::from_pubgrub(pubgrub::Range::higher_than(
            hexpm::version::Version::new(major, minor, patch),
        ))
    });
    let warnings = TypeWarningEmitter::new("/src/warning/wrn.gleam".into(), src.into(), emitter);
    let outcome = crate::analyse::ModuleAnalyzerConstructor::<()> {
        target,
        ids: &ids,
        origin,
        importable_modules: &modules,
        warnings: &warnings,
        direct_dependencies: &direct_dependencies,
        dev_dependencies: &std::collections::HashSet::from_iter(["dev_dependency".into()]),
        target_support: TargetSupport::Enforced,
        package_config: &config,
    }
    .infer_module(ast, LineNumbers::new(src), "".into());

    let errors = match outcome {
        Outcome::Ok(_) => None,
        Outcome::PartialFailure(ast, errors) => Some((errors, ast.names)),
        Outcome::TotalFailure(errors) => Some((errors, printer::Names::new())),
    };
    if let Some((errors, names)) = errors {
        recorded.errors = Some(format!("{:#?}", errors.as_vec()));
        recorded.names = Some(names.oracle_dump());
        recorded.pretty = Some(failed(errors, names, src).pretty_string());
    }
    recorded.warnings = vector
        .take()
        .into_iter()
        .map(|warning| (format!("{warning:#?}"), warning.to_pretty_string()))
        .collect();
    recorded
}

/// `compile_statement_sequence` of type_/tests.rs, then what `assert_error!`
/// makes of it.
pub fn statements(src: &str) -> Recorded {
    let mut recorded = Recorded::default();
    let Ok(ast) = crate::parse::parse_statement_sequence(src) else {
        recorded.failure = Some("syntax error".into());
        return recorded;
    };
    let mut modules = imbl::HashMap::new();
    let ids = UniqueIdGenerator::new();
    let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
    let mut problems = Problems::new();
    let dev_dependencies = std::collections::HashSet::new();
    let mut environment = EnvironmentArguments {
        ids,
        current_package: "thepackage".into(),
        gleam_version: None,
        current_module: "themodule".into(),
        target: Target::Erlang,
        importable_modules: &modules,
        target_support: TargetSupport::Enforced,
        current_origin: Origin::Src,
        dev_dependencies: &dev_dependencies,
    }
    .build();
    let _ = ExprTyper::new(
        &mut environment,
        FunctionDefinition {
            has_body: true,
            has_erlang_external: false,
            has_javascript_external: false,
        },
        &mut problems,
    )
    .infer_statements(ast);
    if let Ok(errors) = Vec1::try_from_vec(problems.take_errors()) {
        recorded.errors = Some(format!("{:#?}", errors.as_vec()));
        recorded.names = Some(environment.names.oracle_dump());
        recorded.pretty = Some(failed(errors, environment.names, src).pretty_string());
    }
    recorded
}

/// The warnings of the build, which no test of the type checker gives:
/// `EmptyModule` and `InvalidSource`, made directly.
pub fn build_warnings(name: &str) -> Recorded {
    let path = Utf8PathBuf::from(format!("/src/{name}.gleam"));
    let warnings = [
        crate::warning::Warning::EmptyModule {
            path: path.clone(),
            name: name.into(),
        },
        crate::warning::Warning::InvalidSource { path },
    ];
    Recorded {
        warnings: warnings
            .iter()
            .map(|warning| (format!("{warning:#?}"), warning.to_pretty_string()))
            .collect(),
        ..Recorded::default()
    }
}
