-module(ered_flows).

-export([
    append_tab_name_to_filename/2,
    compute_timeout/1,
    compute_timeout/2,
    ignore_as_eunit_test/1,
    is_test_case_pending/1,
    is_test_case_not_supported/1,
    parse_flow_file/1,
    should_keep_flow_running/1,
    tab_name_or_filename/2,
    flowid_from_flowdata/1,
    maybe_parse_flow_file/1,
    disable_nodes_not_for_erlang_red/1,
    initial_flow_context/1
]).

%%
%% Module contains flow specific functionality. Anything that affects
%% an entire flow should be here.
%%

-import(ered_messages, [
    decode_json/1
]).
-import(ered_nodes, [
    jstr/2
]).

%%
%% return the env array on the tab or empty array.
find_tab_env_ary([]) ->
    [];
find_tab_env_ary([#{<<"type">> := <<"tab">>, <<"env">> := V} | _T]) ->
    V;
find_tab_env_ary([#{<<"type">> := <<"tab">>} | _T]) ->
    [];
find_tab_env_ary([_H | T]) ->
    find_tab_env_ary(T).

%%
%%
tab_name_or_filename([], FileName) ->
    FileName;
tab_name_or_filename(
    [#{<<"type">> := <<"tab">>, <<"label">> := Label} | _MoreNodeDefs],
    _FileName
) ->
    Label;
tab_name_or_filename([_NodeDef | MoreNodeDefs], FileName) ->
    tab_name_or_filename(MoreNodeDefs, FileName).

%%
%% Retreive flow id from the first tab node found, This should only be
%% used on file data that contains a single flow.
flowid_from_flowdata([]) ->
    not_found;
flowid_from_flowdata(
    [#{<<"type">> := <<"tab">>, <<"id">> := FlowId} | _MoreNodeDefs]
) ->
    FlowId;
flowid_from_flowdata([_NodeDef | MoreNodeDefs]) ->
    flowid_from_flowdata(MoreNodeDefs);
flowid_from_flowdata(_) ->
    %% invalid json content gets a not found, e.g. a non-array JSON object.
    not_found.

%%
%% Compute a timeout for the flow test, can be set in the flows.json file.
%% Since flows have delays or even test the delay node, it must be possible
%% to define a timeout per flow test. This is possible by using the ENV
%% variables, for a flow tab:
%%
%%   double-click on flow tab --> properties --> env --> ERED_TIMEOUT
%%
%% a timeout value is always in seconds.
%%
%% Default timeout is 1234ms which allows eunit to complete. The returned
%% value of this function is milliseconds, even if the original value in
%% the flow was seconds.
obtain_timeout([], false) ->
    5000 + ceil(rand:uniform() * 300);
obtain_timeout([], DefaultTimeout) ->
    DefaultTimeout;
obtain_timeout(
    [#{<<"value">> := V, <<"name">> := <<"ERED_TIMEOUT">>} | _T],
    _DefaultTimeout
) ->
    element(1, string:to_integer(V)) * 1000;
obtain_timeout([_H | T], DefaultTimeout) ->
    obtain_timeout(T, DefaultTimeout).

%%
compute_timeout(Ary) ->
    obtain_timeout(find_tab_env_ary(Ary), false).

compute_timeout(Ary, DefaultTimeout) ->
    obtain_timeout(find_tab_env_ary(Ary), DefaultTimeout).

%%
%%
-spec parse_flow_file(FileName :: file:name_all()) -> json:decode_value().
parse_flow_file(FileName) ->
    {ok, Json} = file:read_file(FileName),
    decode_json(Json).

%%
%%
-spec maybe_parse_flow_file(FileName :: string() | binary()) ->
    {ok, Data :: json:decode_value()} | {error, Reason :: atom()}.
maybe_parse_flow_file(FileName) ->
    case file:read_file(FileName) of
        {ok, Content} ->
            try
                {ok, decode_json(Content)}
            catch
                _ ->
                    {error, not_valid_json}
            end;
        _ ->
            {error, no_file_found}
    end.

%%
%%
append_tab_name_to_filename(Ary, FileName) ->
    append_tab_name_to_filename(
        Ary,
        FileName,
        maps:find(<<"z">>, lists:nth(2, Ary))
    ).
append_tab_name_to_filename([], FileName, {ok, TabId}) ->
    {TabId, FileName};
append_tab_name_to_filename(
    [
        #{<<"id">> := Id, <<"type">> := <<"tab">>, <<"label">> := V}
        | _MoreNodeDefs
    ],
    _FileName,
    {ok, TabId}
) ->
    {Id, binary_to_list(jstr("~s (~s)", [V, TabId]))};
append_tab_name_to_filename(
    [_NodeDef | MoreNodeDefs],
    FileName,
    {ok, TabId}
) ->
    append_tab_name_to_filename(MoreNodeDefs, FileName, {ok, TabId}).

%%
%%
get_pending_envvar([]) ->
    false;
get_pending_envvar(
    [#{<<"value">> := V, <<"name">> := <<"ERED_PENDING">>} | _T]
) ->
    is_true(V);
get_pending_envvar([_H | T]) ->
    get_pending_envvar(T).

is_test_case_pending(Ary) ->
    get_pending_envvar(find_tab_env_ary(Ary)).

%%
%%
get_node_red_only_envvar([]) ->
    false;
get_node_red_only_envvar(
    [#{<<"value">> := V, <<"name">> := <<"NODE_RED_ONLY">>} | _T]
) ->
    is_true(V);
get_node_red_only_envvar([_H | T]) ->
    get_node_red_only_envvar(T).

is_test_case_not_supported(Ary) ->
    get_node_red_only_envvar(find_tab_env_ary(Ary)).

%%
%%
keep_running([]) ->
    false;
keep_running([#{<<"value">> := V, <<"name">> := <<"ERED_KEEPRUNNING">>} | _T]) ->
    is_true(V);
keep_running([_H | T]) ->
    keep_running(T).

should_keep_flow_running(Ary) ->
    keep_running(find_tab_env_ary(Ary)).

%%
%%
obtain_initial_flow_context([]) ->
    undefined;
obtain_initial_flow_context(
    [#{<<"value">> := V, <<"name">> := <<"InitialFlowContext">>} | _T]
) ->
    try
        decode_json(V)
    catch
        _E:_M:_S ->
            undefined
    end;
obtain_initial_flow_context([_H | T]) ->
    initial_flow_context(T).
%%
-spec initial_flow_context(
    FlowDef :: list()
) -> {ok, TupleList :: list()} | undefined.
initial_flow_context(Ary) ->
    case obtain_initial_flow_context(find_tab_env_ary(Ary)) of
        undefined ->
            undefined;
        HashMap ->
            {ok, maps:to_list(HashMap)}
    end.

%%
%% these are test flows that are ignored as eunit tests because they are
%% - at the time of writing - too annoying to test and secondly get tested
%% in the flow editor whenn all tests are run.
%%
%% Hence these test flows are not pending, they are "flow editor only tests"
not_eunit_test([]) ->
    false;
not_eunit_test([#{<<"value">> := V, <<"name">> := <<"ERED_NOT_EUNIT">>} | _T]) ->
    is_true(V);
not_eunit_test([_H | T]) ->
    not_eunit_test(T).

%%
%%
ignore_as_eunit_test(Ary) ->
    not_eunit_test(find_tab_env_ary(Ary)).

%%
%%
is_true(<<"true">>) -> true;
is_true(<<"TRUE">>) -> true;
is_true(_) -> false.

%%
%%
disable_node_if_in_group([], ND) ->
    ND;
disable_node_if_in_group([GID | _Rest], #{<<"g">> := GID} = ND) ->
    ND#{<<"d">> => <<"true">>};
disable_node_if_in_group([_ | Rest], ND) ->
    disable_node_if_in_group(Rest, ND).

%%
%%
is_node_red_only([]) ->
    false;
is_node_red_only([
    #{
        <<"name">> := <<"NODE_RED_ONLY">>,
        <<"value">> := <<"true">>
    }
    | _Rest
]) ->
    true;
is_node_red_only([_ | Rest]) ->
    is_node_red_only(Rest).

%%
%% It is possible to define groups in tests that should only be executed
%% for either Node-RED or Erlang-Red. The nodes inside these groups are
%% then disabled before doing the test. This allows one test to define
%% two different outcomes depending on the platfom on which the test is being
%% executed. The alternative would be to duplicate tests and have separate
%% tests, testing the same things but slightly differently.
-spec disable_nodes_not_for_erlang_red(FlowDef :: [map()]) -> [map()].
disable_nodes_not_for_erlang_red(FlowDef) ->
    NodeRedOnlyGroups = [
        Id
     || #{
            <<"id">> := Id,
            <<"type">> := <<"group">>,
            <<"env">> := Env
        } <- FlowDef,
        is_node_red_only(Env)
    ],
    [disable_node_if_in_group(NodeRedOnlyGroups, ND) || ND <- FlowDef].
