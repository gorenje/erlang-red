-module(ered_node_execwithpipe).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% execWithPipe has one extra option than a normal exec node hence this is
%% basically a exec node with one exception.
%%
%% "id": "70cb075182cc2535",
%% "type": "execWithPipe",
%% "command": "file -",
%% "addpay": "payload",
%% "addpayTo": "stdin",  <<--- this is the only extra parameter, if this is
%%                          \-- stdin, then payload is piped to stdin of the
%%                           \-- process
%% "append": "",
%% "useSpawn": "false",
%% "timer": "",
%% "winHide": false,
%% "oldrc": false,
%% "name": "",
%%
%% The pipe functionality only kicks in if addpay and addpayTo are both
%% set:
%%
%%   "addpay": "payload",
%%   "addpayTo": "parameter",     <<<---- normal exec node
%%
%%   "addpay": "",                <<<---- normal exec node
%%   "addpayTo": "parameter",
%%
%%   "addpay": "payload",
%%   "addpayTo": "stdin",         <<<---- exec with pipe, this node
%%
%%   "addpay": "",                <<<---- normal exec node
%%   "addpayTo": "stdin",
%%
%% For Erlang-Red, the exec node has been extended to support the extra
%% functionality that the execWithPipe offers, so that this node becomes an
%% alias of the exec node.
%%

%%
%%
start(NodeDef, WsName) ->
    ered_node_exec:start(NodeDef, WsName).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.
