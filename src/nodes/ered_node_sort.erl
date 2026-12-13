-module(ered_node_sort).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Basic sort node for sorting a list of messages based on their sequence.
%%
%% {
%%     "id": "3c70b3f97b8d63a0",
%%     "type": "sort",
%%     "z": "5f6929bb3374b782",
%%     "name": "",
%%     "order": "ascending",
%%     "as_num": true,
%%     "target": "",
%%     "targetType": "seq", <<<---- use parts.index to sort the mesages
%%     "msgKey": "payload",
%%     "msgKeyType": "elem",
%%     "seqKey": "$$.parts.index", <<<--- ensure that it's really used
%%     "seqKeyType": "jsonata",
%%     "x": 936,
%%     "y": 627,
%%     "wires": [
%%         [
%%             "121ca5dc5bd3ccbc"
%%         ]
%%     ]
%% }
%%
%% See https://discourse.nodered.org/t/sort-node-broken/98592 but I suspect
%% that there is something fishy about the sort node - at least it didn't do
%% what I expected but this configuration is a workaround that works for me,
%%
%%

-import(ered_nodes, [
    jstr/2,
    send_msg_to_connected_nodes/2
]).

-import(ered_messages, [
    any_to_list/1,
    get_prop/2
]).

-import(ered_nodered_comm, [
    post_exception_or_debug/3,
    unsupported/3
]).

start(NodeDef, _WsName) ->
    ered_node:start(NodeDef#{'_store' => []}, ?MODULE).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg(
    {incoming, Msg},
    #{
        <<"targetType">> := <<"seq">>,
        '_store' := Store
    } = NodeDef
) ->
    {handled,
        NodeDef#{'_store' => is_store_complete(NodeDef, Msg, [Msg | Store])},
        dont_send_complete_msg};
%%
handle_msg(
    {incoming, Msg},
    #{
        <<"targetType">> := <<"msg">>,
        <<"target">> := PropName
    } = NodeDef
) ->
    sort_and_send_if_list(get_prop(PropName, Msg), Msg, NodeDef),
    {handled, NodeDef, dont_send_complete_msg};
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% ---------------- Helpers
%%

%%
%%
is_store_complete(
    #{
        <<"seqKeyType">> := <<"jsonata">>,
        <<"seqKey">> := JsonAtaStr,
        ?GetFlowId
    } = NodeDef,
    Msg,
    [#{<<"parts">> := #{<<"count">> := Count}} | _] = Store
) when Count =:= length(Store) ->
    SortFun =
        fun
            (Msg1, Msg2) when is_map(Msg1), is_map(Msg2) ->
                sort_by_elem(
                    erlang_red_jsonata:execute(
                        JsonAtaStr, add_context(Msg1, FlowId)
                    ),
                    erlang_red_jsonata:execute(
                        JsonAtaStr, add_context(Msg2, FlowId)
                    )
                );
            (_, _) ->
                arguments_not_maps
        end,
    try
        send_sorted_individual_messages(NodeDef, lists:sort(SortFun, Store))
    catch
        error:{case_clause, jsonata_error}:_S ->
            ErrMsg = jstr(
                "Invalid JSONata expression in sort node:  '~s'",
                [any_to_list(JsonAtaStr)]
            ),
            post_exception_or_debug(NodeDef, Msg, ErrMsg);
        error:{case_clause, arguments_not_maps}:_S ->
            post_exception_or_debug(NodeDef, Msg, "JSONata arguments not maps");
        E:M:_S ->
            ErrMsg = jstr("~p: ~p", [E, M]),
            post_exception_or_debug(NodeDef, Msg, ErrMsg)
    end,
    [];
is_store_complete(
    #{
        <<"seqKeyType">> := <<"msg">>,
        <<"seqKey">> := PropName
    } = NodeDef,
    _Msg,
    [#{<<"parts">> := #{<<"count">> := Count}} | _] = Store
) when Count =:= length(Store) ->
    SortFun =
        fun(Msg1, Msg2) ->
            sort_by_elem(get_prop(PropName, Msg1), get_prop(PropName, Msg2))
        end,
    send_sorted_individual_messages(NodeDef, lists:sort(SortFun, Store)),
    [];
is_store_complete(_NodeDef, _Msg, Store) ->
    Store.

%%
%%
sort_and_send_if_list(
    {ok, Value, _},
    Msg,
    #{
        <<"msgKeyType">> := <<"jsonata">>,
        <<"msgKey">> := JsonataStr,
        ?GetFlowId
    } = NodeDef
) when is_list(Value) ->
    SortFun =
        fun
            (Msg1, Msg2) when is_map(Msg1), is_map(Msg2) ->
                sort_by_elem(
                    erlang_red_jsonata:execute(
                        JsonataStr, add_context(Msg1, FlowId)
                    ),
                    erlang_red_jsonata:execute(
                        JsonataStr, add_context(Msg2, FlowId)
                    )
                );
            (_, _) ->
                arguments_not_maps
        end,
    try
        send_sorted(NodeDef, Msg, lists:sort(SortFun, Value))
    catch
        error:{case_clause, jsonata_error}:_S ->
            ErrMsg = jstr(
                "Invalid JSONata expression in sort node: '~s'",
                [any_to_list(JsonataStr)]
            ),
            post_exception_or_debug(NodeDef, Msg, ErrMsg);
        error:{case_clause, arguments_not_maps}:_S ->
            post_exception_or_debug(NodeDef, Msg, "JSONata arguments not maps");
        E:M:_S ->
            ErrMsg = jstr("~p: ~p", [E, M]),
            post_exception_or_debug(NodeDef, Msg, ErrMsg)
    end;
sort_and_send_if_list(
    {ok, Value, _},
    Msg,
    #{
        <<"msgKeyType">> := <<"elem">>,
        <<"target">> := PropName
    } = NodeDef
) when is_list(Value) ->
    SortFun =
        fun(Msg1, Msg2) ->
            sort_by_elem(get_prop(PropName, Msg1), get_prop(PropName, Msg2))
        end,
    send_sorted(NodeDef, Msg, lists:sort(SortFun, Value));
sort_and_send_if_list(_, _, _) ->
    ok.

%%
%%
send_sorted_individual_messages(
    #{<<"order">> := <<"ascending">>} = NodeDef, Lst
) ->
    [send_msg_to_connected_nodes(NodeDef, Msg) || Msg <- Lst];
send_sorted_individual_messages(NodeDef, Lst) ->
    [send_msg_to_connected_nodes(NodeDef, Msg) || Msg <- lists:reverse(Lst)].

%%
%%
send_sorted(#{<<"order">> := <<"ascending">>} = NodeDef, Msg, Lst) ->
    send_msg_to_connected_nodes(NodeDef, Msg#{?AddPayload(Lst)});
send_sorted(NodeDef, Msg, Lst) ->
    send_msg_to_connected_nodes(NodeDef, Msg#{?AddPayload(lists:reverse(Lst))}).
%%
%%
sort_by_elem({ok, V1}, {ok, V2}) ->
    V2 > V1;
sort_by_elem({ok, V1, _}, {ok, V2, _}) ->
    V2 > V1;
sort_by_elem(_, _) ->
    jsonata_error.

%%
%%
add_context(Msg, FlowId) ->
    ered_jsonata_compiler:add_context_provider(Msg, FlowId).
