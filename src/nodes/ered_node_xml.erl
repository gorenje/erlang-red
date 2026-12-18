-module(ered_node_xml).

-include("ered_nodes.hrl").
-include_lib("xmerl/include/xmerl.hrl").

-behaviour(ered_node).

-export([start/2]).
-export([handle_msg/2]).
-export([handle_event/2]).

%%
%% XML node for converting between hashmaps <---> XML. If the payload is a
%% list or binary value, then it is assumed to be XML content and is converted
%% to a map(). If the payload is a map, the content is converted to an XML
%% representtion.
%%
%%   "type": "xml",
%%   "name": "",
%%   "property": "payload", <<--- which property on msg?
%%   "attr": "",  <<<--- "Property name for XML tag attributes"
%%   "chr": "", <<<---- "Property name for tag text content"
%%

-import(ered_nodes, [
    send_msg_to_connected_nodes/2
]).

-import(ered_messages, [
    any_to_atom/1,
    any_to_list/1,
    any_to_binary/1,
    get_prop/2
]).

-define(ExpectAttrs, #{
    <<"attr">> := <<"">>,
    <<"chr">> := <<"">>
}).

-define(Prolog,
    "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
).

start(?ExpectAttrs = NodeDef, _WsName) ->
    ered_node:start(
        NodeDef#{<<"attr">> => <<"$">>, <<"chr">> => <<"_">>},
        ?MODULE
    );
start(NodeDef, _WsName) ->
    ered_node:start(NodeDef, ?MODULE).

%%
%%
handle_event(_, NodeDef) ->
    NodeDef.

%%
%%
handle_msg({incoming, Msg}, #{<<"property">> := PropName} = NodeDef) ->
    Msg2 =
        case get_prop(PropName, Msg) of
            {ok, Value, _} ->
                Msg#{PropName => handle_payload(Value, Msg, NodeDef)};
            {undefined, _} ->
                Msg
        end,
    send_msg_to_connected_nodes(NodeDef, Msg2),
    {handled, NodeDef, Msg2};
handle_msg(_, NodeDef) ->
    {unhandled, NodeDef}.

%%
%% helpers
%%

%% handle playload does either XML generation if the value is a map
%% or it converts a list or binary to a map. Payload is assuemd to be XML
%% and convert to a map()
-spec handle_payload(
    Value :: map() | list() | binary(),
    Msg :: map(),
    NodeDef :: map()
) -> binary() | map().
handle_payload(
    Value,
    #{<<"options">> := #{<<"rootName">> := RootName}},
    _NodeDef
) when is_map(Value) ->
    TupleList = map_to_nested_tuple_list(Value),

    any_to_binary(
        lists:flatten(
            xmerl:export_simple(
                [{any_to_atom(RootName), TupleList}], xmerl_xml, [
                    {prolog, ?Prolog}
                ]
            )
        )
    );
handle_payload(Value, _Msg, _NodeDef) when is_map(Value) ->
    TupleList = map_to_nested_tuple_list(Value),

    %% A tuple list with only one entry does not require a root element.
    %% That is because valid XML needs a root element to group together
    %% individual key-value mappings.
    NewTupleList =
        case TupleList of
            [_OneElement | []] ->
                TupleList;
            _ ->
                [{'root', TupleList}]
        end,
    any_to_binary(
        lists:flatten(
            xmerl:export_simple(NewTupleList, xmerl_xml, [{prolog, ?Prolog}])
        )
    );
handle_payload(Value, Msg, NodeDef) when is_binary(Value) ->
    handle_payload(binary_to_list(Value), Msg, NodeDef);
handle_payload(Value, _Msg, NodeDef) when is_list(Value) ->
    {Root, _} = xmerl_scan:string(Value),
    root_element_to_map(Root, NodeDef).

%%
%% maps:to_list(..) does not work on nested maps, this does.
map_to_nested_tuple_list(Map) ->
    %% WARNING: this has to use atoms and risk atom exhaustion because
    %% WARNING: xmerl:export_simple uses atoms for tag names.
    Nested =
        fun
            F(K, V, Acc) when is_map(V) ->
                [{any_to_atom(K), maps:fold(F, [], V)} | Acc];
            F(K, V, Acc) ->
                [{any_to_atom(K), [any_to_list(V)]} | Acc]
        end,
    lists:reverse(maps:fold(Nested, [], Map)).

%%
%% Top-level element is slightly different to the other elements.
%% Sub-elements wrap their next and sub-elements in extra lists, the
%% top element does not do that.
root_element_to_map(
    #xmlElement{name = Name} = XmlElem,
    #{<<"chr">> := TextName} = NodeDef
) ->
    case extract_xml_attrs_text_elems(XmlElem, NodeDef) of
        [empty, {empty, Text}, empty] ->
            #{Name => list_to_binary(lists:flatten(Text))};
        [empty, Txt, empty] ->
            #{Name => maps:get(TextName, Txt)};
        RVal ->
            #{
                Name => lists:foldr(
                    fun
                        ({empty, _}, Acc) -> Acc;
                        (empty, Acc) -> Acc;
                        (V, Acc) -> maps:merge(V, Acc)
                    end,
                    #{},
                    RVal
                )
            }
    end.

%%
%%
element_map_the_rest(
    #xmlElement{name = Name} = XmlElem,
    #{<<"chr">> := TextName} = NodeDef
) ->
    case extract_xml_attrs_text_elems(XmlElem, NodeDef) of
        [empty, {empty, Text}, empty] ->
            #{Name => list_to_binary(lists:flatten(Text))};
        [empty, Txt, empty] ->
            #{Name => [maps:get(TextName, Txt)]};
        RVal ->
            #{
                Name => [
                    lists:foldr(
                        fun
                            ({empty, _}, Acc) -> Acc;
                            (empty, Acc) -> Acc;
                            (V, Acc) -> maps:merge(V, Acc)
                        end,
                        #{},
                        RVal
                    )
                ]
            }
    end.

%%
%% Massage the attributes, text and sub-elemnts into an array of maps.
extract_xml_attrs_text_elems(
    #xmlElement{attributes = Attrs, content = Content},
    #{<<"attr">> := AttrName, <<"chr">> := TextName} = NodeDef
) ->
    Children = [
        element_map_the_rest(E, NodeDef)
     || E = #xmlElement{} <- Content
    ],

    Text = [E#xmlText.value || E = #xmlText{} <- Content],

    AttrList = [
        {
            any_to_binary(A#xmlAttribute.name),
            any_to_binary(A#xmlAttribute.value)
        }
     || A <- Attrs
    ],

    [
        case Children of
            [] ->
                empty;
            _ ->
                lists:foldr(
                    fun(V, Acc) -> maps:merge(V, Acc) end,
                    #{},
                    Children
                )
        end,
        case Text of
            [] ->
                {empty, Text};
            _ ->
                case string:trim(lists:flatten(Text)) of
                    "" ->
                        {empty, Text};
                    _ ->
                        #{TextName => list_to_binary(lists:flatten(Text))}
                end
        end,
        case AttrList of
            [] ->
                empty;
            _ ->
                #{AttrName => maps:from_list(AttrList)}
        end
    ].
