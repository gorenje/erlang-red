-module(ered_node_link_out).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Link out node is the is node that sends messages to the link in node
%% that can be located somewhere completely different.
%%

-import(ered_nodered_comm, [
    debug/3,
    debug_string/2,
    node_status/5,
    post_exception_or_debug/3,
    unsupported/3,
    ws_from/1
]).

-import(ered_nodes, [
    nodeid_to_pid/2,
    jstr/1,
    jstr/2,
    send_msg_on/2,
    send_msg_to_connected_nodes/2,
    this_should_not_happen/2
]).

%%
%%
start(
    #{<<"mode">> := Mode} = NodeDef, _WsName
) when Mode =:= <<"link">>; Mode =:= <<"return">> ->
    ered_node:start(NodeDef, ?MODULE);
start(NodeDef, WsName) ->
    ErrMsg = jstr("Node Config ~p", [NodeDef]),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_ignore).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg(
    {incoming, Msg},
    #{<<"mode">> := <<"link">>} = NodeDef
) ->
    case maps:find(<<"links">>, NodeDef) of
        {ok, Links} ->
            %% this are all link in nodes and they have no incoming
            %% wires so we can send them their messages using the
            %% "incoming" message type this is what send_msg_on does.
            send_msg_on(Links, Msg);
        _ ->
            ignore
    end,
    {handled, NodeDef, dont_send_complete_msg};
handle_msg(
    {incoming, #{'_linkSource' := Ary} = Msg},
    #{<<"mode">> := <<"return">>} = NodeDef
) ->
    case last_value(Ary, []) of
        empty ->
            ignore;
        {ok, #{<<"node">> := NodeId, <<"timer">> := TRef}, NewAry} ->
            send_to_link_call(
                NodeId,
                Msg#{'_timeout_ref' => TRef, '_linkSource' => NewAry}
            )
    end,
    {handled, NodeDef, Msg};
handle_msg(
    {incoming, #{?GetWsName} = Msg},
    #{<<"mode">> := <<"return">>} = NodeDef
) ->
    ErrMsg = jstr(
        "Link Out in return mode received message without _linkSource"
    ),
    node_status(WsName, NodeDef, "nothing to return to", "red", "dot"),
    debug(WsName, debug_string(NodeDef, ErrMsg), error),
    %% also call this should not happen because that will cause unit tests
    %% to fail.
    this_should_not_happen(NodeDef, io_lib:format("~p ~p\n", [ErrMsg, Msg])),
    %%
    %% NOTE TO SELF:
    %%   DON'T POST EXCEPTIONS because that can lead to endless loops because
    %%   there might well a catch node that pushes the message back to this
    %%   link out node (it has happened).
    %%
    {handled, NodeDef, Msg};
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% ------------------ helpers
%%
send_to_link_call(NodeId, #{?GetWsName} = Msg) ->
    case nodeid_to_pid(WsName, NodeId) of
        {error, _} ->
            ignore;
        {ok, Pid} ->
            gen_server:cast(Pid, {link_return, Msg})
    end.

%%
%% last_value returns the last entry in the _linkSource array - that is the
%% last link-call node that passed on this message. That is also the link-call
%% node to which we return this message to. But that message will have a new
%% _linkSource array with that link-call node removed.
last_value([], _) ->
    empty;
last_value([H | []], Rest) ->
    {ok, H, lists:reverse(Rest)};
last_value([H | Ary], Rest) ->
    last_value(Ary, [H | Rest]).
