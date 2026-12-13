-module(ered_node_catch).

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Catch node receives exceptions and passes these onto its connections. There
%% three options: catch for node, catch for group or catch for flow.
%% Each one has a slight different config:
%%
%% Flow:
%%
%%   "id": "6b0d4d3f8e6d3823",
%%   "type": "catch",
%%   "z": "fbcf56fcb8a16403", <<<------------\
%%   "name": "",                              \
%%   "scope": null, <---- catch all for this flow
%%   "uncaught": false, <--- also handled exception that were handled already?
%%
%% Group:
%%
%%   "id": "6b0d4d3f8e6d3823",
%%   "type": "catch",
%%   "z": "fbcf56fcb8a16403",
%%   "g": "25c2b688e14ead8e", <<<--------------------------\
%%   "name": "",                                            \
%%   "scope": "group", <<<---- catch all exceptions in this group
%%   "uncaught": false,
%%
%% Node:
%%
%%   "id": "f3d992de1a691306",
%%   "type": "catch",
%%   "z": "fbcf56fcb8a16403",
%%   "g": "25c2b688e14ead8e",
%%   "name": "",
%%   "scope": [        <<<--- list of node ids this node is catching
%%       "ccd3644058f39513"
%%   ],
%%   "uncaught": false,
%%
%% Once caught, the catch node also adds an 'error' object to the Msg
%% containing the following:
%%
%%          message: "Error: ENOENT: no such file or directory, open 'dfsafsdf'"
%%          source: object
%%              id: "39cedd1c01be1c7b"
%%              type: "file in"
%%              name: undefined
%%              count: 1      <<<---- TODO: not sure what 'count' is
%%          stack: "Error: ENOENT: no such file or directory, open 'dfsafsdf'"
%%
%% TODO: Stack isn't really supported yet.
%%

-import(ered_nodes, [
    get_prop_value_from_map/2,
    jstr/1,
    send_msg_to_connected_nodes/2
]).
-import(ered_message_exchange, [
    subscribe_to_exception_entire_flow/3,
    subscribe_to_exception_from_group/3,
    subscribe_to_exception_from_node/3
]).
-import(ered_nodered_comm, [
    node_status/5,
    unsupported/3
]).

-define(SetSource(NodeDef, FromDef),
    <<"source">> => #{
        <<"id">> => get_prop_value_from_map(<<"id">>, FromDef),
        <<"type">> => get_prop_value_from_map(<<"type">>, FromDef),
        <<"name">> => jstr(get_prop_value_from_map(<<"name">>, FromDef)),
        <<"count">> => maps:get('_mc_exception', NodeDef, 1)
    }
).

start(NodeDef, _WsName) ->
    ered_node:start(NodeDef, ?MODULE).

%%
%%
handle_event({registered, WsName, Pid}, NodeDef) ->
    case maps:find(<<"scope">>, NodeDef) of
        {ok, <<"group">>} ->
            subscribe_to_exception_from_group(NodeDef, WsName, Pid);
        {ok, null} ->
            subscribe_to_exception_entire_flow(NodeDef, WsName, Pid);
        {ok, NodeIds} ->
            [
                subscribe_to_exception_from_node(NodeId, WsName, Pid)
             || NodeId <- NodeIds
            ];
        R ->
            node_status(WsName, NodeDef, "ignoring config", "red", "dot"),
            io:format("Catch ignoring: ~p~n", [R])
    end,
    NodeDef;
handle_event(
    {group_nesting, WsName, Pid, _GrpsAbove, GrpsBelow},
    #{<<"scope">> := <<"group">>, <<"g">> := MyGrp} = NodeDef
) ->
    %% if a group catch node also receives all exceptions from sub-groups
    %% this is configured here by subscribing to all groups that are nested
    %% below this group.
    [
        subscribe_to_exception_from_group(#{<<"g">> => Grp}, WsName, Pid)
     || Grp <- all_sub_groups(MyGrp, GrpsBelow)
    ],
    NodeDef;
handle_event(_, NodeDef) ->
    NodeDef.

%%
%% Exception message handling. These are messages and not events because
%% messages are sent out and are completed here also.
%%
handle_msg({exception, FromDef, Msg, {Type, Exception, Stack}}, NodeDef) ->
    ErrObj = #{
        <<"message">> => <<"exception">>,
        <<"stack">> => Stack,
        <<"type">> => Type,
        <<"exception">> => Exception,
        ?SetSource(NodeDef, FromDef)
    },

    Msg2 = Msg#{<<"error">> => ErrObj},
    send_msg_to_connected_nodes(NodeDef, Msg2),
    {handled, NodeDef, Msg2};
handle_msg({exception, FromDef, Msg, ErrMsg}, NodeDef) ->
    ErrObj = #{
        <<"message">> => ErrMsg,
        <<"stack">> => ErrMsg,
        ?SetSource(NodeDef, FromDef)
    },

    Msg2 = Msg#{<<"error">> => ErrObj},
    send_msg_to_connected_nodes(NodeDef, Msg2),
    {handled, NodeDef, Msg2};
%%
%% handled exceptions are handled if uncaught is false - uncaught true means
%% "ignore exceptions handled by others".
%%
handle_msg(
    {exception_handled, FromDef, Msg, {Type, Exception, Stack}},
    #{<<"uncaught">> := false} = NodeDef
) ->
    ErrObj = #{
        <<"message">> => <<"exception">>,
        <<"stack">> => Stack,
        <<"type">> => Type,
        <<"exception">> => Exception,
        ?SetSource(NodeDef, FromDef)
    },

    Msg2 = Msg#{<<"error">> => ErrObj},
    send_msg_to_connected_nodes(NodeDef, Msg2),
    {handled, NodeDef, Msg2};
handle_msg(
    {exception_handled, FromDef, Msg, ErrMsg},
    #{<<"uncaught">> := false} = NodeDef
) ->
    ErrObj = #{
        <<"message">> => ErrMsg,
        <<"stack">> => ErrMsg,
        ?SetSource(NodeDef, FromDef)
    },

    Msg2 = Msg#{<<"error">> => ErrObj},
    send_msg_to_connected_nodes(NodeDef, Msg2),
    {handled, NodeDef, Msg2};
handle_msg({exception_handled, _FromDef, _Msg, _ErrMsg}, NodeDef) ->
    {handled, NodeDef, dont_send_complete_msg};
%%
%%
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% Helpers
%%
%%

%%
%%
%% +----------------------------------------------------------------+
%% | G1 Catch Node Here                                             |
%% |                                                                |
%% |  +-----------------+   +--------------------------------+      |
%% |  | G2              |   | G3                             |      |
%% |  |                 |   |   +----------------------+     |      |
%% |  |                 |   |   | G4                   |     |      |
%% |  |                 |   |   |   +-------------+    |     |      |
%% |  |                 |   |   |   | G5          |    |     |      |
%% |  |                 |   |   |   |             |    |     |      |
%% |  |                 |   |   |   +-------------+    |     |      |
%% |  |                 |   |   |                      |     |      |
%% |  |                 |   |   +----------------------+     |      |
%% |  |                 |   |                                |      |
%% |  +-----------------+   +--------------------------------+      |
%% |                                                                |
%% |     +----------------------------------------------------+     |
%% |     | G6                                                 |     |
%% |     |                                                    |     |
%% |     |  +--------------------+                            |     |
%% |     |  | G7                 |       +---------------+    |     |
%% |     |  |   +-----------+    |       |  G11          |    |     |
%% |     |  |   | G8        |    |       |               |    |     |
%% |     |  |   |           |    |       |               |    |     |
%% |     |  |   |  +----+   |    |       |  +---------+  |    |     |
%% |     |  |   |  |G9  |   |    |       |  |  G12    |  |    |     |
%% |     |  |   |  +----+   |    |       |  |         |  |    |     |
%% |     |  |   |           |    |       |  |         |  |    |     |
%% |     |  |   +-----------+    |       |  |         |  |    |     |
%% |     |  |                    |       |  |         |  |    |     |
%% |     |  |                    |       |  |         |  |    |     |
%% |     |  |                    |       |  |         |  |    |     |
%% |     |  |                    |       |  |         |  |    |     |
%% |     |  |                    |       |  |         |  |    |     |
%% |     |  |    +------------+  |       |  |         |  |    |     |
%% |     |  |    | G10        |  |       |  |         |  |    |     |
%% |     |  |    |            |  |       |  |         |  |    |     |
%% |     |  |    |  Exception |  |       |  +---------+  |    |     |
%% |     |  |    |   Here.    |  |       |               |    |     |
%% |     |  |    +------------+  |       |               |    |     |
%% |     |  |                    |       |               |    |     |
%% |     |  |                    |       |               |    |     |
%% |     |  +--------------------+       +---------------+    |     |
%% |     |                                                    |     |
%% |     +----------------------------------------------------+     |
%% |                                                                |
%% |                                                                |
%% +----------------------------------------------------------------+
%%
%% The groups down for this setup becomes:
%%
%% [
%%   {G7, G10}, {G7, G8}, {G8, G9}, {G6, G7}, {G6, G11}, {G11, G12},
%%   {G1, G2}, {G1, G3}, {G1, G6}, {G3, G4}, {G4, G5}
%% ]
%%
%% The group catch node in G1 will subscribe to all groups in this
%% diagram. However for a catch node in G7, the groups down list would be the
%% same but the catch node would only subscribe to G8, G9 and G10 (along with
%% G7).
%%
%% Return value is only the group ids of those groups that the node should
%% subscribe to. E.g. for the G7 catch group node, this would be [G8,G9,G10].
%%
-spec all_sub_groups(Grp :: binary(), GrpsDown :: [{binary(), binary()}]) ->
    [binary()] | [].
all_sub_groups(Grp, GrpsDown) ->
    lists:flatten(all_sub_groups_recursively(Grp, GrpsDown)).
%%
all_sub_groups_recursively(Grp, GrpsDown) ->
    Subs = [SubGrp || {P, SubGrp} <- GrpsDown, P =:= Grp],
    [[all_sub_groups_recursively(Sub, GrpsDown) || Sub <- Subs] | Subs].
