-module(ered_node_uglifyjs).

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% UglifyJS is a no-op node in the sense that it does not transform the
%% Javascript code passed in. This only checks whether the property is defined
%% on which it should act and that omly the 'msg' object, not flow or global.
%%
%% "id": "a361e860de5bc274",
%% "type": "UglifyJS",
%% "name": "",
%% "config": "{\"parse\":{},\"compress\":{},\"mangle\":{\"reserved\":[\"$\",\"export\",\"require\"]},\"output\":null,\"sourceMap\":null,\"nameCache\":null,\"toplevel\":false,\"warnings\":false}",
%% "configType": "json",
%% "property": "jscode",
%% "propertyType": "msg",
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
    post_exception_or_debug/3,
    send_out_debug_msg/4,
    unsupported/3
]).

%%
%%
start(#{<<"property">> := <<>>} = NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported: Empty Property"),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop);
start(#{<<"propertyType">> := <<"msg">>} = NodeDef, _WsName) ->
    ered_node:start(NodeDef, ?MODULE);
start(#{<<"propertyType">> := PType} = NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported: Property Location = ~p", [PType]),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop);
start(NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported configuration"),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg({incoming, Msg}, #{<<"property">> := Property} = NodeDef) ->
    case get_prop(Property, Msg) of
        {ok, _Val, _} ->
            send_msg_to_connected_nodes(NodeDef, Msg),
            {handled, NodeDef, Msg};
        {undefined, _Prop} ->
            ErrMsg = jstr("Property value not defined"),
            post_exception_or_debug(NodeDef, Msg, ErrMsg),
            {handled, NodeDef, dont_send_complete_msg}
    end;
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.
