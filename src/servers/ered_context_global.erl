-module(ered_context_global).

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
%% Provide and interface for interacting with a global context. A global
%% context stores data for a global and is scoped on the Websocket name.
%%
%% The store for a websocket is created when the first store happens.
%%
-export([
    store/3,
    retrieve/2,
    delete/2,
    destroy/1,
    contents/1
]).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

init([]) ->
    {ok, #{}}.

%%
%%
-spec store(
    WsName :: atom(),
    Var :: binary(),
    Value :: any()
) -> ok | not_found.
store(WsName, Var, Value) when is_atom(WsName) ->
    gen_server:call(?MODULE, {store, WsName, Var, Value}).

%%
-spec retrieve(
    WsName :: atom(),
    Name :: binary() | string() | atom()
) -> {ok, Value :: any()} | not_found.
retrieve(WsName, Name) when is_atom(WsName), is_atom(Name) ->
    gen_server:call(?MODULE, {retrieve, WsName, Name});
retrieve(WsName, Name) when is_atom(WsName) ->
    case erl_attributeparser:attributes_to_array(Name) of
        {ok, Ary} when Ary =:= []; length(Ary) == 1 ->
            gen_server:call(?MODULE, {retrieve, WsName, Name});
        {ok, [FirstProp | RestProp]} ->
            case gen_server:call(?MODULE, {retrieve, WsName, FirstProp}) of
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
    Name :: binary()
) -> ok | not_found.
delete(WsName, Name) when is_atom(WsName) ->
    gen_server:call(?MODULE, {delete, WsName, Name}).

%%
-spec destroy(
    WsName :: atom()
) -> ok.
destroy(WsName) when is_atom(WsName) ->
    gen_server:call(?MODULE, {destroy, WsName}).

%%
-spec contents(
    WsName :: atom()
) -> {ok, Contents :: list()} | not_found.
contents(WsName) when is_atom(WsName) ->
    gen_server:call(?MODULE, {contents, WsName}).

%%
%%
%%
handle_call({store, WsName, VarName, Value}, _From, State) ->
    {ok, Store, NewState} = create_or_return_store(WsName, State),
    ets:insert(Store, {VarName, Value}),
    {reply, ok, NewState};
%%
handle_call({retrieve, WsName, VarName}, _From, State) ->
    Resp =
        case get_store(WsName, State) of
            not_found ->
                not_found;
            {ok, Store} ->
                case ets:lookup(Store, VarName) of
                    [{VarName, Value}] -> {ok, Value};
                    [] -> not_found
                end
        end,
    {reply, Resp, State};
%%
handle_call({delete, WsName, VarName}, _From, State) ->
    Resp =
        case get_store(WsName, State) of
            not_found ->
                not_found;
            {ok, Store} ->
                case ets:delete(Store, VarName) of
                    true -> ok;
                    _ -> not_found
                end
        end,
    {reply, Resp, State};
%%
handle_call({destroy, WsName}, _From, State) ->
    {ok, NewState} = delete_store(WsName, State),
    {reply, ok, NewState};
%%
handle_call({contents, WsName}, _From, State) ->
    Resp =
        case get_store(WsName, State) of
            not_found ->
                not_found;
            {ok, Store} ->
                {ok, ets:tab2list(Store)}
        end,
    {reply, Resp, State};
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
-spec create_or_return_store(
    WsName :: atom(),
    State :: map()
) -> {ok, Store :: ets:table(), NewState :: map()}.
create_or_return_store(WsName, State) ->
    case State of
        #{WsName := Store} ->
            {ok, Store, State};
        _ ->
            Store = ets:new(
                ered_context_flow,
                [set, protected, {write_concurrency, true}]
            ),
            {ok, Store, State#{WsName => Store}}
    end.

-spec get_store(
    WsName :: atom(),
    State :: map()
) -> {ok, Store :: ets:table()} | not_found.
get_store(WsName, State) ->
    case State of
        #{WsName := Store} ->
            {ok, Store};
        _ ->
            not_found
    end.

-spec delete_store(
    WsName :: atom(),
    State :: map()
) -> {ok, NewState :: map()}.
delete_store(WsName, State) ->
    case State of
        #{WsName := Store} ->
            ets:delete(Store),
            {ok, maps:remove(WsName, State)};
        _ ->
            {ok, State}
    end.
