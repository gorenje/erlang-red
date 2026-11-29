-module(ered_node_delay).

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Delay pauses the travels of a message by XX units of time.
%%
%%
%% "type": "delay",
%% "pauseType": "random",
%% "timeout": "2",
%% "timeoutUnits": "seconds",
%% "rate": "1",
%% "nbRateUnits": "1",
%% "rateUnits": "second",
%% "randomFirst": "1",
%% "randomLast": "5",
%% "randomUnits": "seconds",
%% "drop": false,
%% "allowrate": false,
%%

-import(ered_nodered_comm, [
    node_status/5,
    unsupported/3,
    ws_from/1
]).
-import(ered_nodes, [
    jstr/2,
    send_msg_to_connected_nodes/2
]).
-import(ered_messages, [
    convert_to_num/1,
    convert_units_to_milliseconds/2
]).

-define(CNTSTATUS(CNT), node_status(ws_from(Msg), NodeDef, CNT, "blue", "dot")).
-define(TO_MILLIS(FName, TUnits),
    convert_units_to_milliseconds(
        maps:find(TUnits, NodeDef),
        maps:find(FName, NodeDef)
    )
).

%%
%%
start(NodeDef, _WsName) ->
    ered_node:start(
        NodeDef#{'_delay_counter' => 0, '_delay_pids' => []},
        ?MODULE
    ).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg({incoming, #{<<"reset">> := _AnyValue} = Msg}, NodeDef) ->
    ?CNTSTATUS(integer_to_binary(0)),
    %% Because PIDs are recycled, killing a PID from a list of PIDs could
    %% mean that it's a different process altogether. So instead empty the
    %% list of process ids and if and when the process wants to send its
    %% message, it checks whether it's in the list of PIDs. If not, don't send.
    %%
    %% Although this might be unlikely since the PID is removed from the list
    %% of PIDs when they complete their sleep, don't risk it and don't use
    %% exit_signal(...) as was the case initially.
    {handled, NodeDef#{'_delay_counter' => 0, '_delay_pids' => []}, Msg};
%%
%% Handle msg receiving
handle_msg(
    {incoming, Msg},
    #{
        '_delay_pids' := DPids,
        '_delay_counter' := DCnt,
        <<"pauseType">> := PauseType
    } = NodeDef
) ->
    DelayCnt = DCnt + 1,
    PauseFor = compute_pause(PauseType, NodeDef, Msg),
    NodePid = self(),

    SenderPid = spawn(fun() -> delay_sending(Msg, PauseFor, NodePid) end),

    ?CNTSTATUS(integer_to_binary(DelayCnt)),

    {handled,
        NodeDef#{
            '_delay_counter' => DelayCnt,
            '_delay_pids' => [SenderPid | DPids]
        },
        dont_send_complete_msg};
%% This is called when the delay is complete, triggered by the process
%% that is spawned when a msg is received. This is a handle_msg instead
%% of handle_event because this also triggers the completed message handling
handle_msg(
    {delay_push_out, {Msg, SenderPid}},
    #{'_delay_counter' := DCnt, '_delay_pids' := DPids} = NodeDef
) ->
    case lists:member(SenderPid, DPids) of
        true ->
            send_msg_to_connected_nodes(NodeDef, Msg),

            DelayCnt = DCnt - 1,
            ?CNTSTATUS(integer_to_binary(DelayCnt)),
            {handled,
                NodeDef#{
                    '_delay_counter' => DelayCnt,
                    '_delay_pids' => lists:delete(SenderPid, DPids)
                },
                Msg};
        false ->
            {handled, NodeDef, dont_send_complete_msg}
    end;
%%
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% Helpers
%%

%%
%%
delay_sending(Msg, PauseFor, NodePid) ->
    timer:sleep(PauseFor),
    gen_server:cast(NodePid, {delay_push_out, {Msg, self()}}).

%%
%%
delay_random(V1, V2) when V1 > V2 ->
    rand:uniform(V1 - V2);
delay_random(V1, V2) when V2 > V1 ->
    rand:uniform(V2 - V1);
delay_random(_V1, _V2) ->
    0.

%%
%% this must return a millisecond value.
compute_pause(<<"delay">>, NodeDef, Msg) ->
    ConversionResult = ?TO_MILLIS(<<"timeout">>, <<"timeoutUnits">>),
    case ConversionResult of
        {ok, V} ->
            V;
        {error, ErrMsg} ->
            unsupported(NodeDef, Msg, ErrMsg),
            0
    end;
compute_pause(<<"delayv">>, NodeDef, Msg) ->
    case maps:find(<<"delay">>, Msg) of
        {ok, V} ->
            %% msg.delay is assumed to be milliseconds --> RTFM.
            convert_to_num(V);
        _ ->
            %% if the delay isn't set, then revert to the node configuration
            compute_pause(<<"delay">>, NodeDef, Msg)
    end;
compute_pause(<<"random">>, NodeDef, Msg) ->
    Val1 = ?TO_MILLIS(<<"randomFirst">>, <<"randomUnits">>),
    Val2 = ?TO_MILLIS(<<"randomLast">>, <<"randomUnits">>),

    case {Val1, Val2} of
        {{ok, V1}, {ok, V2}} ->
            delay_random(V1, V2);
        _ ->
            unsupported(NodeDef, Msg, "not supported"),
            0
    end;
compute_pause(PType, NodeDef, Msg) ->
    unsupported(NodeDef, Msg, jstr("PauseType: '~p'", [PType])),
    0.
