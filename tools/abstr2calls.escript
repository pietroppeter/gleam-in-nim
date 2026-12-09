#!/usr/bin/env escript
%% Turn `.abstr` files (what `gleam compile-package` writes: the abstract forms
%% of a module in the Erlang term format) back into the builder calls that
%% write them, in the script format of tools/erldump.nim.
%%
%%   abstr2calls.escript SCRIPTS EXPECTED FILE.abstr...
%%
%% SCRIPTS gets one script per file, EXPECTED what `erldump binary` must print
%% for it: the bytes of the file, in hexadecimal. Replaying SCRIPTS with the
%% Nim binary builder and comparing with EXPECTED (tools/erlcheck.sh abstr)
%% says whether the port writes the files the reference compiler wrote.
%%
%% The forms hold line numbers, the builder takes byte offsets and a source to
%% find their lines in. So each script starts with a `source` made only of
%% line breaks: the offset N is on line N + 1.
%%
%% Where two calls write the same bytes (a string and a bit array with one
%% utf8 segment on one line; `-0.0` and the operator `-` on `0.0`; `_` as a
%% variable pattern and as a discard), the simpler call is chosen. A form the
%% builder cannot write stops the script with an error: there is no call for
%% it, so the reference compiler never writes it.
-mode(compile).

main([Scripts, Expected | Files]) ->
    {ok, S} = file:open(Scripts, [write, raw, binary, delayed_write]),
    {ok, E} = file:open(Expected, [write, raw, binary, delayed_write]),
    Calls = lists:sum([convert(S, E, File) || File <- Files]),
    ok = file:close(S),
    ok = file:close(E),
    io:format("~p files, ~p calls~n", [length(Files), Calls]).

convert(S, E, File) ->
    {ok, Bin} = file:read_file(File),
    Forms = binary_to_term(Bin),
    put(max_line, 0),
    put(calls, 0),
    Lines = [form(F) || F <- Forms],
    Name = filename:basename(File),
    Source = lists:duplicate(get(max_line), "\\x0A"),
    ok = file:write(S, ["== ", Name, "\nsource\t", Source, "\n", Lines]),
    ok = file:write(E, ["== ", Name, "\n| ", hex(Bin), "\n"]),
    get(calls).

hex(Bin) -> [io_lib:format("~2.16.0b", [B]) || <<B>> <= Bin].

%% One call: its name and its fields, tab separated, escaped.
call(Fields) ->
    put(calls, get(calls) + 1),
    [lists:join("\t", [escape(F) || F <- Fields]), "\n"].

escape(A) when is_atom(A) -> escape(atom_to_binary(A, utf8));
escape(I) when is_integer(I) -> integer_to_list(I);
escape(L) when is_list(L) -> escape(unicode:characters_to_binary(L));
escape(B) when is_binary(B) ->
    [if C >= 16#20, C < 16#7f, C =/= $\\ -> C;
        true -> io_lib:format("\\x~2.16.0B", [C])
     end || <<C>> <= B].

%% The location of a line: the offset L - 1 of the `source` of line breaks.
loc(L) when is_integer(L), L > 0 ->
    case L > get(max_line) of true -> put(max_line, L); false -> ok end,
    [integer_to_list(L - 1), ":", integer_to_list(L - 1)].

%% The content of a string literal that decodes to these characters.
literal(Chars) ->
    [if C =:= $\\ -> "\\\\";
        C >= 16#20, C < 16#7f -> C;
        true -> ["\\u{", integer_to_list(C, 16), "}"]
     end || C <- Chars].

float_bits(F) -> <<Bits:64>> = <<F/float>>, io_lib:format("~16.16.0B", [Bits]).

%% --- top level forms

form({attribute, 0, module, M}) -> call([module_declaration, M]);
form({attribute, 0, export, L}) -> call([export_attribute | pairs(L)]);
form({attribute, 0, export_type, L}) -> call([export_type_attribute | pairs(L)]);
form({attribute, 0, doc, C}) -> call([doc_attribute | doc(C)]);
form({attribute, 0, moduledoc, C}) -> call([moduledoc_attribute | doc(C)]);
form({attribute, 0, compile, L}) -> call([compile_attribute | L]);
form({attribute, 0, file, {File, 0}}) -> call([module_file_attribute, literal(File)]);
form({attribute, 0, record, {Name, Fields}}) ->
    [call([start_record_attribute, Name]),
     [[call([record_field]), expr(A), type(T)]
      || {typed_record_field, {record_field, 0, A}, T} <- must_all(Fields, typed_record_field)],
     call([end_record_attribute])];
form({attribute, 0, spec, {{Name, Arity}, [T]}}) ->
    [call([start_function_spec, Name, Arity]), type(T), call([end_function_spec])];
form({attribute, 0, Kind, {Name, T, Vars}}) when Kind =:= type; Kind =:= opaque ->
    Opaque = case Kind of opaque -> 1; type -> 0 end,
    [call([start_type_spec, Opaque, Name | [V || {var, 0, V} <- must_all(Vars, var)]]),
     type(T), call([end_type_spec])];
form({function, L, Name, Arity, [{clause, L, Args, [], Body}]}) ->
    [call([start_function, loc(L), Name, Arity | arguments(Args)]),
     [expr(S) || S <- Body], call([end_function])].

must_all(List, Tag) ->
    true = lists:all(fun(X) -> element(1, X) =:= Tag end, List),
    List.

pairs(L) -> lists:append([[N, A] || {N, A} <- L]).
doc(false) -> [false];
doc(B) when is_binary(B) -> [string, B].
arguments(Args) -> lists:append([[loc(L), N] || {var, L, N} <- must_all(Args, var)]).

%% --- types

type({type, 0, 'fun', [{type, 0, product, Args}, Ret]}) ->
    [call([start_function_type]), [type(A) || A <- Args],
     call([end_function_type_arguments]), type(Ret), call([end_function_type])];
type({type, 0, tuple, Items}) ->
    [call([start_tuple_type]), [type(I) || I <- Items], call([end_tuple_type])];
type({type, 0, union, Variants}) ->
    [call([start_union_type]), [type(V) || V <- Variants], call([end_union_type])];
type({type, 0, N, Args}) when N =:= any; N =:= integer; N =:= binary; N =:= boolean;
                              N =:= float; N =:= bitstring; N =:= list ->
    [call([start_built_in_named_type, N]), [type(A) || A <- Args], call([end_named_type])];
type({user_type, 0, N, Args}) ->
    [call([start_custom_named_type, N]), [type(A) || A <- Args], call([end_named_type])];
type({remote_type, 0, [{atom, 0, M}, {atom, 0, N}, Args]}) ->
    [call([start_remote_named_type, M, N]), [type(A) || A <- Args],
     call([end_remote_named_type])];
type({var, 0, N}) -> call([type_variable, N]);
type({atom, 0, N}) -> call([literal_atom_type, N]).

%% --- expressions

expr({var, L, N}) -> call([variable, loc(L), N]);
expr({integer, L, V}) -> call([int_expression, loc(L), V]);
expr({float, L, V}) when V =/= 0.0 -> call([float_expression, loc(L), float_bits(V)]);
expr({op, L, '+', {float, L, 0.0}}) -> call([float_expression, loc(L), float_bits(0.0)]);
expr({op, L, '-', {float, L, 0.0}}) -> call([float_expression, loc(L), float_bits(-0.0)]);
expr({atom, L, N}) -> call([atom_expression, loc(L), N]);
expr({nil, L}) -> call([empty_list, loc(L)]);
expr({cons, L, H, T}) -> [call([cons_list, loc(L)]), expr(H), expr(T)];
expr({tuple, L, Items}) ->
    [call([start_tuple, loc(L)]), [expr(I) || I <- Items], call([end_tuple])];
expr({map, L, Entries}) ->
    [call([start_map, loc(L)]),
     [[call([map_field, loc(FL)]), expr(K), expr(V)]
      || {map_field_assoc, FL, K, V} <- must_all(Entries, map_field_assoc)],
     call([end_map])];
expr({bin, L, [{bin_element, L, {string, L, Chars}, default, [utf8]}]}) ->
    call([string, loc(L), literal(Chars)]);
expr({string, L, Chars}) ->
    %% only as the value of a segment: there a string is written as a charlist
    call([string, loc(L), literal(Chars)]);
expr({bin, L, Segments}) ->
    [call([start_bit_array, loc(L)]),
     [segment(S, fun segment_expr/1) || S <- Segments],
     call([end_bit_array])];
expr({block, L, Statements}) ->
    [call([start_block, loc(L)]), [expr(S) || S <- Statements], call([end_block])];
expr({call, L, {remote, L, {atom, 0, M}, {atom, 0, F}}, Args}) ->
    [call([start_remote_call, loc(L), M, F]), [expr(A) || A <- Args], call([end_call])];
expr({call, L, F, Args}) ->
    [call([start_call, loc(L)]), expr(F), call([end_called_expression]),
     [expr(A) || A <- Args], call([end_call])];
expr({'fun', L, {clauses, [{clause, L, Args, [], Body}]}}) ->
    [call([start_anonymous_function, loc(L) | arguments(Args)]),
     [expr(S) || S <- Body], call([end_function])];
expr({'fun', L, {function, {atom, 0, M}, {atom, 0, N}, {integer, 0, A}}}) ->
    call([function_reference, loc(L), M, N, A]);
expr({'fun', L, {function, N, A}}) ->
    call([function_reference, loc(L), "-", N, A]);
expr({'case', L, Subject, Clauses}) ->
    [call([start_case, loc(L)]), expr(Subject), call([end_case_subject]),
     [clause(C) || C <- Clauses], call([end_case])];
expr({op, L, Op, E}) -> [call([unary_operator, loc(L), Op]), expr(E)];
expr({op, L, Op, A, B}) -> [call([binary_operator, loc(L), Op]), expr(A), expr(B)];
expr({match, L, P, E}) -> [call([match_operator, loc(L)]), pattern(P), expr(E)].

clause({clause, L, [P], Guards, Body}) ->
    [call([start_case_clause, loc(L)]), pattern(P), call([end_clause_pattern]),
     case Guards of
         [] -> [];
         [[G]] -> [call([start_clause_guard]), expr(G), call([end_clause_guard])]
     end,
     call([end_clause_guards]), [expr(S) || S <- Body], call([end_clause_body])].

%% A bit array inside a segment stays a bit array, even when it holds one UTF-8 string
%% (`<<<<"abc"/utf8>>/bits>>`): there the `string` call would write a charlist.
segment_expr({bin, L, Segments}) ->
    [call([start_bit_array, loc(L)]),
     [segment(S, fun segment_expr/1) || S <- Segments],
     call([end_bit_array])];
segment_expr(E) -> expr(E).

segment({bin_element, L, Value, Size, Specifiers}, Value_) ->
    [call([bit_array_segment, loc(L)]), Value_(Value),
     case Size of
         default -> call([bit_array_segment_default_size]);
         _ -> expr(Size)
     end,
     call([bit_array_segment_specifiers
           | case Specifiers of
                 default -> [];
                 _ -> [specifier(S) || S <- Specifiers]
             end])].

specifier({unit, N}) -> ["unit:", integer_to_list(N)];
specifier(A) when is_atom(A) -> A.

%% --- patterns

pattern({var, L, '_'}) -> call([discard_pattern, loc(L)]);
pattern({var, L, N}) -> call([variable_pattern, loc(L), N]);
pattern({integer, L, V}) -> call([int_pattern, loc(L), V]);
pattern({float, L, V}) when V =/= 0.0 -> call([float_pattern, loc(L), float_bits(V)]);
pattern({op, L, '+', {float, L, 0.0}}) -> call([float_pattern, loc(L), float_bits(0.0)]);
pattern({op, L, '-', {float, L, 0.0}}) -> call([float_pattern, loc(L), float_bits(-0.0)]);
pattern({atom, L, N}) -> call([atom_pattern, loc(L), N]);
pattern({nil, L}) -> call([empty_list_pattern, loc(L)]);
pattern({cons, L, H, T}) -> [call([cons_list_pattern, loc(L)]), pattern(H), pattern(T)];
pattern({tuple, L, Items}) ->
    [call([start_tuple_pattern, loc(L)]), [pattern(I) || I <- Items], call([end_tuple_pattern])];
pattern({bin, L, [{bin_element, L, {string, L, Chars}, default, [utf8]}]}) ->
    call([string_pattern, loc(L), literal(Chars)]);
pattern({string, L, Chars}) ->
    call([string_pattern, loc(L), literal(Chars)]);
pattern({bin, L, Segments}) ->
    [call([start_bit_array_pattern, loc(L)]),
     [segment(S, fun pattern/1) || S <- Segments],
     call([end_bit_array_pattern])];
pattern({match, L, A, B}) -> [call([match_pattern, loc(L)]), pattern(A), pattern(B)].
