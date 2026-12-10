-module(ered_node_file_in).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Read file contents from disk and stream the data into the flow. Well
%% not stream but dump into a message.
%%
%% Attributes of interest:
%%   "filename": "priv/testdata/helloworld.txt",
%%   "filenameType": "str",
%%   "format": "utf8",
%%   "chunk": false,
%%   "sendError": false,
%%   "encoding": "none",
%%   "allProps": false,
%%

-import(ered_nodes, [
    jstr/1,
    jstr/2,
    send_msg_to_connected_nodes/2,
    this_should_not_happen/2
]).
-import(ered_nodered_comm, [
    debug/3,
    send_out_debug_msg/4,
    post_exception_or_debug/3,
    unsupported/3
]).

-import(ered_messages, [
    get_prop/2
]).

%%
%%
start(#{<<"filenameType">> := <<"env">>} = NodeDef, WsName) ->
    unsupported(NodeDef, {websocket, WsName}, "filename from env variable"),
    ered_node:start(NodeDef, ered_node_ignore);
start(NodeDef, _WsName) ->
    ered_node:start(NodeDef, ?MODULE).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg({incoming, Msg}, NodeDef) ->
    case get_filename(NodeDef, Msg) of
        {ok, <<>>} ->
            debug_msg(NodeDef, Msg, {no_file_specified}),
            {handled, NodeDef, Msg};
        {ok, FileName} ->
            Msg2 = Msg#{<<"filename">> => FileName},
            case file:read_file(FileName) of
                {ok, FileData} ->
                    Msg3 = Msg2#{<<"payload">> => FileData},
                    send_msg_to_connected_nodes(NodeDef, Msg3),
                    {handled, NodeDef, Msg3};
                _ ->
                    ErrMsg = jstr("File Not Found: ~p", [FileName]),
                    post_exception_or_debug(NodeDef, Msg2, ErrMsg),
                    {handled, NodeDef, Msg2}
            end;
        failed ->
            {handled, NodeDef, Msg};
        Error ->
            this_should_not_happen(
                NodeDef,
                io_lib:format(
                    "file in error in obtaining filename [~p] (~p) --> {{ ~p }}",
                    [NodeDef, Msg, Error]
                )
            ),
            {handled, NodeDef, Msg}
    end;
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% ----------------- Helpers
%%
get_filename(
    #{
        <<"filenameType">> := <<"msg">>,
        <<"filename">> := Prop
    } = NodeDef,
    Msg
) ->
    case get_prop(Prop, Msg) of
        {ok, V, _} ->
            {ok, V};
        R ->
            ErrMsg = jstr("property not found ~p", [Prop]),
            post_exception_or_debug(NodeDef, Msg, ErrMsg),
            R
    end;
get_filename(
    #{
        <<"filenameType">> := <<"jsonata">>,
        <<"filename">> := Value,
        ?GetFlowId
    } = NodeDef,
    Msg
) ->
    Msg2 = ered_jsonata_compiler:add_context_provider(Msg, FlowId),
    case erlang_red_jsonata:execute(Value, Msg2) of
        {ok, {unbound_context_key, _KeyName}} ->
            {ok, <<>>};
        {ok, Result} ->
            {ok, Result};
        {error, Error} ->
            unsupported(NodeDef, Msg, jstr("jsonata term: ~p", [Error])),
            {error, Error};
        {unsupported, Error} ->
            unsupported(NodeDef, Msg, jstr("jsonata unsupported: ~p", [Error])),
            {error, Error};
        {exception, {_E, ErrMsg, _S}} ->
            post_exception_or_debug(NodeDef, Msg, ErrMsg),
            {error, ErrMsg}
    end;
get_filename(
    #{
        <<"filenameType">> := <<"str">>,
        <<"filename">> := Value
    } = _NodeDef,
    _Msg
) ->
    {ok, Value}.

%%
%%
debug_msg(NodeDef, Msg, {filename_type_not_supported, FileNameType}) ->
    ErrMsg = jstr(
        "File name type not supported: ~p",
        [FileNameType]
    ),
    send_out_debug_msg(NodeDef, Msg, ErrMsg, error);
debug_msg(NodeDef, Msg, {no_file_specified}) ->
    ErrMsg = jstr("No filename specified"),
    send_out_debug_msg(NodeDef, Msg, ErrMsg, warning).
