-module(ered_function_code_manager).

-include("ered_nodes.hrl").
-behaviour(gen_server).

-export([
    init/1,
    code_change/3,
    handle_call/3,
    handle_cast/2,
    handle_info/2,
    terminate/2,
    stop/0,
    start/2
]).

-export([
    execute_sync/3,
    perform_func_code/3,
    is_code_parsable/1,
    is_function_code/1
]).

%%
%% This manager is spun up once per message to handle the execution of the
%% Erlang code contained in the function node. The execution needs to be managed
%% because the code could exit unexpectedly by having an "exit(...)" statement
%% or could timeout because it took too long or it could have an badarg exception
%% because it failed something else. These conditions need to be caught here
%% and communicated back to the original node process that started this manager.
%%
-import(ered_nodes, [
    jstr/1,
    jstr/2,
    send_msg_on/2
]).

-import(ered_nodered_comm, [
    node_status/5,
    post_exception_or_debug/3,
    ws_from/1
]).

-define(CODE_WRAPPER, fun() ->
    Msg2 = Func(NodeDef, Msg),
    Receiver ! {function_eval_result, Msg2, Msg}
end).

-define(POST_OFF_PARSE_ERROR,
    ErrMsg =
        case Error of
            {error, {LineNo, erl_parse, ErrorInfoMsg}} ->
                jstr(
                    "Erlang Stanza:~n{{{ ~p }}}~n~nParse error line ~p~n~n~s",
                    [jstr(ErlangCode), LineNo, ErrorInfoMsg]
                );
            _ ->
                jstr(
                    "Erlang Stanza:~n{{{ ~p }}}~nHad Error:~n ~p",
                    [jstr(ErlangCode), Error]
                )
        end,
    node_status(ws_from(Msg), NodeDef, "parse error", "red", "dot"),
    post_exception_or_debug(NodeDef, Msg, ErrMsg)
).

-define(POST_MISSING_CODE(Txt),
    post_exception_or_debug(NodeDef, Msg, Txt)
).

-define(POST_TO_PARENT(Reason),
    is_process_alive(From) andalso
        (From ! {'DOWN', func_code_mgr, msg, Msg, Reason})
).

%%
%%
start(NodeDef, Msg) ->
    gen_server:start(?MODULE, {NodeDef, Msg, self(), undefined}, []).

init(Args) ->
    {ok, Args}.

%%
%%
%%  ------------------ call

handle_call(_, _From, State) ->
    {reply, ok, State}.

%%
%%
%%  ------------------ cast

handle_cast(_, State) ->
    {noreply, State}.

%%
%%  ------------------ info

% This kicks off a separate process for executing the actual code. It stores
% the process id into the state so that the timeout trigger can kill it
% if needed.
handle_info(perform_func_code, {NodeDef, Msg, From, undefined}) ->
    % if the subprocess code contains an "exit(self(),...)" call then we
    % want to know about it. So we can pass up the exit reason to the node
    % and the node process can decided whether to go down (if supervised) or
    % ignore the exit.
    process_flag(trap_exit, true),

    % we monitor our parent, if it dies, then kill everything here.
    % this happens when a supervisor kills the node because another node
    % went down and the restart policy is "one for all" or "rest for one".
    erlang:monitor(process, From),

    case maps:get(<<"timeout">>, NodeDef) of
        infinity ->
            ignore;
        Timeout ->
            erlang:start_timer(Timeout, self(), kill_process)
    end,

    ExecPid = erlang:spawn_link(
        ?MODULE,
        perform_func_code,
        [NodeDef, Msg, From]
    ),
    {noreply, {NodeDef, Msg, From, ExecPid}};
% timeout was triggered but has the execute process already completed?
% if so, then we can silently stop. Else we raise hell: kill the execute
% process, inform the parent and post exception.
handle_info(
    {timeout, _TRef, kill_process},
    {_NodeDef, Msg, From, ExecPid} = State
) ->
    case is_process_alive(ExecPid) of
        true ->
            exit(ExecPid, kill),
            ?POST_TO_PARENT(timeout_killing);
        false ->
            ignore
    end,
    {stop, normal, State};
% our parent was killed, we kill the exec pid and stop ourselves.
handle_info(
    {'DOWN', _, process, From, killed},
    {_NodeDef, _Msg, From, ExecPid} = State
) ->
    % ignore any timeout process that is running, it will eventually
    % trigger and find that this process has disappeared. QED.
    exit(ExecPid, kill),
    {stop, normal, State};
% so the execute pid exited because there was an exit(self(),...) call
% in the code. We pass this up to our parent and let them deal with it.
handle_info(
    {'EXIT', ExecPid, Reason},
    {_NodeDef, Msg, From, ExecPid} = State
) ->
    ?POST_TO_PARENT(Reason),
    {stop, normal, State};
% ignore all.
handle_info(_, State) ->
    {noreply, State}.

%%
%%
code_change(_OldVersion, State, _Extra) ->
    {ok, State}.

stop() ->
    gen_server:cast(?MODULE, stop).

%%
%%
terminate(normal, _State) ->
    ok;
terminate(_, _State) ->
    ok.

%%
%% ------------------------ Helpers
%%

%%
%%
perform_func_code(
    #{<<"wires">> := Wires, <<"id">> := NodeId} = NodeDef,
    #{?GetWsName} = Msg,
    From
) ->
    case maps:find(<<"func">>, NodeDef) of
        {ok, <<>>} ->
            ?POST_MISSING_CODE(<<"empty function code, doing nothing">>);
        {ok, Code} ->
            %% capture i/o requests for process if required.
            ered_capture_io_exchange:pid_for(NodeId, self(), WsName),

            ReturnedValue = execute_sync(
                io_lib:format(
                    "fun(NodeDef,Msg,Context) -> ~n ~s ~n end.", [Code]
                ),
                NodeDef,
                Msg
            ),

            case ReturnedValue of
                {error, _} ->
                    dont_continue;
                _ ->
                    %% ensure that the returned value is a map with a websocket
                    %% name else warning the user.
                    NewMsg =
                        case ReturnedValue of
                            #{'_ws' := WsName} ->
                                ReturnedValue;
                            #{} ->
                                ReturnedValue#{?SetWsName};
                            _ ->
                                %% this can be a list of maps() for
                                %% multiple out ports
                                set_wsname_on_maps(ReturnedValue, WsName)
                        end,

                    case send_message_on_ports(Wires, NewMsg) of
                        unacceptable_response ->
                            Msg2 = Msg#{failed_content => NewMsg},
                            post_exception_or_debug(
                                NodeDef,
                                Msg2,
                                <<"unacceptable response">>
                            );
                        _ ->
                            is_process_alive(From) andalso
                                gen_server:cast(
                                    From, {func_completed_with, Msg}
                                )
                    end
            end;
        _ ->
            ?POST_MISSING_CODE(<<"function code not found">>)
    end.

%%
%%
execute_sync(
    ErlangCode,
    #{?GetNodeId, ?GetFlowId} = NodeDef,
    #{?GetWsName} = Msg
) ->
    % this execute is performed by start and finalize code and returns
    % a NodeDef map.
    case evaluate_erlang(ErlangCode) of
        {ok, Func} ->
            Context = generate_context_function(WsName, FlowId, NodeId),
            Func(NodeDef, Msg, Context);
        Error ->
            ?POST_OFF_PARSE_ERROR,
            {error, NodeDef}
    end.

%%
%%
handle_local_function(FunctionName, Args) ->
    io:format("~p(~p)", [FunctionName, Args]).

%%
%% This does no run the code, this compiles a function that contains the
%% the code. The funcion is then executed in the execute/4 function.
evaluate_erlang(Expression) when is_list(Expression) ->
    evaluate_erlang(list_to_binary(Expression));
evaluate_erlang(Expression) ->
    case is_code_parsable(Expression) of
        {ok, Parsed} ->
            {value, Result, _} = erl_eval:exprs(
                Parsed, [], {value, fun handle_local_function/2}
            ),
            {ok, Result};
        Error ->
            Error
    end.

%%
%% Check whether we have valid erlang code in the first place.
is_code_parsable(ErlangCode) when is_list(ErlangCode) ->
    is_code_parsable(list_to_binary(ErlangCode));
is_code_parsable(ErlangCode) ->
    case erl_scan:string(binary_to_list(ErlangCode)) of
        {ok, Tokens, _} ->
            case erl_parse:parse_exprs(Tokens) of
                {ok, Parsed} ->
                    {ok, Parsed};
                {error, _} = E ->
                    E;
                Error ->
                    {error, Error}
            end;
        {error, _} = E ->
            E;
        Error ->
            {error, Error}
    end.

%%
%%
is_function_code(ErlangCode) when is_list(ErlangCode) ->
    is_function_code(ErlangCode);
is_function_code(ErlangCode) ->
    case erl_scan:string(binary_to_list(ErlangCode)) of
        {ok, Tokens, _} ->
            case erl_parse:parse_form(Tokens) of
                {ok, Parsed} ->
                    {ok, Parsed};
                Error ->
                    {error, Error}
            end;
        Error ->
            {error, Error}
    end.

%%
%% Support multiple output ports. For that the message returned has to be
%% a list containing message objects, i.e., maps.
send_message_on_ports(_, undefined) ->
    done;
send_message_on_ports(Wires, NewMsg) when is_map(NewMsg) ->
    send_message_on_ports(Wires, [NewMsg]);
send_message_on_ports([], _) ->
    done;
send_message_on_ports(_, []) ->
    done;
send_message_on_ports([_ | MoreWires], [undefined | MoreMsgs]) ->
    send_message_on_ports(MoreWires, MoreMsgs);
send_message_on_ports([Wires | MoreWires], [Msg | MoreMsgs]) when is_map(Msg) ->
    send_msg_on(Wires, Msg),
    send_message_on_ports(MoreWires, MoreMsgs);
send_message_on_ports(_, _) ->
    unacceptable_response.

%%
%%
generate_context_function(WsName, FlowId, NodeId) ->
    fun
        (node, {get, Name}) ->
            ered_context_node:retrieve(WsName, NodeId, Name);
        (node, {set, Name, Value}) ->
            ered_context_node:store(WsName, NodeId, Name, Value);
        (node, {delete, Name}) ->
            ered_context_node:delete(WsName, NodeId, Name);
        (flow, {get, Name}) ->
            ered_context_flow:retrieve(WsName, FlowId, Name);
        (flow, {set, Name, Value}) ->
            ered_context_flow:store(WsName, FlowId, Name, Value);
        (flow, {delete, Name}) ->
            ered_context_flow:delete(WsName, FlowId, Name);
        (global, {get, Name}) ->
            ered_context_global:retrieve(WsName, Name);
        (global, {set, Name, Value}) ->
            ered_context_global:store(WsName, Name, Value);
        (global, {delete, Name}) ->
            ered_context_global:delete(WsName, Name);
        (_, _) ->
            not_found
    end.

%%
%%
set_wsname_on_maps(R, WsName) when is_list(R) ->
    lists:reverse(set_wsname_on_maps(R, WsName, []));
set_wsname_on_maps(R, _WsName) ->
    R.

set_wsname_on_maps([], _, Acc) ->
    Acc;
set_wsname_on_maps([#{} = M | R], WsName, Acc) ->
    set_wsname_on_maps(R, WsName, [M#{'_ws' => WsName} | Acc]);
set_wsname_on_maps([Hdr | R], WsName, Acc) ->
    set_wsname_on_maps(R, WsName, [Hdr | Acc]).
