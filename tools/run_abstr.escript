#!/usr/bin/env escript
%% Compile an `.abstr` file (the abstract forms `gleam build` writes, as an
%% Erlang term) and run its `main/0`: no Erlang source is parsed, so this runs
%% the port's output on an Erlang older than the one its source needs.
%%
%%   escript tools/run_abstr.escript FILE.abstr
main([File]) ->
    {ok, Bin} = file:read_file(File),
    Forms = binary_to_term(Bin),
    {ok, Module, Beam} = compile:forms(Forms, [report_errors]),
    {module, Module} = code:load_binary(Module, File, Beam),
    Module:main().
