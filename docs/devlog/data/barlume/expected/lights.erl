-module(lights).
-compile([no_auto_import, nowarn_ignored, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-export([dim/1, main/0]).
-export_type([light/0, pair/0]).

-type light() :: on | off.

-type pair() :: {pair, light(), light()}.

-spec lit(light()) -> integer().
lit(Light) ->
    case Light of
        on ->
            1;

        off ->
            0
    end.

-spec count(pair()) -> integer().
count(Pair) ->
    case Pair of
        {pair, on, on} ->
            2;

        {pair, off, Other} ->
            lit(Other);

        {pair, _, _} ->
            1
    end.

-spec word(integer()) -> binary().
word(N) ->
    case N of
        0 ->
            ~"dark";

        1 ->
            ~"dim";

        _ ->
            ~"bright"
    end.

-spec share(integer(), integer()) -> integer().
share(Lamps, Rooms) ->
    Lamps@1 = Lamps * 100,
    Lamps@2 = case Rooms of
        0 ->
            0;

        _value ->
            Lamps@1 div _value
    end,
    Rounded = case Lamps@2 of
        0 ->
            1;

        Other ->
            Other + 1
    end,
    Rounded div 2.

-spec dim(integer()) -> boolean().
dim(Lamps) ->
    (Lamps < 2) =:= (share(Lamps, 2) > 0).

-spec main() -> binary().
main() ->
    Pair = {pair, on, off},
    N = count(Pair) + share(3, 2),
    word(N).

