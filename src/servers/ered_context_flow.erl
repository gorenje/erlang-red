-module(ered_context_flow).

-behaviour(gen_server).

-export([
    init/1,
    code_change/3,
    handle_call/3,
    handle_cast/2,
    handle_info/2,
    terminate/2,
    stop/0,
    start_link/0
]).

%%
%% Provide and interface for interacting with a flow context. A flow context
%% stores data for a flow. Flow stores are createdm, if they don't already
%% exist, on the first store attempt. If a store does not exist and something
%% is retrieved, then a not_found token is returned.
%%
-export([
    store/4,
    retrieve/3,
    delete/3,
    destroy/2,
    destroy/1,
    contents/2
]).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    {ok, #{}}.

%%
%% External API
%%
-spec store(
    WsName :: atom(),
    FlowId :: binary(),
    Var :: binary(),
    Value :: any()
) -> ok | not_found.
store(WsName, FlowId, Var, Value) when is_atom(WsName) ->
    gen_server:call(?MODULE, {store, WsName, FlowId, Var, Value}).

%%
-spec retrieve(
    WsName :: atom(),
    FlowId :: binary(),
    Name :: binary() | string() | atom()
) -> {ok, Value :: any()} | not_found.
retrieve(WsName, FlowId, Name) when is_atom(WsName), is_atom(Name) ->
    gen_server:call(?MODULE, {retrieve, WsName, FlowId, Name});
retrieve(WsName, FlowId, Name) when is_atom(WsName) ->
    case erl_attributeparser:attributes_to_array(Name) of
        {ok, Ary} when Ary =:= []; length(Ary) == 1 ->
            gen_server:call(?MODULE, {retrieve, WsName, FlowId, Name});
        {ok, [FirstProp | RestProp]} ->
            case
                gen_server:call(?MODULE, {retrieve, WsName, FlowId, FirstProp})
            of
                not_found ->
                    not_found;
                {ok, Value} when is_map(Value) ->
                    case ered_nested_maps:find({keylist, RestProp}, Value) of
                        {ok, PathValue, _Path} ->
                            {ok, PathValue};
                        _ ->
                            not_found
                    end;
                {ok, Value} ->
                    Value
            end;
        _ ->
            not_found
    end.

%%
-spec delete(
    WsName :: atom(),
    FlowId :: binary(),
    Name :: binary()
) -> ok | not_found.
delete(WsName, FlowId, Name) when is_atom(WsName) ->
    gen_server:call(?MODULE, {delete, WsName, FlowId, Name}).

%%
-spec destroy(
    WsName :: atom(),
    FlowId :: binary()
) -> ok.
destroy(WsName, FlowId) when is_atom(WsName) ->
    gen_server:call(?MODULE, {destroy, WsName, FlowId}).

%%
-spec destroy(
    WsName :: atom()
) -> ok.
destroy(WsName) when is_atom(WsName) ->
    gen_server:call(?MODULE, {destroy, WsName}).

%%
-spec contents(
    WsName :: atom(),
    FlowId :: binary()
) -> {ok, Contents :: list()} | not_found.
contents(WsName, FlowId) when is_atom(WsName) ->
    gen_server:call(?MODULE, {contents, WsName, FlowId}).

%%
%% GenServer inteface from here.
%%
handle_call({store, WsName, FlowId, VarName, Value}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, FlowId, State),
    ets:insert(Store, {VarName, Value}),
    {reply, ok, NewState};
%%
handle_call({retrieve, WsName, FlowId, VarName}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, FlowId, State),
    Resp =
        case ets:lookup(Store, VarName) of
            [{VarName, Value}] -> {ok, Value};
            [] -> not_found
        end,
    {reply, Resp, NewState};
%%
handle_call({delete, WsName, FlowId, VarName}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, FlowId, State),
    Resp =
        case ets:delete(Store, VarName) of
            true -> ok;
            _ -> not_found
        end,
    {reply, Resp, NewState};
%%
handle_call({destroy, WsName, FlowId}, _From, State) ->
    {ok, NewState} = delete_store(WsName, FlowId, State),
    {reply, ok, NewState};
handle_call({destroy, WsName}, _From, State) ->
    {ok, NewState} = delete_stores(WsName, State),
    {reply, ok, NewState};
%%
handle_call({contents, WsName, FlowId}, _From, State) ->
    case get_store(WsName, FlowId, State) of
        {ok, Store} ->
            {reply, {ok, ets:tab2list(Store)}, State};
        R ->
            {reply, R, State}
    end;
%%
handle_call(_Msg, _From, State) ->
    {reply, ok, State}.

%%
%%
handle_cast(stop, State) ->
    {stop, normal, State};
handle_cast(_Msg, Store) ->
    {noreply, Store}.

%%
%%
handle_info(_, State) ->
    {noreply, State}.

%%
%%
code_change(_OldVersion, ErrorStore, _Extra) ->
    {ok, ErrorStore}.

stop() ->
    gen_server:cast(?MODULE, stop).

%%
%%
terminate(_Event, _State) ->
    ok.

%%
%% Helpers
%%

new_ets_table() ->
    ets:new(ered_context_flow, [set, protected, {write_concurrency, true}]).

%%
-spec create_or_return_store(
    WsName :: atom(),
    FlowId :: binary(),
    State :: map()
) -> {ok, Store :: ets:table(), NewState :: map()}.
create_or_return_store(WsName, FlowId, State) ->
    case State of
        #{WsName := ListOfFlowContexts} ->
            case lists:keyfind(FlowId, 1, ListOfFlowContexts) of
                {FlowId, Store} ->
                    {ok, Store, State};
                false ->
                    Store = new_ets_table(),
                    State2 = State#{
                        WsName => [{FlowId, Store} | ListOfFlowContexts]
                    },
                    {ok, Store, State2}
            end;
        _ ->
            Store = new_ets_table(),
            State2 = State#{WsName => [{FlowId, Store}]},
            {ok, Store, State2}
    end.
%%
-spec delete_store(
    WsName :: atom(),
    FlowId :: binary(),
    State :: map()
) -> {ok, NewState :: map()}.
delete_store(WsName, FlowId, State) ->
    case State of
        #{WsName := ListOfFlowContexts} ->
            case lists:keyfind(FlowId, 1, ListOfFlowContexts) of
                {FlowId, Store} ->
                    ets:delete(Store),
                    case lists:keydelete(FlowId, 1, ListOfFlowContexts) of
                        [] ->
                            {ok, maps:remove(WsName, State)};
                        NewList ->
                            {ok, State#{WsName => NewList}}
                    end;
                false ->
                    {ok, State}
            end;
        _ ->
            {ok, State}
    end.
%%
-spec delete_stores(
    WsName :: atom(),
    State :: map()
) -> {ok, NewState :: map()}.
delete_stores(WsName, State) ->
    case State of
        #{WsName := ListOfFlowContexts} ->
            [ets:delete(Store) || {_FlowId, Store} <- ListOfFlowContexts],
            {ok, maps:remove(WsName, State)};
        false ->
            {ok, State}
    end.

%%
-spec get_store(
    WsName :: atom(),
    FlowId :: binary(),
    State :: map()
) -> {ok, Store :: ets:table()} | not_found.
get_store(WsName, FlowId, State) ->
    case State of
        #{WsName := ListOfFlowContexts} ->
            case lists:keyfind(FlowId, 1, ListOfFlowContexts) of
                {FlowId, Store} -> {ok, Store};
                false -> not_found
            end;
        _ ->
            not_found
    end.
