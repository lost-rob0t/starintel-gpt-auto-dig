:- module(auto_dig_mcp_server,
          [ main/1,
            auto_dig_mcp_dispatch/2,
            auto_dig_mcp_server_info/1,
            auto_dig_mcp_server_capabilities/1
          ]).

/** <module> Auto-Dig harness MCP stdio service

Exposes the Auto-Dig harness as a Model Context Protocol service over
newline-delimited JSON-RPC 2.0 on stdio. Any MCP client can consume it:
Prolog-RLM hosts such as AgentProlog connect through the rlm_mcp client
facade, and generic MCP clients speak MCP 2025-11-25 (initialize lifecycle)
or 2026-07-28 (server/discover) directly.

The service is deliberately read-only and deterministic. It answers
questions about harness policy — the trusted research allow-list, the
expert model router, and the queue selector's decision for a supplied
queue/state snapshot. It never researches, writes, mutates git or issues,
starts MCP servers, or accepts credentials. Research execution remains
exclusive to the supervised actor path.

Protocol handling, capability negotiation, dual-protocol detection, and
wire encoding are owned by the pinned Prolog-RLM `rlm_mcp` facade; this
module only supplies the tool catalog, the dispatch, and the stdio loop.
*/

:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(readutil)).

:- use_module(library(rlm_mcp)).
:- use_module('./auto_dig_mcp_tools').
:- use_module('./auto_dig_model_router', [select_model/2]).
:- use_module('./auto_dig_prolog_actor', [select_queue/3, select_queue/4]).

:- initialization(main, main).

/* -------------------------------------------------------------------------
 * Server identity and capabilities
 * ---------------------------------------------------------------------- */

auto_dig_mcp_server_info(_{name:"starintel-auto-dig", version:"1.0"}).

auto_dig_mcp_server_capabilities(_{tools:_{listChanged:false}}).

/* -------------------------------------------------------------------------
 * Canonical tool catalog
 * ---------------------------------------------------------------------- */

auto_dig_mcp_tools(
    [ mcp_tool{name:auto_dig_capabilities,
               title:null,
               description:"Trusted Auto-Dig research contract: the pinned MCP servers and the exact read-only capability allow-list the supervised actor may project. Pure policy facts; no lifecycle is started.",
               input_schema:json{type:"object",
                                 properties:json{},
                                 additionalProperties:false},
               output_schema:none,
               annotations:none,
               icons:none},
      mcp_tool{name:auto_dig_model_route,
               title:null,
               description:"Expert model-routing decision for one work profile. Returns the provider model, reasoning effort, routing reason, and fallback chain exactly as the live actor would route it. Deterministic and read-only.",
               input_schema:json{type:"object",
                                 properties:json{task:json{type:"string",
                                                           description:"Work vocabulary: research, classification, extraction, normalization, deduplication, entity_resolution_candidate_generation, queue_triage, architecture, threat_model, security_adjudication, final_adjudication, publication_gate"},
                                                 phase:json{type:"string"},
                                                 risk:json{type:"string"},
                                                 irreversible:json{type:"boolean"},
                                                 failed_verifications:json{type:"integer",
                                                                           minimum:0}},
                                 additionalProperties:false},
               output_schema:none,
               annotations:none,
               icons:none},
      mcp_tool{name:auto_dig_select_preview,
               title:null,
               description:"Dry-run the supervised actor's queue selection over a client-supplied queue and durable state snapshot. Returns the run/idle decision, selected issue, priority, and next state without touching the real queue, git, or durable state.",
               input_schema:json{type:"object",
                                 properties:json{queue:json{type:"array",
                                                            description:"Investigation-target issues as the Forgejo queue snapshot produces them (number, title, url, body)",
                                                            items:json{type:"object"}},
                                                 state:json{type:"object",
                                                            description:"Durable actor state following auto-dig-prolog-state.v1"},
                                                 force_issue:json{type:["integer","null"],
                                                                  description:"Optional explicit issue number to force"}},
                                 required:["queue", "state"],
                                 additionalProperties:false},
               output_schema:none,
               annotations:none,
               icons:none}
    ]).

/* -------------------------------------------------------------------------
 * Canonical dispatch (public for tests and in-process hosts)
 * ---------------------------------------------------------------------- */

auto_dig_mcp_dispatch(Command, mcp_tools_page{tools:Tools, next_cursor:null}) :-
    get_dict(op, Command, list_tools),
    !,
    auto_dig_mcp_tools(Tools).
auto_dig_mcp_dispatch(Command, Result) :-
    get_dict(op, Command, call_tool),
    !,
    get_dict(name, Command, Name),
    dict_default(Command, arguments, json{}, Arguments),
    auto_dig_mcp_call(Name, Arguments, Result).
auto_dig_mcp_dispatch(Command, error(Error)) :-
    get_dict(op, Command, list_resources),
    !,
    unsupported_operation_error("Auto-Dig MCP service exposes no resources",
                                Error).
auto_dig_mcp_dispatch(Command, error(Error)) :-
    get_dict(op, Command, read_resource),
    !,
    unsupported_operation_error("Auto-Dig MCP service exposes no resources",
                                Error).
auto_dig_mcp_dispatch(Command, error(Error)) :-
    get_dict(op, Command, list_prompts),
    !,
    unsupported_operation_error("Auto-Dig MCP service exposes no prompts",
                                Error).
auto_dig_mcp_dispatch(Command, error(Error)) :-
    get_dict(op, Command, get_prompt),
    !,
    unsupported_operation_error("Auto-Dig MCP service exposes no prompts",
                                Error).
auto_dig_mcp_dispatch(_, error(Error)) :-
    unsupported_operation_error("Unsupported MCP command for the Auto-Dig service",
                                Error).

/* Returning an error outcome (rather than throwing) keeps the error dict
 * intact through the facade so the transport loop can emit the exact
 * JSON-RPC error code; thrown dispatch goals get wrapped generically.
 */
unsupported_operation_error(Message,
                            mcp_error{phase:server_dispatch,
                                      kind:unsupported_operation,
                                      jsonrpc_code: -32601,
                                      message:Message}).

auto_dig_mcp_call(auto_dig_capabilities, _, Result) :-
    !,
    auto_dig_mcp_servers(Servers),
    auto_dig_mcp_read_capabilities(Capabilities0),
    maplist(capability_name, Capabilities0, Capabilities),
    tool_ok(_{schema:"auto-dig-mcp-capabilities.v1",
              servers:Servers,
              read_capabilities:Capabilities},
            Result).
auto_dig_mcp_call(auto_dig_model_route, Arguments, Result) :-
    !,
    with_tooloutcome(select_model(Arguments, Route), Route, Result).
auto_dig_mcp_call(auto_dig_select_preview, Arguments, Result) :-
    !,
    with_tooloutcome(select_preview(Arguments, Decision), Decision, Result).
auto_dig_mcp_call(Name, _, error(Error)) :-
    unknown_tool_error(Name, Error).

unknown_tool_error(Name,
                   mcp_error{phase:server_dispatch,
                             kind:unknown_tool,
                             jsonrpc_code: -32602,
                             message:"Unknown Auto-Dig MCP tool",
                             detail:Name}).

select_preview(Arguments, Decision) :-
    require_argument(Arguments, queue, Queue),
    require_argument(Arguments, state, State),
    must_be(list, Queue),
    must_be(dict, State),
    (   get_dict(force_issue, Arguments, Forced),
        Forced \== null
    ->  must_be(integer, Forced)
    ;   Forced = none
    ),
    select_queue(Queue, State, Forced, Decision).

/* Tool execution failures become MCP tool results with isError=true so the
 * client sees the diagnostic; they are not transport faults.
 */
with_tooloutcome(Goal, Value, Result) :-
    (   catch(( call(Goal), Exception = none ), Exception, true)
    ->  (   Exception == none
        ->  tool_ok(Value, Result)
        ;   tool_exception_message(Exception, Message),
            tool_error(Message, Result)
        )
    ;   tool_error("Auto-Dig MCP tool call failed; check the tool arguments against the advertised schema",
                 Result)
    ).

capability_name(tool(Name), Text) :-
    !,
    term_string(Name, Text, [quoted(false)]).
capability_name(Term, Text) :-
    term_string(Term, Text, [quoted(false)]).

tool_ok(Value, mcp_tool_result{
                  content:[mcp_content{type:text, text:Text}],
                  structured:Value,
                  is_error:false}) :-
    atom_json_dict(Text, Value, [width(0)]).

tool_error(Message, mcp_tool_result{
                    content:[mcp_content{type:text, text:ErrorText}],
                    structured:json{error:true, message:Message},
                    is_error:true}) :-
    atom_json_dict(ErrorText, json{error:true, message:Message},
                   [width(0)]).

tool_exception_message(Exception, Message) :-
    catch(message_to_string(Exception, Message), _, true),
    (   var(Message)
    ->  Message = "Auto-Dig MCP tool call failed"
    ;   true
    ).

require_argument(Arguments, Key, Value) :-
    get_dict(Key, Arguments, Value0),
    Value0 \== null,
    !,
    Value = Value0.
require_argument(_, Key, _) :-
    throw(error(missing_key(Key))).

/* -------------------------------------------------------------------------
 * Stdio service loop
 * ---------------------------------------------------------------------- */

main(_) :-
    (   catch(serve(), Exception, true)
    ->  (   var(Exception)
        ->  halt
        ;   print_message(error, Exception),
            halt(1)
        )
    ;   halt(1)
    ).

serve() :-
    auto_dig_mcp_server_info(ServerInfo),
    auto_dig_mcp_server_capabilities(ServerCaps),
    mcp_server_new(stdio, ServerInfo, ServerCaps, [], ok(Server0)),
    serve_stdin(Server0).

serve_stdin(Server0) :-
    (   read_line_to_codes(user_input, Line)
    ->  (   Line == end_of_file
        ->  true
        ;   handle_line(Line, Server0, Server1),
            serve_stdin(Server1)
        )
    ;   true
    ).

handle_line(Line, Server0, Server1) :-
    (   parse_wire_line(Line, Wire)
    ->  wire_request_id(Wire, Id),
        mcp_server_handle(Server0,
                          Wire,
                          mcp_transport_request_meta{headers:[]},
                          auto_dig_mcp_server:auto_dig_mcp_dispatch,
                          Server1,
                          Outcome),
        render_outcome(Outcome, Id)
    ;   Server1 = Server0,
        write_reply(json{jsonrpc:"2.0",
                         id:null,
                         error:json{code: -32700, message:"Parse error"}})
    ).

render_outcome(ok(Reply), _) :-
    is_dict(Reply, mcp_server_reply),
    !,
    get_dict(wire, Reply, ReplyWire),
    write_reply(ReplyWire).
render_outcome(ok(_), _) :-
    !.
render_outcome(error(Error), Id) :-
    (   var(Id)
    ->  true
    ;   dispatch_error_reply(Id, Error, Reply),
        write_reply(Reply)
    ).

parse_wire_line(Line, Wire) :-
    catch(( atom_codes(Atom, Line),
            atom_json_dict(Atom, Wire, [])
          ),
          _,
          false),
    is_dict(Wire),
    get_dict(method, Wire, _).

wire_request_id(Wire, Id) :-
    get_dict(id, Wire, Id0),
    !,
    Id = Id0.
wire_request_id(_, _).

dispatch_error_reply(Id, Error, json{jsonrpc:"2.0",
                                     id:Id,
                                     error:json{code:Code, message:Message}}) :-
    (   is_dict(Error),
        get_dict(jsonrpc_code, Error, RawCode),
        integer(RawCode)
    ->  Code = RawCode
    ;   Code is -32603
    ),
    (   is_dict(Error),
        get_dict(message, Error, RawMessage),
        text_like(RawMessage)
    ->  message_text(RawMessage, Message)
    ;   Message = "Auto-Dig MCP dispatch failed"
    ).

text_like(Value) :- atom(Value), !.
text_like(Value) :- string(Value).

message_text(Value, Message) :-
    (   string(Value)
    ->  Message = Value
    ;   atom_string(Value, Message)
    ).

write_reply(Reply) :-
    atom_json_dict(Text, Reply, [width(0)]),
    format(user_output, "~s~n", [Text]),
    flush_output(user_output).

dict_default(Dict, Key, Default, Value) :-
    (   get_dict(Key, Dict, Value0)
    ->  Value = Value0
    ;   Value = Default
    ).
