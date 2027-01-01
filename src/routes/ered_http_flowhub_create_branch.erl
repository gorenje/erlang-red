-module(ered_http_flowhub_create_branch).

-behaviour(cowboy_rest).

-export([
    init/2,
    allowed_methods/2,
    content_types_provided/2,
    content_types_accepted/2,
    handle_post_request/2,
    format_error/2
]).

init(Req, State) ->
    {cowboy_rest, Req, State}.

allowed_methods(Req, State) ->
    {[<<"POST">>], Req, State}.

content_types_provided(Req, State) ->
    {[{{<<"application">>, <<"json">>, '*'}, handle_post_request}], Req, State}.

content_types_accepted(Req, State) ->
    {
        [{{<<"application">>, <<"json">>, '*'}, handle_post_request}],
        Req,
        State
    }.

handle_post_request(Req, State) ->
    {ok, Body, Req2} = ered_http_utils:read_body(Req, <<"">>),

    SubmitData = json:decode(Body),

    {Token, BranchName} =
        case SubmitData of
            #{
                <<"token">> := Tkn,
                <<"branchname">> := BrnchName
            } ->
                {Tkn, BrnchName};
            _ ->
                io:format("Missing config in: ~p~n", [SubmitData]),
                {<<"">>, <<"">>}
        end,

    {HostName, Token2} =
        ered_http_utils:flowhub_hostname_from_token(Token),

    PostBody = #{
        <<"branchname">> => BranchName
    },

    ResponseBody =
        case
            httpc:request(
                post,
                {
                    list_to_binary(
                        io_lib:format("~s/v1/createbranch", [HostName])
                    ),
                    [
                        {"FlowHub-API-Version", "Redeel"},
                        {"X-FHB-TOKEN", Token2}
                    ],
                    "application/json; charset=utf-8",
                    ered_messages:encode_json(PostBody)
                },
                [{timeout, 25000}, {ssl, [{verify, verify_none}]}],
                []
            )
        of
            {ok, {_StatusLine, _Hdrs, RespBody}} ->
                RespBody;
            Res ->
                io:format("Error in ~p: ~p~n", [?MODULE, Res]),
                <<"{ \"status\": \"error\", \"msg\": \"nope\" }">>
        end,

    Resp = cowboy_req:set_resp_body(ResponseBody, Req2),
    {true, Resp, State}.

format_error(Reason, Req) ->
    {
        [
            {<<"error">>, <<"bad_request">>},
            {<<"reason">>, Reason}
        ],
        Req
    }.
