-module(ered_jsonata_compiler).

-include("ered_nodes.hrl").

-export([
    compile_stanzas/1,
    find_function_for_stanza/2,
    add_context_provider/2
]).

%%
%% Collection of helpers for compiling JSONata stanzas before they
%% are executed.
%%
compile_stanzas(JSONataStanzas) ->
    compile_stanzas(JSONataStanzas, #{}, []).

compile_stanzas([], Cache, Errors) ->
    {Errors, Cache};
compile_stanzas([JSONata | Rest], Cache, Errors) ->
    case erlang_red_jsonata:compile_to_function(JSONata) of
        {ok, Func} ->
            compile_stanzas(
                Rest,
                Cache#{
                    %% MD5 because a) small set of stanzas, b) each node
                    %% maintains its own list, this is not a global collection.
                    crypto:hash(md5, JSONata) => Func
                },
                Errors
            );
        R ->
            compile_stanzas(Rest, Cache, [R | Errors])
    end.
%%
%%
find_function_for_stanza(JSONata, Cache) ->
    Hash = crypto:hash(md5, JSONata),
    case maps:find(Hash, Cache) of
        {ok, Func} ->
            Func;
        _ ->
            {ok, Func2} = erlang_red_jsonata:compile_to_function(JSONata),
            Func2
    end.
%%
%%
add_context_provider(Msg, NodeDef) when is_map(NodeDef) ->
    #{?GetFlowId} = NodeDef,
    add_context_provider(Msg, FlowId);
add_context_provider(#{?GetWsName} = Msg, FlowId) when is_binary(FlowId) ->
    HndlResp = fun
        (not_found, Name) when is_binary(Name) ->
            {unbound_context_key, Name};
        (not_found, Name) when is_list(Name) ->
            {unbound_context_key, list_to_binary(Name)};
        (not_found, Name) ->
            {unbound_context_key, Name};
        ({ok, V}, _) ->
            V
    end,

    FlowFindByEitherListOrBinary = fun
        (Name) when is_list(Name) ->
            HndlResp(
                ered_context_flow:retrieve(
                    WsName, FlowId, list_to_binary(Name)
                ),
                Name
            );
        (Name) when is_binary(Name) ->
            HndlResp(
                ered_context_flow:retrieve(
                    WsName, FlowId, binary_to_list(Name)
                ),
                Name
            )
    end,

    GlobalFindByEitherListOrBinary = fun
        (Name) when is_list(Name) ->
            HndlResp(
                ered_context_global:retrieve(WsName, list_to_binary(Name)),
                Name
            );
        (Name) when is_binary(Name) ->
            HndlResp(
                ered_context_global:retrieve(WsName, binary_to_list(Name)),
                Name
            )
    end,

    CtP =
        fun
            %% memory is the only acceptable context store.
            CP(Src, {two_args, Name, CtxName}) when
                CtxName =:= <<"memory">>; CtxName =:= "memory"
            ->
                CP(Src, {one_arg, Name});
            CP(global, {two_args, _Name, _CtxName}) ->
                erlang:error(jsonata_unsupported, [
                    {<<"$globalContext">>, "context store can only be 'memory'"}
                ]);
            CP(flow, {two_args, _Name, _CtxName}) ->
                erlang:error(jsonata_unsupported, [
                    {<<"$flowContext">>, "context store can only be 'memory'"}
                ]);
            CP(flow, {one_arg, Name}) ->
                case ered_context_flow:retrieve(WsName, FlowId, Name) of
                    not_found ->
                        FlowFindByEitherListOrBinary(Name);
                    {ok, V} ->
                        V
                end;
            CP(global, {one_arg, Name}) ->
                case ered_context_global:retrieve(WsName, Name) of
                    not_found ->
                        GlobalFindByEitherListOrBinary(Name);
                    {ok, V} ->
                        V
                end
        end,
    Msg#{'__context_provider' => CtP}.
