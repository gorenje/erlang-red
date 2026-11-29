-module(ered_node_base64).

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%% Base64 encode/decode node for Node-RED. This is a contrib node and not
%% a core node.
%%
%% {
%%     "id": "98ba40788171613f",
%%     "type": "base64",
%%     "name": "",
%%     "action": "", <<---- select own action: encode or decode based of
%%                      \-- property type
%%     "property": "payload", <<---- property on the msg to consider
%%     "x": 560.1259651184082,
%%     "y": 226.21825790405273,
%%     "wires": [[]] <--- single output port
%% },
%%
%% action can have:
%%   "" (empty) - select own behaviour based on property type
%%   "str" - encode to base64 -- regardless of property type, encode to base64
%%   "b64" - decode from base64 -- regardless of property type, decode to
%%           string. Import to note, this converts to string regardless of
%%           whether original base64 ecoding was binary.
%%

-import(ered_nodes, [
    jstr/1,
    jstr/2,
    send_msg_to_connected_nodes/2
]).

-import(ered_messages, [
    get_prop/2
]).

-import(ered_nodered_comm, [
    send_out_debug_msg/4,
    unsupported/3
]).

%%
%%
start(#{<<"property">> := <<>>} = NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported: Empty Property"),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop);
start(
    #{<<"action">> := Action, <<"property">> := _IsDefined} = NodeDef, _WsName
) when Action =:= <<"str">>; Action =:= <<"b64">>; Action =:= <<>> ->
    ered_node:start(NodeDef, ?MODULE);
start(#{<<"action">> := Action} = NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported: Action = ~p", [Action]),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg(
    {incoming, Msg},
    #{<<"action">> := <<>>} = NodeDef
) ->
    Handler =
        fun(V) ->
            try
                base64:decode(V)
            catch
                error:_E:_S ->
                    base64:encode(V)
            end
        end,
    do_the_lifting(Msg, NodeDef, Handler);
handle_msg(
    {incoming, Msg},
    #{<<"action">> := <<"b64">>} = NodeDef
) ->
    Handler =
        fun(V) ->
            binary_to_list(base64:decode(V))
        end,
    do_the_lifting(Msg, NodeDef, Handler);
handle_msg(
    {incoming, Msg},
    #{<<"action">> := <<"str">>} = NodeDef
) ->
    Handler =
        fun(V) ->
            base64:encode(V)
        end,
    do_the_lifting(Msg, NodeDef, Handler);
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% Helpers
%%
do_the_lifting(Msg, #{<<"property">> := PropName} = NodeDef, Handler) ->
    case get_prop(PropName, Msg) of
        {ok, Payload, _} ->
            Msg2 = Msg#{PropName => Handler(Payload)},
            send_msg_to_connected_nodes(NodeDef, Msg2),
            {handled, NodeDef, Msg2};
        _ ->
            %% no payload - debug warning and doing nothing.
            send_out_debug_msg(
                NodeDef,
                Msg,
                <<"No property found to process">>,
                warning
            ),
            {handled, NodeDef, dont_send_complete_msg}
    end.
