-module(ered_node_assert_values).

-include("ered_nodes.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% Assert node that checks the msg for correct values.
%%
%% {
%%     "id": "40364d3053b8a4e0",
%%     "type": "ut-assert-values",
%%     "z": "c4b44f0eb78bc401",
%%     "name": "",
%%     "ignore_failure_if_succeed": true, <<--- if set, ignore failures if one succeed
%%     "rules": [
%%         {
%%             "t": "eql",
%%             "p": "payload",
%%             "pt": "msg",
%%             "to": "count 1",
%%             "tot": "str"
%%         }
%%     ],
%%     "x": 1115,
%%     "y": 460.5,
%%     "wires": [
%%         []
%%     ]
%% }

-import(ered_nodered_comm, [
    assert_failure/3,
    debug/3,
    post_exception_or_debug/3,
    send_to_debug_sidebar/2,
    node_status/5
]).
-import(ered_nodes, [
    jstr/2,
    send_msg_to_connected_nodes/2,
    this_should_not_happen/2
]).
-import(ered_messages, [
    any_to_list/1,
    convert_to_num/1,
    decode_json/1,
    encode_json/1,
    escape_specials/1,
    get_prop/2,
    is_same/2,
    jsbuffer_to_binary/1,
    to_bool/1
]).

%%
%%
start(NodeDef, _WsName) ->
    ered_node:start(
        NodeDef#{'_success_count' => 0, '_failures' => []}, ?MODULE
    ).

%%
%%
handle_event(
    {stop, _WsName},
    #{'__stop_for_deploy' := true} = NodeDef
) ->
    begin
        maps:remove('__stop_for_deploy', NodeDef)
    end#{
        '_success_count' => 0, '_failures' => []
    };
handle_event(
    {stop, WsName},
    #{<<"id">> := IdStr, <<"type">> := TypeStr} = NodeDef
) ->
    case maps:find('_mc_incoming', NodeDef) of
        {ok, 0} ->
            EMsg = io_lib:format(
                "Assert Values Error: Node was not reached [~p](~p)\n",
                [TypeStr, IdStr]
            ),
            assert_failure(NodeDef, WsName, EMsg);
        _ ->
            case maps:find(<<"ignore_failure_if_succeed">>, NodeDef) of
                {ok, true} ->
                    succeed_or_not(NodeDef, WsName);
                _ ->
                    ok
            end
    end,
    NodeDef#{'_success_count' => 0, '_failures' => []};
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg({incoming, #{?GetWsName} = Msg}, NodeDef) ->
    try
        %% occasionally because attributes are incorrectly set, this causes
        %% exceptions to happen. Annoyingly these are difficult to associate
        %% with the failing assert, so we have to capture these exceptions.
        do_the_heavy_lifting(Msg, NodeDef)
    catch
        E:M:S ->
            ErrMsg = jstr("type error:~n~n~p~n~n~p~n~n~p", [E, M, S]),
            post_exception_or_debug(NodeDef, Msg, ErrMsg),
            Failures = [{failure, <<"Node Failed">>, <<"Exception Happened">>}],
            post_failures(Failures, NodeDef, Msg),
            ErrMsg2 = jstr("~p : ~p", [E, M]),
            node_status(WsName, NodeDef, ErrMsg2, "red", "dot"),
            {handled, NodeDef, Msg}
    end;
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%%
do_the_heavy_lifting(Msg, NodeDef) ->
    Msg2 = check_rules(maps:get(<<"rules">>, NodeDef), NodeDef, Msg),

    %% this option is relatively new, so there are only instances of
    %% this node that do not define this option, hence a 'maps:find' and
    %% not a 'maps:get'
    case maps:find(<<"ignore_failure_if_succeed">>, NodeDef) of
        {ok, true} ->
            #{
                '_success_count' := SuccCnt,
                '_failures' := FailureLst
            } = NodeDef,

            Failures =
                case Msg2 of
                    #{<<"assert_failures">> := F} -> F;
                    _ -> []
                end,

            {handled,
                NodeDef#{
                    '_success_count' => SuccCnt + inc_if_no_failures(Failures),
                    '_failures' => [{Msg, Failures} | FailureLst]
                },
                Msg2};
        _ ->
            Failures =
                case Msg2 of
                    #{<<"assert_failures">> := F} -> F;
                    _ -> []
                end,
            post_failures(Failures, NodeDef, Msg),
            set_node_status(
                maps:get(<<"assert_succeed">>, Msg2), NodeDef, Msg2
            ),
            send_msg_to_connected_nodes(NodeDef, Msg2),
            {handled, NodeDef, Msg2}
    end.

%%
%% ------------- Helpers
%%
%%
check_rules(Rules, NodeDef, Msg) ->
    check_rules(Rules, NodeDef, Msg, 0, [], 0).

check_rules([], _NodeDef, Msg, 0, _Failures, SuccessCount) ->
    Msg#{
        <<"assert_succeed">> => true,
        <<"success_count">> => SuccessCount,
        <<"failure_count">> => 0
    };
check_rules([], _NodeDef, Msg, FailureCount, Failures, SuccessCount) ->
    Msg#{
        <<"assert_succeed">> => false,
        <<"assert_failures">> => Failures,
        <<"success_count">> => SuccessCount,
        <<"failure_count">> => FailureCount
    };
check_rules(
    [#{<<"pt">> := Pt, <<"t">> := Op} = Rule | T],
    #{?GetFlowId} = NodeDef,
    Msg,
    FailureCount,
    Failures,
    SuccessCount
) when Pt =:= <<"msg">> ->
    case check_rule_against_msg(Op, Pt, Rule, Msg, FlowId) of
        true ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount,
                Failures,
                SuccessCount + 1
            );
        unsupported ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{unsupported, Rule} | Failures],
                SuccessCount
            );
        {failed, ErrMsg} ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{failure, Rule, ErrMsg} | Failures],
                SuccessCount
            )
    end;
check_rules(
    [#{<<"pt">> := Pt, <<"t">> := Op} = Rule | T],
    #{?GetFlowId} = NodeDef,
    Msg,
    FailureCount,
    Failures,
    SuccessCount
) when Pt =:= <<"global">> ->
    case check_rule_against_global(Op, Pt, Rule, Msg, FlowId) of
        true ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount,
                Failures,
                SuccessCount + 1
            );
        unsupported ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{unsupported, Rule} | Failures],
                SuccessCount
            );
        {failed, ErrMsg} ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{failure, Rule, ErrMsg} | Failures],
                SuccessCount
            )
    end;
check_rules(
    [#{<<"pt">> := Pt, <<"t">> := Op} = Rule | T],
    #{?GetFlowId} = NodeDef,
    Msg,
    FailureCount,
    Failures,
    SuccessCount
) when Pt =:= <<"flow">> ->
    case check_rule_against_flow(Op, Pt, Rule, Msg, FlowId) of
        true ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount,
                Failures,
                SuccessCount + 1
            );
        unsupported ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{unsupported, Rule} | Failures],
                SuccessCount
            );
        {failed, ErrMsg} ->
            check_rules(
                T,
                NodeDef,
                Msg,
                FailureCount + 1,
                [{failure, Rule, ErrMsg} | Failures],
                SuccessCount
            )
    end.

%%
%%

%%
%% check_rule_against_msg/5
check_rule_against_msg(
    <<"noteql">>,
    <<"msg">>,
    #{<<"tot">> := ToType, <<"to">> := ReqVal} = Rule,
    Msg,
    FlowId
) ->
    case get_prop(maps:find(<<"p">>, Rule), Msg) of
        {ok, Val, Prop} ->
            case eql_msg_op(Prop, Val, ToType, ReqVal, Msg, FlowId) of
                true ->
                    {failed,
                        jstr(
                            "Prop '~p': Unequal but same. " ++
                                "Exp: ~n '~p' ~n Was: ~n '~p' ~n",
                            [Prop, ReqVal, Val]
                        )};
                _ ->
                    true
            end;
        {undefined, Prop} ->
            {failed, jstr("Prop not set on msg: '~p'", [Prop])}
    end;
check_rule_against_msg(
    <<"eql">>,
    <<"msg">>,
    #{<<"tot">> := ToType, <<"to">> := ReqVal} = Rule,
    Msg,
    FlowId
) ->
    case get_prop(maps:find(<<"p">>, Rule), Msg) of
        {ok, Val, Prop} ->
            eql_msg_op(Prop, Val, ToType, ReqVal, Msg, FlowId);
        {undefined, Prop} ->
            {failed, jstr("Prop not found on msg: '~p'", [Prop])}
    end;
check_rule_against_msg(Op, Prop, Rule, Msg, _FlowId) ->
    check_rule_against_msg(Op, Prop, Rule, Msg).

%%
%% check_rule_against_msg/4
check_rule_against_msg(<<"notset">>, <<"msg">>, Rule, Msg) ->
    case get_prop(maps:find(<<"p">>, Rule), Msg) of
        {ok, _, Prop} ->
            {failed,
                jstr(
                    "Prop '~p' should not be set on Msg: ~p",
                    [Prop, Msg]
                )};
        _ ->
            true
    end;
check_rule_against_msg(<<"set">>, <<"msg">>, Rule, Msg) ->
    case get_prop(maps:find(<<"p">>, Rule), Msg) of
        {ok, _, _} ->
            true;
        {undefined, Prop} ->
            {failed,
                jstr(
                    "Prop '~p' not set on Msg: ~p",
                    [Prop, Msg]
                )}
    end;
check_rule_against_msg(
    <<"mth">>,
    <<"msg">>,
    #{<<"tot">> := ToType, <<"to">> := ReqVal} = Rule,
    Msg
) ->
    case get_prop(maps:find(<<"p">>, Rule), Msg) of
        {ok, PropVal, Prop} ->
            case re:compile(ReqVal) of
                {ok, ReqPattern} ->
                    match_value_on_msg(
                        Prop,
                        PropVal,
                        ToType,
                        ReqPattern,
                        ReqVal,
                        Msg
                    );
                _ ->
                    {failed, jstr("Match not RegExp: '~p'", [ReqVal])}
            end;
        {undefined, Prop} ->
            {failed, jstr("Propery unfound on Msg: '~p'", [Prop])}
    end;
check_rule_against_msg(_Op, _Ob, _Ru, _Ms) ->
    unsupported.

%%
%% check the global context for some rule.
%%
check_rule_against_global(
    <<"notset">>, _Pt, #{<<"p">> := Prop} = _Rule, #{?GetWsName} = _Msg, _FlowId
) ->
    case ered_context_global:retrieve(WsName, Prop) of
        not_found ->
            true;
        {ok, V} ->
            {failed, jstr("Prop '~p' is defined on global '~p'", [Prop, V])}
    end;
check_rule_against_global(
    <<"set">>, _Pt, #{<<"p">> := Prop} = _Rule, #{?GetWsName} = _Msg, _FlowId
) ->
    case ered_context_global:retrieve(WsName, Prop) of
        not_found ->
            {failed, jstr("Prop '~p' not defined on global", [Prop])};
        {ok, _V} ->
            true
    end;
check_rule_against_global(
    <<"eql">>, _Pt, #{<<"p">> := Prop} = Rule, #{?GetWsName} = Msg, FlowId
) ->
    case ered_context_global:retrieve(WsName, Prop) of
        not_found ->
            {failed, jstr("Prop '~p' not defined on global", [Prop])};
        {ok, GblVal} ->
            #{<<"tot">> := ToType, <<"to">> := ReqVal} = Rule,
            eql_msg_op(Prop, GblVal, ToType, ReqVal, Msg, FlowId)
    end;
check_rule_against_global(_Op, _Pt, _Rule, _Msg, _FlowId) ->
    unsupported.

%%
%% Check against flow context
%%
check_rule_against_flow(
    <<"notset">>, _Pt, #{<<"p">> := Prop} = _Rule, #{?GetWsName} = _Msg, FlowId
) ->
    case ered_context_flow:retrieve(WsName, FlowId, Prop) of
        not_found ->
            true;
        {ok, V} ->
            {failed, jstr("Prop '~p' is defined in the flow '~p'", [Prop, V])}
    end;
check_rule_against_flow(
    <<"set">>, _Pt, #{<<"p">> := Prop} = _Rule, #{?GetWsName} = _Msg, FlowId
) ->
    case ered_context_flow:retrieve(WsName, FlowId, Prop) of
        not_found ->
            {failed, jstr("Prop '~p' not defined on flow", [Prop])};
        {ok, _V} ->
            true
    end;
check_rule_against_flow(
    <<"eql">>, _Pt, #{<<"p">> := Prop} = Rule, #{?GetWsName} = Msg, FlowId
) ->
    case ered_context_flow:retrieve(WsName, FlowId, Prop) of
        not_found ->
            {failed, jstr("Prop '~p' not defined on flow", [Prop])};
        {ok, FlowValue} ->
            #{<<"tot">> := ToType, <<"to">> := ReqVal} = Rule,
            eql_msg_op(Prop, FlowValue, ToType, ReqVal, Msg, FlowId)
    end;
check_rule_against_flow(_Op, _Pt, _Rule, _Msg, _FlowId) ->
    unsupported.

%%
%%
%%%
%%
%%
match_value_on_msg(Prop, MsgVal, <<"str">>, ReqPattern, MatchVal, Msg) when
    is_integer(MsgVal)
->
    match_value_on_msg(
        Prop,
        integer_to_list(MsgVal),
        <<"str">>,
        ReqPattern,
        MatchVal,
        Msg
    );
match_value_on_msg(Prop, MsgVal, <<"str">>, ReqPattern, MatchVal, _Msg) ->
    case re:run(any_to_list(MsgVal), ReqPattern) of
        {match, _} ->
            true;
        _ ->
            {failed,
                jstr(
                    "Prop '~p':~n~nNot matched.~n~n" ++
                        "Mat~n~n'~p'~n~nVal:~n~n'~p'~n~n",
                    [Prop, MatchVal, MsgVal]
                )}
    end;
match_value_on_msg(_Pr, _Mv, _Ty, _Rp, _Mt, _Ms) ->
    unsupported.

%%
%% eql_msg_op
%% ----------------
%%
%% eql_msg_op/6
eql_msg_op(Prop, SrcVal, <<"jsonata">>, ReqVal, Msg, FlowId) ->
    Msg2 = ered_jsonata_compiler:add_context_provider(Msg, FlowId),
    case erlang_red_jsonata:execute(ReqVal, Msg2) of
        {ok, {unbound_context_key, KeyName}} ->
            ErrMsg = jstr("jsonata: unbound context key '~p'", [KeyName]),
            {failed, ErrMsg};
        {ok, Result} ->
            case is_same(Result, SrcVal) of
                true ->
                    true;
                _ ->
                    {failed,
                        jstr(
                            "Prop '~p'~n~nJSONata: ~p~n~n" ++
                                "Exp:~n~n'~p'~n~nWas:~n~n'~p'",
                            [Prop, ReqVal, Result, SrcVal]
                        )}
            end;
        {error, Error} ->
            {failed, Error};
        {unsupported, Error} ->
            {failed, Error};
        {exception, {_E, M, _S}} ->
            {failed, M}
    end;
eql_msg_op(Prop, SrcVal, Type, ReqVal, Msg, _FlowId) ->
    eql_msg_op(Prop, SrcVal, Type, ReqVal, Msg).

%%
%% eql_msg_op/5
eql_msg_op(Prop, SrcVal, <<"msg">>, ReqProp, Msg) ->
    %% ReqProp not ReqVal because the value is actually a property name
    %% on the message object. That property then contains the required
    %% value.
    %%
    %% {
    %%     "t": "eql",
    %%     "p": "_msgid",
    %%     "pt": "msg",
    %%     "to": "originalmsgid",
    %%     "tot": "msg"
    %% }
    case get_prop({ok, ReqProp}, Msg) of
        {ok, ReqVal, _} ->
            case is_same(ReqVal, SrcVal) of
                true ->
                    true;
                _ ->
                    {failed,
                        jstr(
                            "Prop '~p':~n~nExp:~n~n'~p'~n~nWas:~n~n'~p'~n~n",
                            [Prop, ReqVal, SrcVal]
                        )}
            end;
        _ ->
            {failed, jstr("Prop not set on msg: '~p': ~p", [ReqProp, Msg])}
    end;
eql_msg_op(Prop, SrcVal, Type, ReqVal, _Msg) ->
    eql_msg_op(Prop, SrcVal, Type, ReqVal).

%%
%% eql_msg_op/4
eql_msg_op(Prop, SrcVal, <<"bin">>, ReqVal) ->
    case jsbuffer_to_binary(ReqVal) of
        {ok, Val} ->
            case is_same(Val, SrcVal) of
                true ->
                    true;
                _ ->
                    {failed,
                        jstr(
                            "Prop '~p':~n~nExp:~n~n'~p'~n~nWas:~n~n'~p'~n~n",
                            [Prop, jsbuffer_to_binary(ReqVal), SrcVal]
                        )}
            end;
        {error, Error} ->
            {failed,
                jstr(
                    "Prop '~p':~n~nNot parsable:~n~n~p~n~nError:~n~n~p~n~n",
                    [Prop, ReqVal, Error]
                )}
    end;
eql_msg_op(Prop, SrcVal, <<"json">>, ReqVal) ->
    DecodedVal = decode_json(ReqVal),
    case is_same(DecodedVal, decode_json(encode_json(SrcVal))) of
        true ->
            true;
        _ ->
            %% TODO this can and will happend as decode_json uses
            %% TODO binary values and jsonata uses string/list values.
            %% TODO best to refer to specific values and do a string compare
            %% TODO is_same(..) converts binaries to lists for comparison.
            {failed,
                jstr(
                    "Prop '~p':~n~nExp:~n~n'~p'~n~nWas:~n~n'~p'~n~n",
                    [Prop, DecodedVal, decode_json(encode_json(SrcVal))]
                )}
    end;
eql_msg_op(Prop, SrcVal, <<"str">>, ReqVal) ->
    % replace/escape all specials so that a test case can use \r \t \n for
    % these things and it becomes visible what is desired. Ie. in the SrcVal
    % we escape these to their visible equivalents.
    case is_same(ReqVal, escape_specials(SrcVal)) of
        true ->
            true;
        _ ->
            {failed,
                jstr(
                    "Prop '~p':~n~nExp:~n~n'~p'~n~nWas:~n~n'~p'~n~n",
                    [Prop, ReqVal, SrcVal]
                )}
    end;
eql_msg_op(Prop, SrcVal, <<"bool">>, ReqVal) ->
    case is_same(to_bool(ReqVal), to_bool(SrcVal)) of
        true ->
            true;
        _ ->
            {failed,
                jstr(
                    "Prop '~p':~n~nExp:~n~n'~p'~n~nWas:~n~n'~p'~n~n",
                    [Prop, ReqVal, SrcVal]
                )}
    end;
eql_msg_op(Prop, SrcVal, <<"num">>, ReqVal) ->
    %% "t": "eql",
    %% "p": "payload",
    %% "pt": "msg",
    %% "to": "8",
    %% "tot": "num"
    case convert_to_num(SrcVal) of
        {error, _} ->
            {failed,
                jstr(
                    "Prop val '~p' was not a num: ~p",
                    [Prop, SrcVal]
                )};
        SrcNum ->
            case convert_to_num(ReqVal) of
                {error, _} ->
                    {failed,
                        jstr(
                            "Required val for ~p was not a num: ~p",
                            [Prop, ReqVal]
                        )};
                ReqNum ->
                    case ReqNum == SrcNum of
                        true ->
                            true;
                        _ ->
                            {failed,
                                jstr(
                                    "Values not equal for ~p Exp: ~p != Was: ~p",
                                    [Prop, ReqNum, SrcNum]
                                )}
                    end
            end
    end;
eql_msg_op(_Pr, _Sr, _Ty, _Rq) ->
    unsupported.

%%
%%
%%

inc_if_no_failures([]) ->
    1;
inc_if_no_failures(_) ->
    0.

succeed_or_not(
    #{'_success_count' := SuccCnt} = NodeDef,
    WsName
) when SuccCnt > 0 ->
    node_status(WsName, NodeDef, <<"assert succeed">>, "green", "ring");
succeed_or_not(#{'_failures' := FailureLst} = NodeDef, WsName) ->
    case count_failures(FailureLst, 0) of
        0 ->
            node_status(WsName, NodeDef, <<"assert succeed">>, "green", "ring");
        FailureCnt ->
            ErrMsg = jstr("~p check(s) failed", [FailureCnt]),
            node_status(WsName, NodeDef, ErrMsg, "red", "dot"),
            post_final_failures(FailureLst, NodeDef, WsName)
    end.

%%
%%
post_final_failures([], _, _) ->
    done;
post_final_failures([{Msg, Failures} | FailureLst], NodeDef, WsName) ->
    post_failures(Failures, NodeDef, ?AddWsName(Msg)),
    post_final_failures(FailureLst, NodeDef, WsName).

%%
%%
count_failures([], Cnt) ->
    Cnt;
count_failures([{_Msg, Failures} | Lst], Cnt) ->
    count_failures(Lst, Cnt + length(Failures)).

%%
%%
set_node_status(true, NodeDef, #{?GetWsName} = _Msg) ->
    node_status(WsName, NodeDef, <<"assert succeed">>, "green", "ring");
set_node_status(false, NodeDef, #{?GetWsName} = Msg) ->
    ErrMsg = jstr("~p check(s) failed", [maps:get(<<"failure_count">>, Msg)]),
    node_status(WsName, NodeDef, ErrMsg, "red", "dot").

%%
%%
debug_data(NodeDef, ErrMsg) ->
    ?ObtainFrom(NodeDef)#{
        <<"msg">> => ErrMsg,
        <<"format">> => <<"string">>
    }.

%%
%%
post_failures([], _, _) ->
    done;
post_failures([{unsupported, Rule} | Lst], NodeDef, #{?GetWsName} = Msg) ->
    ErrMsg = jstr("Assert values: unsupported Rule: '~p'", [Rule]),
    %%
    %% Unlike other nodes (i.e. change, switch), this is an assertion
    %% failure. Can't be silently ignoring tests.
    assert_failure(NodeDef, WsName, ErrMsg),
    post_failures(Lst, NodeDef, Msg);
post_failures([{failure, _Rule, ErrMsg} | Lst], NodeDef, #{?GetWsName} = Msg) ->
    %% this ensures that test cases are marked as having failed.
    this_should_not_happen(
        NodeDef,
        io_lib:format("~p ~p\n", [ErrMsg, Msg])
    ),
    debug(WsName, debug_data(NodeDef, ErrMsg), error),
    send_to_debug_sidebar(NodeDef, Msg),
    post_failures(Lst, NodeDef, Msg).
