-module(ered_context_node).

-moduledoc """
Provide an interface for nodes to store context, i.e., state.

This service is part of the three serivces providing global, flow and node
contexts.
""".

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
    NodeId :: binary(),
    Var :: binary(),
    Value :: any()
) -> ok | not_found.
store(WsName, NodeId, Var, Value) when is_atom(WsName) ->
    gen_server:call(?MODULE, {store, WsName, NodeId, Var, Value}).

%%
-spec retrieve(
    WsName :: atom(),
    NodeId :: binary(),
    Name :: binary()
) -> {ok, Value :: any()} | not_found.
retrieve(WsName, NodeId, Name) when is_atom(WsName) ->
    gen_server:call(?MODULE, {retrieve, WsName, NodeId, Name}).

%%
-spec delete(
    WsName :: atom(),
    NodeId :: binary(),
    Name :: binary()
) -> ok | not_found.
delete(WsName, NodeId, Name) when is_atom(WsName) ->
    gen_server:call(?MODULE, {delete, WsName, NodeId, Name}).

%%
-spec destroy(
    WsName :: atom(),
    NodeId :: binary()
) -> ok.
destroy(WsName, NodeId) when is_atom(WsName) ->
    gen_server:call(?MODULE, {destroy, WsName, NodeId}).

%%
-spec destroy(
    WsName :: atom()
) -> ok.
destroy(WsName) when is_atom(WsName) ->
    gen_server:call(?MODULE, {destroy, WsName}).

%%
-spec contents(
    WsName :: atom(),
    NodeId :: binary()
) -> {ok, Contents :: list()} | not_found.
contents(WsName, NodeId) when is_atom(WsName) ->
    gen_server:call(?MODULE, {contents, WsName, NodeId}).

%%
%% GenServer inteface from here.
%%
handle_call({store, WsName, NodeId, VarName, Value}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, NodeId, State),
    ets:insert(Store, {VarName, Value}),
    {reply, ok, NewState};
%%
handle_call({retrieve, WsName, NodeId, VarName}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, NodeId, State),
    Resp =
        case ets:lookup(Store, VarName) of
            [{VarName, Value}] -> {ok, Value};
            [] -> not_found
        end,
    {reply, Resp, NewState};
%%
handle_call({delete, WsName, NodeId, VarName}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, NodeId, State),
    Resp =
        case ets:delete(Store, VarName) of
            true -> ok;
            _ -> not_found
        end,
    {reply, Resp, NewState};
%%
handle_call({destroy, WsName, NodeId}, _From, State) ->
    {ok, NewState} = delete_store(WsName, NodeId, State),
    {reply, ok, NewState};
handle_call({destroy, WsName}, _From, State) ->
    {ok, NewState} = delete_stores(WsName, State),
    {reply, ok, NewState};
%%
handle_call({contents, WsName, NodeId}, _From, State) ->
    case get_store(WsName, NodeId, State) of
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
    NodeId :: binary(),
    State :: map()
) -> {ok, Store :: ets:table(), NewState :: map()}.
create_or_return_store(WsName, NodeId, State) ->
    case State of
        #{WsName := ListOfNodeContexts} ->
            case lists:keyfind(NodeId, 1, ListOfNodeContexts) of
                {NodeId, Store} ->
                    {ok, Store, State};
                false ->
                    Store = new_ets_table(),
                    State2 = State#{
                        WsName => [{NodeId, Store} | ListOfNodeContexts]
                    },
                    {ok, Store, State2}
            end;
        _ ->
            Store = new_ets_table(),
            State2 = State#{WsName => [{NodeId, Store}]},
            {ok, Store, State2}
    end.
%%
-spec delete_store(
    WsName :: atom(),
    NodeId :: binary(),
    State :: map()
) -> {ok, NewState :: map()}.
delete_store(WsName, NodeId, State) ->
    case State of
        #{WsName := ListOfNodeContexts} ->
            case lists:keyfind(NodeId, 1, ListOfNodeContexts) of
                {NodeId, Store} ->
                    ets:delete(Store),
                    case lists:keydelete(NodeId, 1, ListOfNodeContexts) of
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
        #{WsName := ListOfNodeContexts} ->
            [ets:delete(Store) || {_NodeId, Store} <- ListOfNodeContexts],
            {ok, maps:remove(WsName, State)};
        false ->
            {ok, State}
    end.

%%
-spec get_store(
    WsName :: atom(),
    NodeId :: binary(),
    State :: map()
) -> {ok, Store :: ets:table()} | not_found.
get_store(WsName, NodeId, State) ->
    case State of
        #{WsName := ListOfNodeContexts} ->
            case lists:keyfind(NodeId, 1, ListOfNodeContexts) of
                {NodeId, Store} -> {ok, Store};
                false -> not_found
            end;
        _ ->
            not_found
    end.
