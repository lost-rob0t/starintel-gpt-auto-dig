:- begin_tests(auto_dig_mcp_server).

/** <module> Auto-Dig harness MCP service contract tests

Locks the read-only tool surface, both MCP protocol generations, the
fail-closed lifecycle (commands before initialize are rejected), and the
error shapes the stdio loop renders. Uses the pinned Prolog-RLM MCP server
facade in-process exactly like the live stdio service.
*/

:- use_module(library(json)).
:- use_module(library(rlm_mcp)).
:- use_module('./auto_dig_mcp_server').

/* -------------------------------------------------------------------------
 * Fixtures
 * ---------------------------------------------------------------------- */

queue_fixture([
    json{number:41, title:"normal target", url:"https://example.invalid/41",
         body:"## Priority\n\nnormal\n"},
    json{number:42, title:"high target", url:"https://example.invalid/42",
         body:"## Priority\n\n**high**\n"}
]).

state_fixture(json{schema:"auto-dig-prolog-state.v1",
                   last_issue:41, last_priority:"normal", last_branch:null,
                   last_run_id:null, last_success_at:null}).

new_server(S0) :-
    auto_dig_mcp_server_info(Info),
    auto_dig_mcp_server_capabilities(Caps),
    mcp_server_new(stdio, Info, Caps, [], ok(S0)).

meta(mcp_transport_request_meta{headers:[]}).

dispatch(auto_dig_mcp_server:auto_dig_mcp_dispatch).

initialized_server(S) :-
    new_server(S0),
    initialize_wire(W),
    handle(S0, W, S1, _),
    notification_wire(N),
    handle(S1, N, S, _).

handle(S0, Wire, S1, Reply) :-
    meta(M),
    dispatch(D),
    mcp_server_handle(S0, Wire, M, D, S1, ok(Reply)).

initialize_wire(json{jsonrpc:"2.0", id:1, method:"initialize",
                     params:json{protocolVersion:"2025-11-25",
                                 capabilities:json{},
                                 clientInfo:json{name:"probe",
                                                  version:"0"}}}).

notification_wire(json{jsonrpc:"2.0",
                       method:"notifications/initialized"}).

call_wire(Id, Name, Arguments,
          json{jsonrpc:"2.0", id:Id, method:"tools/call",
               params:json{name:Name, arguments:Arguments}}).

call_tool(S0, Id, Name, Arguments, Structured) :-
    call_wire(Id, Name, Arguments, Wire),
    handle(S0, Wire, _, Reply),
    reply_result(Reply, Result),
    get_dict(structuredContent, Result, Structured).

reply_result(Reply, Result) :-
    is_dict(Reply, mcp_server_reply),
    get_dict(wire, Reply, Wire),
    get_dict(result, Wire, Result).

/* -------------------------------------------------------------------------
 * Tool catalog
 * ---------------------------------------------------------------------- */

test(list_tools_advertises_exactly_the_read_only_surface) :-
    initialized_server(S0),
    handle(S0, json{jsonrpc:"2.0", id:2, method:"tools/list"}, _, Reply),
    reply_result(Reply, Result),
    get_dict(tools, Result, ToolsWire),
    findall(Name,
            ( member(Tool, ToolsWire),
              get_dict(name, Tool, Name)
            ),
            Names),
    assertion(Names == ["auto_dig_capabilities",
                        "auto_dig_model_route",
                        "auto_dig_select_preview"]).

test(capabilities_tool_returns_the_trusted_allow_list) :-
    initialized_server(S0),
    call_tool(S0, 2, auto_dig_capabilities, json{}, Structured),
    get_dict(schema, Structured, "auto-dig-mcp-capabilities.v1"),
    get_dict(servers, Structured, Servers),
    assertion(Servers == [brave, fetch, starintel]),
    get_dict(read_capabilities, Structured, Capabilities),
    memberchk("mcp.brave.brave_web_search", Capabilities),
    memberchk("mcp.starintel.starintel_search", Capabilities),
    assertion(\+ memberchk("mcp.starintel.starintel_write", Capabilities)).

test(model_route_tool_matches_the_router_kb) :-
    initialized_server(S0),
    call_tool(S0, 2, auto_dig_model_route,
              json{task:"research", phase:"execute"}, ResearchRoute),
    get_dict(model, ResearchRoute, "z-ai/glm-5.3-flash"),
    call_tool(S0, 3, auto_dig_model_route,
              json{task:"threat_model", risk:"critical"}, CriticalRoute),
    get_dict(model, CriticalRoute, "openai/gpt-5.6-sol"),
    get_dict(reasoning, CriticalRoute, json{effort:max}).

test(select_preview_tool_respects_the_repeat_policy) :-
    initialized_server(S0),
    queue_fixture(Queue),
    state_fixture(State),
    call_tool(S0, 2, auto_dig_select_preview,
              json{queue:Queue, state:State}, Decision),
    get_dict(action, Decision, "run"),
    get_dict(issue_number, Decision, 42),
    get_dict(next_state, Decision, NextState),
    get_dict(last_issue, NextState, 42).

test(select_preview_tool_surfaces_argument_errors_as_tool_errors) :-
    initialized_server(S0),
    call_wire(2, auto_dig_select_preview, json{queue:json{}}, Wire),
    handle(S0, Wire, _, Reply),
    reply_result(Reply, Result),
    get_dict(isError, Result, true),
    get_dict(structuredContent, Result, Structured),
    get_dict(error, Structured, true),
    get_dict(message, Structured, Message),
    assertion(string(Message)).

/* -------------------------------------------------------------------------
 * Lifecycle and error contracts
 * ---------------------------------------------------------------------- */

test(command_before_initialize_is_rejected) :-
    new_server(S0),
    meta(M),
    dispatch(D),
    mcp_server_handle(S0,
                      json{jsonrpc:"2.0", id:1, method:"tools/list"},
                      M, D, _, error(_)).

test(unknown_tool_returns_the_jsonrpc_code) :-
    initialized_server(S0),
    meta(M),
    dispatch(D),
    call_wire(2, no_such_tool, json{}, Wire),
    mcp_server_handle(S0, Wire, M, D, _, error(Error)),
    assertion(is_dict(Error)),
    get_dict(kind, Error, unknown_tool),
    get_dict(jsonrpc_code, Error, -32602).

test(resources_and_prompts_are_unsupported) :-
    initialized_server(S0),
    meta(M),
    dispatch(D),
    mcp_server_handle(S0,
                      json{jsonrpc:"2.0", id:2, method:"resources/list"},
                      M, D, _, error(_)),
    mcp_server_handle(S0,
                      json{jsonrpc:"2.0", id:3, method:"prompts/list"},
                      M, D, _, error(_)),
    % Even if a future capability declaration admitted them, dispatch keeps
    % refusing: the Auto-Dig service surface is tools only.
    auto_dig_mcp_dispatch(mcp_command{op:list_resources, cursor:null},
                          error(ResourceError)),
    get_dict(kind, ResourceError, unsupported_operation),
    auto_dig_mcp_dispatch(mcp_command{op:get_prompt,
                                      name:"x",
                                      arguments:json{}},
                          error(PromptError)),
    get_dict(kind, PromptError, unsupported_operation).

/* -------------------------------------------------------------------------
 * MCP 2026-07-28 protocol generation
 * ---------------------------------------------------------------------- */

meta2026(json{
             'io.modelcontextprotocol/protocolVersion':"2026-07-28",
             'io.modelcontextprotocol/clientInfo':json{name:"probe",
                                                        version:"0"},
             'io.modelcontextprotocol/clientCapabilities':json{}
         }).

test(discover_2026_then_command_serves_the_same_surface) :-
    new_server(S0),
    meta(M),
    dispatch(D),
    meta2026(RequestMeta),
    DiscoverParams = json{'_meta':RequestMeta},
    mcp_server_handle(S0,
                      json{jsonrpc:"2.0", id:1,
                           method:"server/discover",
                           params:DiscoverParams},
                      M, D, S1, ok(DiscoverReply)),
    reply_result(DiscoverReply, DiscoverResult),
    get_dict(supportedVersions, DiscoverResult, Versions),
    memberchk('2026-07-28', Versions),
    ListParams = json{'_meta':RequestMeta},
    mcp_server_handle(S1,
                      json{jsonrpc:"2.0", id:2, method:"tools/list",
                           params:ListParams},
                      M, D, S2, ok(ListReply)),
    reply_result(ListReply, ListResult),
    get_dict(tools, ListResult, Tools),
    length(Tools, 3),
    CallWire2026 = json{jsonrpc:"2.0", id:3, method:"tools/call",
                        params:json{name:"auto_dig_model_route",
                                    arguments:json{task:"extraction"},
                                    '_meta':RequestMeta}},
    mcp_server_handle(S2, CallWire2026, M, D, _, ok(CallReply)),
    reply_result(CallReply, CallResult),
    get_dict(structuredContent, CallResult, Route),
    get_dict(model, Route, "openai/gpt-5.6-luna").

:- end_tests(auto_dig_mcp_server).
