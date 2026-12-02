-module(shapes).
-compile([no_auto_import, nowarn_ignored, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-export([main/0]).
-export_type([shape/0]).

-type shape() :: {circle, integer()} | {rectangle, integer(), integer()}.

-spec area(shape()) -> integer().
area(Shape) ->
    case Shape of
        {circle, R} ->
            (3 * R) * R;

        {rectangle, W, H} ->
            W * H
    end.

-spec main() -> integer().
main() ->
    Total = area({circle, 2}) + area({rectangle, 3, 4}),
    Total.

