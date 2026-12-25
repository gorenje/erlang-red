-module(ered_node_assert_success).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([
    start/2,
    handle_msg/2,
    handle_event/2
]).

%%
%% This assert node is simply being reached is success, if it never receives
%% a message, it fails.
%%
%% {
%%     "id": "1491364b8fe993d5",
%%     "type": "ut-assert-success",
%%     "z": "20eeaf41372f7b17",
%%     "name": "",
%%     "msglimit": ">=", <<=== takes 3 values: "==", ">=" or "<="
%%     "count": "5",
%%     "x": 949,
%%     "y": 733,
%%     "wires": []
%% },
%%
-import(ered_nodes, [
    jstr/2
]).
-import(ered_nodered_comm, [
    debug/3,
    node_status/5,
    assert_failure/3
]).
-import(ered_messages, [
    convert_to_integer/1
]).

%%
%%
start(#{<<"count">> := C} = NodeDef, _WsName) ->
    ered_node:start(NodeDef#{<<"count">> => convert_to_integer(C)}, ?MODULE);
start(NodeDef, _WsName) ->
    ered_node:start(NodeDef#{<<"count">> => 1}, ?MODULE).

%%
%% Test has completed, msg count expected was zero
%%
handle_event(
    {stop, _WsName},
    #{'__stop_for_deploy' := true} = NodeDef
) ->
    maps:remove('__stop_for_deploy', NodeDef);
handle_event(
    {stop, WsName},
    #{
        <<"count">> := ExpMsgCount,
        '_mc_incoming' := MsgCount
    } = NodeDef
) ->
    case do_counts_succeed(ExpMsgCount, MsgCount, NodeDef) of
        true ->
            ?NodeStatus("assert succeed", "green", "ring");
        _ ->
            Op = binary_to_list(maps:get(<<"msglimit">>, NodeDef, <<"==">>)),
            EMsg = jstr(
                "Assert Success Msg Count Not Matched ~p !~s ~p",
                [MsgCount, Op, ExpMsgCount]
            ),
            assert_failure(NodeDef, WsName, EMsg)
    end,
    NodeDef;
%%
%% What? How did we get here! Unhandled stop event.
%%
handle_event(
    {stop, WsName},
    NodeDef
) ->
    EMsg = jstr("Unknown error occurred with ~p", [NodeDef]),
    assert_failure(NodeDef, WsName, EMsg);
handle_event(_, NodeDef) ->
    NodeDef.

%%
%% even though it does nothing with these messages, it still needs to
%% receive them, after all it counts them.
handle_msg({incoming, Msg}, NodeDef) ->
    {handled, NodeDef, Msg};
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% Helpers
%%
do_counts_succeed(0, MsgCount, _) ->
    %% Zero expected means there is no message count and any value postive
    %% value is success. Zero messages received is failure on the other hand.
    MsgCount > 0;
do_counts_succeed(ExpMsgCount, MsgCount, #{<<"msglimit">> := <<"==">>}) ->
    MsgCount == ExpMsgCount;
do_counts_succeed(ExpMsgCount, MsgCount, #{<<"msglimit">> := <<">=">>}) ->
    MsgCount >= ExpMsgCount;
do_counts_succeed(ExpMsgCount, MsgCount, #{<<"msglimit">> := <<"<=">>}) ->
    MsgCount =< ExpMsgCount;
do_counts_succeed(ExpMsgCount, MsgCount, _NodeDef) ->
    ExpMsgCount == MsgCount.
