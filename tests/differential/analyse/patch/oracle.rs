//! Added by tests/differential/analyse/build.sh to a copy of the pinned
//! checkout (never to the checkout itself): upstream's own test helper
//! `compile_statement_sequence` (type_/tests.rs), made public, so the oracle
//! can type a sequence of statements exactly as the `assert_infer!` and
//! `assert_error!` tests do. The body is the helper's, unchanged.

use super::*;
use crate::{
    analyse::TargetSupport,
    ast::TypedStatement,
    build::{Origin, Target},
    type_::{
        environment::EnvironmentArguments,
        error::Problems,
        expression::{ExprTyper, FunctionDefinition},
        prelude::{build_prelude, PRELUDE_MODULE_NAME},
    },
    uid::UniqueIdGenerator,
};
use std::collections::HashSet;
use vec1::Vec1;

pub fn compile_statement_sequence(
    src: &str,
) -> Result<Vec1<TypedStatement>, (Vec1<crate::type_::Error>, Names)> {
    let ast = crate::parse::parse_statement_sequence(src).expect("syntax error");
    let mut modules = imbl::HashMap::new();
    let ids = UniqueIdGenerator::new();
    let _ = modules.insert(PRELUDE_MODULE_NAME.into(), build_prelude(&ids));
    let mut problems = Problems::new();
    let dev_dependencies = HashSet::new();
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
    let res = ExprTyper::new(
        &mut environment,
        FunctionDefinition {
            has_body: true,
            has_erlang_external: false,
            has_javascript_external: false,
        },
        &mut problems,
    )
    .infer_statements(ast);
    match Vec1::try_from_vec(problems.take_errors()) {
        Err(_) => Ok(res),
        Ok(errors) => Err((errors, environment.names)),
    }
}
