-module(ered_node_cronplus).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% cronplus is just that: a cron daemon for Erlang-Red/Node-RED. Cronplus has
%% much magic that isn't support here. It does just enough to support what is
%% needed - at the moment.
%%
%% "id": "5292c950945cc2f9",
%% "type": "cronplus",
%% "name": "",
%% "outputField": "payload",
%% "timeZone": "",
%% "persistDynamic": false,
%% "commandResponseMsgOutput": "output1",
%% "outputs": 1,
%% "timeZone": "",
%% "storeName": "",
%% "defaultLocation": "",
%% "defaultLocationType": "default",
%% "options": [
%%     {
%%         "name": "schedule1",
%%         "topic": "topic1",
%%         "payloadType": "default",
%%         "payload": "",
%%         "expressionType": "cron", <<--- cron format
%%         "expression": "0 */5 * * * * *", <<--- support the classic crontab
%%                                            \--- syntax for now.
%%         "location": "",
%%         "offset": "0",
%%         "solarType": "all",
%%         "solarEvents": "sunrise,sunset"
%%     }
%% ],
%%
%% there can be multiple options, each with their own formatting and
%% configurations. So need to examine all configurations and check that they
%% supported.
%%
%% erlcron has a granularity of minutes while the original Node-RED node has
%% a granularity of seconds. That means this node only accepts crons which
%% start with zero: "0 * * * * *" is the only accepted cron specification.
%%
-import(ered_nodes, [
    jstr/1,
    jstr/2,
    send_msg_to_connected_nodes/2
]).

-import(ered_messages, [
    get_prop/2,
    create_outgoing_msg/2
]).

-import(ered_nodered_comm, [
    node_status/5,
    post_exception_or_debug/3,
    send_out_debug_msg/4,
    unsupported/3
]).

-import(ered_message_exchange, [
    post_completed/2
]).

-define(ExpectAttrs, #{
    <<"timeZone">> := <<"">>,
    <<"storeName">> := <<"">>,
    <<"commandResponseMsgOutput">> := <<"output1">>,
    <<"outputs">> := 1,
    <<"defaultLocation">> := <<>>,
    <<"defaultLocationType">> := <<"default">>,
    <<"options">> := Options
}).

-define(ExpectedOptAttrs, #{
    <<"expressionType">> := <<"cron">>,
    <<"location">> := <<>>,
    <<"offset">> := <<"0">>,
    <<"solarType">> := <<"all">>,
    <<"solarEvents">> := <<"sunrise,sunset">>,
    <<"payloadType">> := <<"default">>,
    <<"payload">> := <<"">>,
    <<"expression">> := Expression
}).

%%
%%
start(?ExpectAttrs = NodeDef, WsName) ->
    SupportedOptions = [
        case Option of
            ?ExpectedOptAttrs ->
                case Expression of
                    <<"0 ", StrippedExpression/bytes>> ->
                        Option#{
                            <<"expression">> => binary_to_list(
                                StrippedExpression
                            )
                        };
                    _ ->
                        ErrMsg = jstr("Unsupported expression: ~p", [Option]),
                        unsupported(NodeDef, {websocket, WsName}, ErrMsg),
                        unsupported
                end;
            _ ->
                ErrMsg = jstr("Unsupported option: ~p", [Option]),
                unsupported(NodeDef, {websocket, WsName}, ErrMsg),
                unsupported
        end
     || Option <- Options
    ],

    NormalisedOptions = lists:filter(
        fun
            (unsupported) -> false;
            (_) -> true
        end,
        SupportedOptions
    ),

    ered_node:start(NodeDef#{<<"options">> => NormalisedOptions}, ?MODULE);
start(NodeDef, WsName) ->
    ErrMsg = jstr("Unsupported Config Type [~s]", ["cronplus"]),
    unsupported(NodeDef, {websocket, WsName}, ErrMsg),
    ered_node:start(NodeDef, ered_node_noop).

%%
%%
handle_event(
    {registered, WsName, NodePid},
    #{<<"options">> := Options, <<"outputField">> := PropName} = NodeDef
) ->
    %% Here we send the cron application our Pid an tell it to notify us
    %% when timer is completed. If the pid isn't available, then cancel the
    %% job automagically.
    CronInitialisation = [
        erlcron:cron(CronExpr, fun(JobRef, Time) ->
            case is_process_alive(NodePid) of
                true ->
                    Params = #{
                        PropName => #{
                            <<"triggerTimestamp">> => Time,
                            <<"config">> => Cfg,
                            <<"status">> => #{
                                <<"job_ref">> => JobRef
                            }
                        },
                        <<"scheduledEvent">> => true,
                        <<"topic">> => Topic,
                        '_cron_job_ref' => JobRef
                    },

                    gen_server:cast(
                        NodePid,
                        create_outgoing_msg(WsName, Params)
                    );
                false ->
                    erlcron:cancel(JobRef)
            end
        end)
     || #{<<"expression">> := CronExpr, <<"topic">> := Topic} = Cfg <-
            Options
    ],

    %% Highlight the first error in the node status, if there were any errors.
    {CronFormatErrors, CronRefs} =
        lists:splitwith(
            fun
                ({error, _}) -> true;
                (_) -> false
            end,
            CronInitialisation
        ),

    %% Check for errors
    case {CronFormatErrors, CronRefs} of
        {[], [FirstAgentRef | _]} ->
            %% update the status line with the next run of the first agent
            [#{<<"topic">> := Topic} | _] = Options,

            node_status(
                WsName,
                NodeDef,
                status_line(Topic, ecrn_reg:get(FirstAgentRef)),
                "blue",
                "ring"
            );
        {[{error, FirstErrMsg} | _], _Refs} ->
            node_status(
                WsName,
                NodeDef,
                jstr("Error: ~s", [FirstErrMsg]),
                "red",
                "dot"
            )
    end,

    NodeDef#{'_cron_refs' => CronRefs};
handle_event(
    {stop, _WsName},
    #{'_cron_refs' := CronRefs} = NodeDef
) ->
    %% Remove all our scheduled jobs from the erlcron
    [erlcron:cancel(Ref) || Ref <- CronRefs],
    NodeDef#{'_cron_refs' => []};
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg(
    {outgoing,
        #{
            ?GetWsName,
            <<"topic">> := Topic,
            '_cron_job_ref' := JobRef
        } = Msg},
    NodeDef
) ->
    send_msg_to_connected_nodes(NodeDef, Msg),
    %% this should be done by the behaviour but it does not allow
    %% outgoing messages to generated completed messages, so do this
    %% here directly.
    post_completed(NodeDef, Msg),

    AgentPid = ecrn_reg:get(JobRef),
    %% update node status with the next firing
    node_status(WsName, NodeDef, status_line(Topic, AgentPid), "blue", "dot"),

    {handled, NodeDef, Msg};
handle_msg(
    {outgoing, #{?GetWsName} = Msg},
    #{
        <<"options">> := [#{<<"topic">> := Topic} = Cfg | _Rest],
        <<"outputField">> := PropName
    } = NodeDef
) ->
    %% button press on the cron plus node, contains no details. But the button
    %% is only shown if there is exactly one schedule, i.e. option
    TrgTm = erlang:system_time(millisecond),
    Params = #{
        PropName => #{
            <<"triggerTimestamp">> => TrgTm,
            <<"config">> => Cfg,
            <<"status">> => #{}
        },
        <<"scheduledEvent">> => true,
        <<"topic">> => Topic
    },

    Msg2 = maps:merge(Params, Msg),
    send_msg_to_connected_nodes(NodeDef, Msg2),
    %% this should be done by the behaviour but it does not allow
    %% outgoing messages to generated completed messages, so do this
    %% here directly.
    post_completed(NodeDef, Msg2),

    DateStr = ecrn_util:epoch_to_datetime_string(TrgTm),
    StatusLine = jstr("Done: ~s", [DateStr]),
    node_status(WsName, NodeDef, StatusLine, "green", "dot"),

    {handled, NodeDef, Msg2};
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% Helpers
%%
status_line(Topic, AgentPid) ->
    NextRun = ecrn_util:epoch_to_datetime_string(ecrn_agent:next_run(AgentPid)),
    jstr("~s: ~s", [binary_to_list(Topic), NextRun]).
