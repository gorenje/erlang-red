-module(ered_message_exchange).

-export([
    clear_completed_group/2,
    clear_exception_group/2,
    clear_pg_group/1,
    post_completed/2,
    post_exception/3,
    subscribe_to_completed/3,
    subscribe_to_exception_entire_flow/3,
    subscribe_to_exception_from_group/3,
    subscribe_to_exception_from_node/3
]).

%%
%% Using pg module to group Pids together, this module provides a message
%% exchange for completed messages and exception messages.
%%
%% Any node wanting to get access to these messages can subscribe while
%% all nodes can send messages into the exchange.
%%
%% Whether this should be a gen_server is questionable since pg is already
%% a server and this is just a context specific interface to a pg store.
%%

-import(ered_nodes, [
    jstr/2
]).
-import(ered_nodered_comm, [
    ws_from/1
]).

%%
%%
subscribe_to_exception_from_group(
    #{<<"g">> := GroupId} = _NodeDef, WsName, Pid
) ->
    pg:join(pg_exception_group_name(GroupId, WsName), Pid);
subscribe_to_exception_from_group(_NodeDef, _WsName, _Pid) ->
    no_groupid_found.

%%
subscribe_to_exception_entire_flow(
    #{<<"z">> := FlowId} = _NodeDef, WsName, Pid
) ->
    pg:join(pg_exception_group_name(FlowId, WsName), Pid);
subscribe_to_exception_entire_flow(_NodeDef, _WsName, _Pid) ->
    no_flowid_found.

%%
subscribe_to_exception_from_node(NodeId, WsName, Pid) ->
    pg:join(pg_exception_group_name(NodeId, WsName), Pid).

%%
%%
subscribe_to_completed(NodeDef, WsName, Pid) ->
    pg:join(pg_complete_group_name(NodeDef, WsName), Pid).

%%
%% Post exception passes errors to the catch nodes, if any are defined.
%% It also provides feed back to the caller as to whether there was a
%% catch node or not, if not, deal with it yourself is the message.
%%
%% This is a Node-RED thing that if an exception occurs and no one is
%% listening, then it makes a sound and that sound is in the debug panel.
%% So the user is informed even when there is no catch node there to catch
%% the exception.
%%
%% This has to handle three types of catchers:
%%
%%     - node catchers that catch exceptions from specific nodes,
%%     - group catchers that catch all exceptions from a group of nodes, and
%%     - flow catchers that catch any exception from a flow tab,
%%
%% Handle the catchers in that order. Also a catch node can be sent exceptions
%% that have already been handled (flow & group catchers). This means that if
%% a node catcher is defined, the group and flow catchers are informed of
%% that handler and can then decide whether to handle the exception or not.
%%
%% This function has to report two fundamental things:
%%
%%     - group and flow catchers need to know whether an exception has
%%       been handled by a node catch (or group catcher in the case of the
%%       flow catcher).
%%     - the caller needs to know whether their exception has been handled
%%       and therefore no debug message needs to be generated or it hasn't
%%       been handled and therefore an exception needs to be posted as a debug
%%
%% The latter is dealt with by the return value and the former is handled
%% by the type of gen_server:cast message posted: either 'exception' or
%% 'exception_handled'. The reciever can then decide whether to handle the
%% ignore or not the exception.
%%
%% Note that if an exception handler is defined but ignores handled messages,
%% the function still responds with 'dealt_with' because the catcher will
%% deal with the exception.
%%
%% It gets worse. Groups of groups of groups ... if a group catcher is defined
%% for a sub-group and there is a group catcher for the containing group, then
%% both get the message if and only if, the top catch handlers handled
%% exceptions. This of course, goes all the way to the top of any collection
%% of nested groups, regardless of depth.
%%
%% This group nesting is taken care of by having group catch nodes subscribe
%% to each sub-group. They do this at initisation. That means this exchange
%% can continue work in a single node --> group --> flow chain when an
%% exception happens, knowing that "phantom" group-catch nodes exist (i.e.
%% phantom because they aren't actually included in the group!).
%%
-spec post_exception(
    SrcNode :: map(), SrcMsg :: map(), ErrMsg :: string() | binary()
) ->
    dealt_with | deal_with_it_yourself.
post_exception(SrcNode, SrcMsg, ErrMsg) ->
    Args = {SrcNode, SrcMsg, ErrMsg, ws_from(SrcMsg)},
    handle_flow_catchers(
        Args,
        handle_group_catchers(
            Args,
            handle_node_catchers(Args)
        )
    ).

%%
%% Called after a node has completed handling a msg
post_completed(_NodeDef, dont_send_complete_msg) ->
    ok;
post_completed(NodeDef, Msg) ->
    case pg:get_members(pg_complete_group_name(NodeDef, ws_from(Msg))) of
        Members ->
            [gen_server:cast(M, {completed_msg, NodeDef, Msg}) || M <- Members]
    end.

%% clear out the pg group for the complete nodes.
clear_completed_group(FlowId, WsName) ->
    clear_pg_group(pg_complete_group_name(#{<<"z">> => FlowId}, WsName)).

clear_exception_group(FlowId, WsName) ->
    clear_pg_group(pg_exception_group_name(FlowId, WsName)).

%%
%% Clear pg group
clear_pg_group(GrpName) ->
    case pg:get_members(GrpName) of
        Members ->
            [pg:leave(GrpName, M) || M <- Members]
    end.

%%
%% Helpers.
%%

%%
%% Generate a group name for the pg module to group together all catch
%% nodes on one flow. Group name should not be confused with the name of
%% a group inside a flow or catching all exceptions from that group. Group
%% name here is the pg group name.
pg_exception_group_name(GroupNodeOrFlowId, WsName) ->
    %% We make the assumption that flow, group and node ids don't overlap so
    %% the same pg group name concept can be used for all three - until that
    %% idea fails! Succeed until you fail.
    jstr("catch_nodes_~s_~s", [atom_to_list(WsName), GroupNodeOrFlowId]).

pg_complete_group_name(NodeDef, WsName) ->
    {ok, FlowId} = maps:find(<<"z">>, NodeDef),
    jstr("complete_nodes_~s_~s", [atom_to_list(WsName), FlowId]).

%%
%% Helper for a friend.
get_members_of_exception_pg_group(GroupNodeOrFlowId, WsName) ->
    case pg:get_members(pg_exception_group_name(GroupNodeOrFlowId, WsName)) of
        [] ->
            {empty};
        Members ->
            {ok, Members}
    end.

%%
%% Exception catchers ... how these three functions relate is non-trivial,
%% see comment above for conceptual details.
%%
-spec handle_node_catchers(
    {
        SrcNode :: map(),
        SrcMsg :: map(),
        ErrMsg :: string() | binary(),
        WsName :: atom()
    }
) -> exception | exception_handled.
handle_node_catchers({SrcNode, SrcMsg, ErrMsg, WsName}) ->
    {ok, NodeId} = maps:find(<<"id">>, SrcNode),

    case get_members_of_exception_pg_group(NodeId, WsName) of
        {empty} ->
            exception;
        {ok, Members} ->
            hand_off_exception(Members, exception, SrcNode, SrcMsg, ErrMsg),
            exception_handled
    end.
%%
-spec handle_group_catchers(
    {
        SrcNode :: map(),
        SrcMsg :: map(),
        ErrMsg :: string() | binary(),
        WsName :: atom()
    },
    ExceptionMsgType :: exception | exception_handled
) -> exception | exception_handled.
handle_group_catchers({SrcNode, SrcMsg, ErrMsg, WsName}, ExceptionMsgType) ->
    case maps:find(<<"g">>, SrcNode) of
        {ok, GroupId} ->
            case get_members_of_exception_pg_group(GroupId, WsName) of
                {empty} ->
                    ExceptionMsgType;
                {ok, Members} ->
                    hand_off_exception(
                        Members, ExceptionMsgType, SrcNode, SrcMsg, ErrMsg
                    ),
                    exception_handled
            end;
        _ ->
            ExceptionMsgType
    end.
%%
-spec handle_flow_catchers(
    {
        SrcNode :: map(),
        SrcMsg :: map(),
        ErrMsg :: string() | binary(),
        WsName :: atom()
    },
    ExceptionMsgType :: exception | exception_handled
) -> dealt_with | deal_with_it_yourself.
handle_flow_catchers({SrcNode, SrcMsg, ErrMsg, WsName}, ExceptionMsgType) ->
    {ok, FlowId} = maps:find(<<"z">>, SrcNode),

    case get_members_of_exception_pg_group(FlowId, WsName) of
        {empty} ->
            case ExceptionMsgType of
                exception -> deal_with_it_yourself;
                exception_handled -> dealt_with
            end;
        {ok, Members} ->
            hand_off_exception(
                Members, ExceptionMsgType, SrcNode, SrcMsg, ErrMsg
            ),
            dealt_with
    end.

%%
%%
%% if this is a first time exception, then only the first catch in the
%% list gets it as an "exception", everything else gets it as a handled
%% exception.
hand_off_exception(
    [FirstMember | RestMembers], exception, SrcNode, SrcMsg, ErrMsg
) ->
    gen_server:cast(FirstMember, {exception, SrcNode, SrcMsg, ErrMsg}),
    [
        gen_server:cast(Member, {exception_handled, SrcNode, SrcMsg, ErrMsg})
     || Member <- RestMembers
    ];
hand_off_exception(AllMembers, exception_handled, SrcNode, SrcMsg, ErrMsg) ->
    [
        gen_server:cast(Member, {exception_handled, SrcNode, SrcMsg, ErrMsg})
     || Member <- AllMembers
    ].
