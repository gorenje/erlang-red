window.ErlangRED = (function(){
    let customDropHandler = async (event) => {
        /* because this handler is assigned to multiple elements, the same event
           may be handled multiple times. Prevent that. */
        if ( window.ddEvents.map(d => d.timeStamp).includes(event.timeStamp)) { return }
        window.ddEvents = [event].concat(window.ddEvents)
        window.ddEvents.length = 10

        if ( !event.originalEvent || !event.originalEvent.dataTransfer) { return }

        let itemPtr = event.originalEvent.dataTransfer.items
        let itemCount = itemPtr.length

        let stringKindsStoredForLater = {}
        let isThisABookmarkImport = false
        const bookmarkTypes = [
            "text/x-moz-place",
            "text/x-moz-url",
            "text/uri-list"
        ]

        let importNewNodes = (nde) => {
            return RED.view.importNodes(Array.isArray(nde) ? nde : [nde])
        }

        let handleSearchResult = (data) => {
            try {
                let nodeId = data.content.match(/><div class="red-ui-search-result-node-id">([^<]+)<\/div>/)[1];

                if (nodeId) {
                    let node = RED.nodes.node(nodeId);
                    if (node && (node.type != "tab" && node.type != "group")) {
                        RED.view.importNodes(
                            RED.nodes.convertNode(node), {
                                generateIds: true,
                                generateDefaultNames: false,
                                touchImport: false
                        })
                        return true
                    }
                }
            } catch(e) {}
            return false
        }

        let storeStringKind = async (itm, evnt) => {
            return new Promise((resolve, reject) => {
                itm.getAsString((content) => {
                    isThisABookmarkImport = isThisABookmarkImport || bookmarkTypes.indexOf(itm.type) > -1

                    let data = {
                        type: itm.type,
                        content: content,
                        event: evnt,
                        lines: (content || "").split("\n").filter(d => !!d)
                    };

                    (stringKindsStoredForLater[data.type] ||= []).push(data);
                    stringKindsStoredForLater[data.type].sort((a, b) => a.lines.length > b.lines.length ? -1 : 1)

                    resolve()
                })
            })
        }

        for (let idx = 0; idx < itemCount; idx++) {
            let itm = itemPtr[idx]

            if (itm.kind == "file" && event.originalEvent && event.originalEvent.dataTransfer) {
                /* ignore */
            } else if (itm.kind == "string") {
                // we do this because a bookmark has - up to - three different items
                // representing the same URL. What we do is filter by url and only
                // import that URL once. I.e. dragging and dropping a bookmark into
                // Node-RED will - potentially - generate 5 (in Firefox) items of types:
                //   - text/uri-list
                //   - text/x-moz-url
                //   - text/plain
                //   - text/html
                //   - text/x-moz-place
                // Potentially there are more.
                await storeStringKind(itm, event.originalEvent)
            } else {
                console.log(`Ignoring unsupported drag&drop kind: '${itm.kind}'`)
                RED.notify(`Dropped item kind "${itm.kind}" is not supported.`, { type: "warning" })
            }
        }

        if (isThisABookmarkImport) {
            if ("text/html" in stringKindsStoredForLater &&
                stringKindsStoredForLater["text/html"][0].content.match(/red-ui-search-result-node-id/) &&
                handleSearchResult(stringKindsStoredForLater["text/html"][0]) ) {
                // done but do something
                1 == 1
            } else if ("text/x-moz-place" in stringKindsStoredForLater) {
                /* ignore */
            } else if ("text/x-moz-url" in stringKindsStoredForLater) {
                /* ignore */
            } else if ("text/uri-list" in stringKindsStoredForLater) {
                /* ignore */
            }
        }
    }

    function defineCustomDropHandler() {
        if ($('#red-ui-drop-target').length > 0) {
            $('#red-ui-drop-target').on("drop", customDropHandler)

            /* this prevents drops from leaving the editor and opening new pages */
            $(window).on("dragover", (e) => { e.preventDefault()})
            $(document).on("dragover", (e) => { e.preventDefault() })

            $(window).on("drop", customDropHandler)
            $(document).on("drop", (e) => { e.preventDefault() })
        } else {
            setTimeout(defineCustomDropHandler, 300)
        }
    }

    function capturePreFlightAjaxCalls() {

        function hostForToken(token) {
            if (token && token.startsWith("local://")) {
                return token.replace(/^local:\/\//, "").split("?")[0]
            } else {
                return "https://api.flowhub.org/"
            }
        }

        function compareFlows(msg) {
          var oldFlowRevision = {};
          var newFlowRevision = {};

          for (var idx = 0; idx < msg.payload.length; idx++) {
            oldFlowRevision[msg.payload[idx].id] = msg.payload[idx]
          }

          for (var idx = 0; idx < msg.new_flowdata.length; idx++) {
            newFlowRevision[msg.new_flowdata[idx].id] = msg.new_flowdata[idx]
          }

          var changes = []

          /* nodes that have been deleted */
          for (var idx = 0; idx < msg.payload.length; idx++) {
            var oldObj = msg.payload[idx];

            if (!newFlowRevision[oldObj.id]) {
              changes.push({
                type: "deleted",
                id: oldObj.id,
                oldObj: oldObj,
                newObj: undefined
              })
            }
          }

          for (var idx = 0; idx < msg.new_flowdata.length; idx++) {
            var newObj = msg.new_flowdata[idx];
            var oldObj = oldFlowRevision[newObj.id];

            if (!oldObj) {
              changes.push({
                type: "added",
                id: newObj.id,
                oldObj: undefined,
                newObj: newObj
              })
            } else {
              if (JSON.stringify(oldObj) != JSON.stringify(newObj)) {
                changes.push({
                  type: "changed",
                  id: newObj.id,
                  oldObj: oldObj,
                  newObj: newObj
                })
              }
            }
          }

          return changes;
        }


        $.ajaxPrefilter(function( options, originalOptions, jqXHR ) {
            let mth = undefined;

            // tnis is a request to install new nodes, let it hit the backend
            // even though it wil fail.
            if (options.url == "nodes/nodes.json" && options.type == "POST") {
                options.url = "node-install-not-supported.json"
            }

            // this alters the example flows so that they can be handled
            // by the webserver via a static collection.
            if (options.url == "library/examples/flows/") {
               options.url += "index.json"
            } else if (options.url.startsWith("library/examples/flows") &&
                       options.url.endsWith("/")) {
               options.url += "index.json"
            }

            // Encode the original flow data into a base64 string. Why?
            // To preserve object key ordering in the backend. Erlangs json:decode
            // has the feature of ordering keys alphabetically, JS does not
            // and unfortunately neither does the backend of FlowHub.
            // So to maintain the original key ordering as found here, we
            // avoid decoding the JSON until it reaches the FlowHub backend.
            mth = options.url.match(/^FlowHubPush/i)
            let isDiff = options.url.match(/^FlowHubDiff$/i)
            if (mth || isDiff) {
                // https://developer.mozilla.org/en-US/docs/Glossary/Base64#the_unicode_problem
                function bytesToBase64(bytes) {
                    const binString = String.fromCodePoint(...bytes);
                    return btoa(binString);
                }

                let dd = JSON.parse(options.data)
                dd.c64fd = bytesToBase64(new TextEncoder().encode(
                    JSON.stringify(dd.flowdata)
                ))
                options.data = JSON.stringify(dd)
            }

            // handle the FlowCompare functionality locally since we store
            // the flow data on deploy - extract what is being compared from there.
            mth = options.url.match(/^FlowCompareCfg/i)
            if ( mth ) {
                var data = JSON.parse( options.data )
                var lcl = JSON.parse( RED.settings.getLocal("flowdata"))

                var lclnodes = []
                lcl.flows.forEach( nde => {
                    if ( nde.id == data.flowid || nde.z == data.flowid ) {
                        lclnodes.push(nde)
                    }
                })

                options.success({
                    "status": "ok",
                    "flowid": data.flowid,
                    "nodes": lclnodes,
                    "changes": compareFlows({
                        payload: lclnodes,
                        new_flowdata: data.flowdata
                    })
                })

                jqXHR.abort();
            }

            // Message tracer add websocket name to the request
            mth = options.url.match(/^MsgTracer/i)
            if ( mth ) {
               let hsh = JSON.parse(options.data)
               hsh["wsname"] = document.cookie.split("=")[1]
               options.data = JSON.stringify(hsh)
            }
        })
    }


    function addErlangToMonaco() {
        function add_erlang_to_monaco() {
            // add Erlang support to monaco
            monaco.languages.register({id: 'erlang'})

            // this code is taken from
            //  ==> https://github.com/brijeshb42/monaco-ace-tokenizer/blob/06c32f4f1aa0938a965813937aed83c91453860f/src/languages.js#L5-L53
            // and updated for monaco 0.55.1
            //
            // the $rules are defined in
            //    https://github.com/brijeshb42/monaco-ace-tokenizer/blob/06c32f4f1aa0938a965813937aed83c91453860f/src/ace/definitions/erlang.js
            let tokenizer = new MonacoAceTokenizer.Tokenizer(
                (new MonacoAceTokenizer.erlangDefinition.default)["$rules"]
            )

            class State {
                constructor(state) {
                    this.state = state;
                }

                equals(other) {
                    return (other === this || other.state === this.state);
                }

                clone() {
                    return new State(this.state);
                }
            }

            monaco.languages.setTokensProvider("erlang", {
                getInitialState() {
                    return new State('');
                },
                tokenize(line, startState) {
                    const { tokens, state } = tokenizer.getLineTokens(line, startState.state);

                    let offset = 0;

                    const monacoTokens = tokens.map((token) => {
                        const tok = {
                            startIndex: offset,
                            scopes: token.type,
                        };

                        offset += token.value.length;

                        return tok;
                    });

                    return {
                        endState: new State(state),
                        tokens: monacoTokens,
                    };
                }
            });

            // Documentation found at
            //      https://microsoft.github.io/monaco-editor/typedoc/interfaces/editor_editor_api.languages.LanguageConfiguration.html
            monaco.languages.setLanguageConfiguration("erlang", {
                docComment: { open: "\"\"\"", close: "\"\"\"" },
                brackets: [ ["{","}"], ["(",")"], ["<<", ">>"] ],
                colorizedBracketPairs: [ ["{","}"], ["(",")"] ],
                comments: {
                    blockComment: null,
                    lineComment: {
                        comment: "%",
                        noIndent: false
                    }
                },
	            indentationRules: {
	            },

                "autoClosingPairs": [
                    { open: "\"\"\"", close: "\n\"\"\"" },
                    { open: "<<", close: ">>" },
                  {
                    "open": "{",
                    "close": "}"
                  },
                  {
                    "open": "[",
                    "close": "]"
                  },
                  {
                    "open": "(",
                    "close": ")"
                  },
                  {
                    "open": "\"",
                    "close": "\"",
                    "notIn": ['string', 'comment']

                  },
                  {
                    "open": "'",
                    "close": "'",
                    "notIn": ['string', 'comment']
                  }
                ],
                // symbols that can be used to surround a selection
                "surroundingPairs": [
                    /* { open: "\"\"\"", close: "\"\"\"" },
                     * { open: "<<", close: ">>" }, */
                  {
                    "open": "{",
                    "close": "}"
                  },
                  {
                    "open": "[",
                    "close": "]"
                  },
                  {
                    "open": "(",
                    "close": ")"
                  },
                  {
                    "open": "\"",
                    "close": "\""
                  },
                  {
                    "open": "'",
                    "close": "'"
                  }
                ]
            });
        }

        let waitForMonaco = () => {
            if (typeof(window.monaco) == undefined) {
                setTimeout(waitForMonaco, 300)
            } else {
                add_erlang_to_monaco()
            }
        }
        setTimeout(waitForMonaco, 300)
    }


    function setupDocumentationalLinks() {
        window.handleSearch = (term) => {
            RED.search.show(term)
            $('.red-ui-flow-annotation-popover').hide()
        };
        window.handleShowThing = (ndeId) => {
            RED.view.reveal(ndeId, true);
            $('.red-ui-flow-annotation-popover').hide();
            return false;
        };

        window.handleEditNode = (ndeId) => {
            RED.view.reveal(ndeId, true)
            setTimeout(() => { RED.editor.edit(RED.nodes.node(ndeId)) }, 100)
            $('.red-ui-flow-annotation-popover').hide()
        }
        window.handleEditGroup = (ndeId) => {
            RED.view.reveal(ndeId, true)
            setTimeout(() => { RED.editor.edit(RED.nodes.group(ndeId)) }, 100)
            $('.red-ui-flow-annotation-popover').hide()
        }
        window.handleEditFlow = (ndeId) => {
            RED.view.reveal(ndeId, true)
            setTimeout(() => { RED.workspaces.edit(ndeId) }, 100)
            $('.red-ui-flow-annotation-popover').hide()
        }

        window.captainHook = (e, h, c) => {
            if (typeof e === "object" && Object.getPrototypeOf(e) === HTMLAnchorElement.prototype) {
                let mth = undefined
                // search term becomes 'a' content and only this flow is searched
                mth = e.href.match(/#\/?searchthisflow\/?$/)
                if (mth) {
                    let term = $(e).text()
                    e.href = `javascript:window.handleSearch('${term} flow:current')`
                }
                mth = e.href.match(/#\/?searchhere\/?$/)
                if (mth) {
                    let term = $(e).text()
                    e.href = `javascript:window.handleSearch('${term} flow:current')`
                }

                // search term becomes 'a' content
                mth = e.href.match(/#\/?search\/?$/)
                if (mth) {
                    let term = $(e).text()
                    e.href = `javascript:window.handleSearch('${term}')`
                }

                // search this flow
                mth = e.href.match(/#\/?searchthisflow\/(.+)/)
                if (mth) {
                    e.href = `javascript:window.handleSearch('${mth[1]} flow:current')`
                }
                // search this flow
                mth = e.href.match(/#\/?searchhere\/(.+)/)
                if (mth) {
                    e.href = `javascript:window.handleSearch('${mth[1]} flow:current')`
                }

                // search with term
                mth = e.href.match(/#\/?search\/(.+)/)
                if (mth) {
                    e.href = `javascript:window.handleSearch('${mth[1]}')`
                }

                // direct node/flow/group reference with edit - open edit panel
                mth = e.href.match(/#\/?node\/(.+)\/edit/)
                if (mth) {
                    e.href = `javascript:window.handleEditNode('${mth[1]}')`
                }

                mth = e.href.match(/#\/?group\/(.+)\/edit/)
                if (mth) {
                    e.href = `javascript:window.handleEditGroup('${mth[1]}')`
                }

                mth = e.href.match(/#\/?flow\/(.+)\/edit/)
                if (mth) {
                    e.href = `javascript:window.handleEditFlow('${mth[1]}')`
                }

                // direct node/group/flow reference
                mth = e.href.match(/#\/?(node|group|flow)\/(.+)/)
                if (mth) {
                    e.href = `javascript:window.handleShowThing('${mth[2]}')`
                }

            }
        };
        DOMPurify.addHook("afterSanitizeAttributes", window.captainHook);
    }


    function indicateThatFunctionsHaveStartAndStop() {

        let badgeContent = (path) => {
          const docsBadge = document.createElementNS("http://www.w3.org/2000/svg", "g")

          const pageOutline = document.createElementNS("http://www.w3.org/2000/svg", "rect");
          pageOutline.setAttribute("x", 0);
          pageOutline.setAttribute("y", 0);
          pageOutline.setAttribute("rx", 2);
          pageOutline.setAttribute("width", 7);
          pageOutline.setAttribute("height", 10);
          docsBadge.appendChild(pageOutline)

          const pageLines = document.createElementNS("http://www.w3.org/2000/svg", "path");
          pageLines.setAttribute("d", path)
          docsBadge.appendChild(pageLines)

          return docsBadge;
        }

        RED.view.annotations.register("function-node-has-finalize", {
          type: "badge",
          class: "red-ui-flow-node-docs",
          element: function (node) {
            // path was modified using https://yqnn.github.io/svg-path-editor/
              return badgeContent("M 2 2 L 3 5 L 2 8 L 5 8 L 4 5 L 5 2 L 2 2 M 3 6 L 4 6 L 4 7 L 3 7 L 3 6")
          },
          show: function (n) {
              return n.type == "function" && n.finalize != ""
          },
            popover: {
                content: function(n, popoverInstance) {
                    if (!n.finalize) { return null }

                    let backTicks = "```"
                    let infoText = `${backTicks}\n${n.finalize}\n${backTicks}`
                    infoText = RED.utils.renderMarkdown(infoText || "")

                    const editInfo = function() {
                        if (popoverInstance) { popoverInstance.close() }
                        RED.editor.edit(n)
                        setTimeout(() => {
                            $('#red-ui-tab-func-tab-finalize').find('a').trigger('mousedown').trigger('mouseup')
                        },200)
                    }

                    const section = $('<div class="red-ui-sidebar-section red-ui-flow-annotation-popover-section"></div>')
                    const banner = $('<div class="red-ui-sidebar-banner"></div>').appendTo(section)
                    $('<div class="red-ui-sidebar-banner-icon"><i class="fa fa-info"></i></div>').appendTo(banner)
                    $(`<div class="red-ui-sidebar-banner-label">ON STOP</div>`).appendTo(banner)
                    const tools = $('<div class="red-ui-sidebar-banner-tools"></div>').appendTo(banner)
                    const canEdit = RED.user.hasPermission('flows.write') && !RED.workspaces.isLocked()
                    if (canEdit) {
                        const editButton = $('<button type="button" data-i18n="[title]common.label.edit"><i class="fa fa-pencil"></i></button>').appendTo(tools)
                        editButton.on('click', function(evt) {
                            evt.preventDefault()
                            evt.stopPropagation()
                            editInfo()
                        })
                    }
                    const body = $('<div class="red-ui-flow-annotation-popover-body"></div>').appendTo(section)
                    RED.utils.renderInfoText(infoText, body, { collapseSections: false });
                    return section
                },
                width: 400
          }
        })

        RED.view.annotations.register("function-node-has-start", {
          type: "badge",
          class: "red-ui-flow-node-docs",
          element: function (node) {
            // path was modified using https://yqnn.github.io/svg-path-editor/
              return badgeContent("M 2 2 L 3 5 L 2 8 L 5 8 L 4 5 L 5 2 L 2 2 M 3 3 L 4 3 L 4 4 L 3 4 L 3 3")
          },
          show: function (n) {
              return n.type == "function" && n.initialize != ""
          },
          popover: {
                content: function(n, popoverInstance) {
                    if (!n.initialize) { return null }

                    let backTicks = "```"
                    let infoText = `${backTicks}\n${n.initialize}\n${backTicks}`
                    infoText = RED.utils.renderMarkdown(infoText || "")

                    const editInfo = function() {
                        if (popoverInstance) { popoverInstance.close() }
                        RED.editor.edit(n)
                        setTimeout(() => {
                            $('#red-ui-tab-func-tab-init').find('a').trigger('mousedown').trigger('mouseup')
                        },200)
                    }

                    const section = $('<div class="red-ui-sidebar-section red-ui-flow-annotation-popover-section"></div>')
                    const banner = $('<div class="red-ui-sidebar-banner"></div>').appendTo(section)
                    $('<div class="red-ui-sidebar-banner-icon"><i class="fa fa-info"></i></div>').appendTo(banner)
                    $(`<div class="red-ui-sidebar-banner-label">ON START</div>`).appendTo(banner)
                    const tools = $('<div class="red-ui-sidebar-banner-tools"></div>').appendTo(banner)
                    const canEdit = RED.user.hasPermission('flows.write') && !RED.workspaces.isLocked()
                    if (canEdit) {
                        const editButton = $('<button type="button" data-i18n="[title]common.label.edit"><i class="fa fa-pencil"></i></button>').appendTo(tools)
                        editButton.on('click', function(evt) {
                            evt.preventDefault()
                            evt.stopPropagation()
                            editInfo()
                        })
                    }
                    const body = $('<div class="red-ui-flow-annotation-popover-body"></div>').appendTo(section)
                    RED.utils.renderInfoText(infoText, body, { collapseSections: false });
                    return section
                },
                width: 400
          }
        })
    }

    return {
        init: () => {
            defineCustomDropHandler()
            capturePreFlightAjaxCalls()
            addErlangToMonaco()
            setupDocumentationalLinks()
            indicateThatFunctionsHaveStartAndStop()
        }
    };
})();

let initOrSleep = () => {
    if (typeof(RED) == undefined) {
        setTimeout(initOrSleep, 300)
    } else {
        ErlangRED.init()
    }
}

window.ddEvents = []
setTimeout(initOrSleep, 300)
