-module(ered_http_nodered_context_handler).

%%
%% Provide the API endpoint for the context data sidebar.
%%
-behaviour(cowboy_rest).

-export([
    init/2,
    allowed_methods/2,
    handle_get_response/2,
    delete_resource/2,
    content_types_provided/2,
    format_error/2
]).

-import(ered_nodered_comm, [
    websocket_name_from_request/1
]).

-import(ered_messages, [
    encode_json/1
]).

%% This is returned if the resource is refreshed but has been deleted, i.e.
%% is gone.
-define(Undefined, <<"{\"msg\":\"(undefined)\",\"format\":\"undefined\"}">>).

init(Req, State) ->
    {cowboy_rest, Req, State}.

allowed_methods(Req, State) ->
    {[<<"GET">>, <<"DELETE">>], Req, State}.

content_types_provided(Req, State) ->
    {[{{<<"application">>, <<"json">>, '*'}, handle_get_response}], Req, State}.

%%
%% There are two get requests - one for a refresh and one for a get all
%% context. The refresh is either for global, flow or node.
%%
handle_get_response(Req, State) ->
    Details = [
        cowboy_req:binding(nodeid, Req),
        cowboy_req:binding(flowid, Req),
        cowboy_req:binding(paraname, Req)
    ],
    WsName = websocket_name_from_request(Req),

    Resp =
        case Details of
            [undefined, undefined, undefined] ->
                contents_to_json(ered_context_global:contents(WsName));
            [undefined, undefined, Paraname] ->
                case ered_context_global:retrieve(WsName, Paraname) of
                    not_found ->
                        ?Undefined;
                    {ok, Value} ->
                        R = #{
                            <<"msg">> => Value,
                            <<"format">> => format_for_value(Value)
                        },
                        list_to_binary(encode_json(R))
                end;
            [NodeId, undefined, undefined] when NodeId =/= undefined ->
                contents_to_json(ered_context_node:contents(WsName, NodeId));
            [NodeId, undefined, Paraname] when
                NodeId =/= undefined, Paraname =/= undefined
            ->
                case ered_context_node:retrieve(WsName, NodeId, Paraname) of
                    not_found ->
                        ?Undefined;
                    {ok, Value} ->
                        R = #{
                            <<"msg">> => Value,
                            <<"format">> => format_for_value(Value)
                        },
                        list_to_binary(encode_json(R))
                end;
            [undefined, FlowId, undefined] when FlowId =/= undefined ->
                contents_to_json(ered_context_flow:contents(WsName, FlowId));
            [undefined, FlowId, Paraname] when FlowId =/= undefined ->
                case ered_context_flow:retrieve(WsName, FlowId, Paraname) of
                    not_found ->
                        ?Undefined;
                    {ok, Value} ->
                        R = #{
                            <<"msg">> => Value,
                            <<"format">> => format_for_value(Value)
                        },
                        list_to_binary(encode_json(R))
                end;
            _ ->
                <<"{}">>
        end,

    {Resp, Req, State}.

delete_resource(Req, State) ->
    WsName = websocket_name_from_request(Req),

    Details = [
        cowboy_req:binding(nodeid, Req),
        cowboy_req:binding(flowid, Req),
        cowboy_req:binding(paraname, Req)
    ],

    Resp =
        case Details of
            [undefined, undefined, Paraname] when Paraname =/= undefined ->
                case ered_context_global:delete(WsName, Paraname) of
                    not_found ->
                        false;
                    _ ->
                        true
                end;
            [NodeId, undefined, undefined] when NodeId =/= undefined ->
                false;
            [NodeId, undefined, Paraname] when
                NodeId =/= undefined, Paraname =/= undefined
            ->
                case ered_context_node:delete(WsName, NodeId, Paraname) of
                    not_found ->
                        false;
                    _ ->
                        true
                end;
            [undefined, FlowId, Paraname] when
                FlowId =/= undefined, Paraname =/= undefined
            ->
                case ered_context_flow:delete(WsName, FlowId, Paraname) of
                    not_found ->
                        false;
                    _ ->
                        true
                end;
            _ ->
                false
        end,

    {Resp, Req, State}.

format_error(Reason, Req) ->
    {
        [
            {<<"error">>, <<"bad_request">>},
            {<<"reason">>, Reason}
        ],
        Req
    }.

%%
%% Helpers
%%
format_for_value(V) when is_list(V) ->
    list_to_binary(io_lib:format("array[~p]", [length(V)]));
format_for_value(V) when is_binary(V) ->
    list_to_binary(io_lib:format("array[~p]", [byte_size(V)]));
format_for_value(V) when is_map(V) ->
    <<"Object">>;
format_for_value(V) when is_boolean(V) ->
    <<"boolean">>;
format_for_value(V) when is_number(V) ->
    <<"number">>;
format_for_value(_) ->
    <<"string">>.

contents_to_json({ok, KeyTupleList}) ->
    list_to_binary(
        encode_json(#{
            <<"memory">> => maps:from_list([
                {VarName, #{
                    <<"msg">> => any_to_binary(Value, format_for_value(Value)),
                    <<"format">> => format_for_value(Value)
                }}
             || {VarName, Value} <- KeyTupleList
            ])
        })
    );
contents_to_json(_) ->
    <<"{}">>.

%%
%% Similar function lives in ered_messages.erl - this has modifications that
%% I don't want to apply globally. This assumes that the values are going to
%% be displayed in the sidebar.
any_to_list(V) when is_map(V) ->
    any_to_list(json:encode(V));
any_to_list(V) when is_atom(V) ->
    erlang:atom_to_list(V);
any_to_list(V) when is_list(V) ->
    V;
any_to_list(V) when is_integer(V) ->
    integer_to_list(V);
any_to_list(V) when is_number(V) ->
    float_to_list(V, [{decimals, 5}]);
any_to_list(V) ->
    V.

%%
any_to_binary(V, <<"Object">>) ->
    V;
any_to_binary(V, <<"array", _Re/bytes>>) ->
    V;
any_to_binary(V, _) ->
    any_to_binary(V).

%%
any_to_binary(V) when is_binary(V) ->
    binary_to_list(V);
any_to_binary(V) ->
    list_to_binary(any_to_list(V)).
