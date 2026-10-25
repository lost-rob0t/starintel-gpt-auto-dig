:- module(auto_dig_research_profile, [research_execute/4, research_budget/1, profile_definition/1]).

/** Native read-only research composition. No process, shell, edit or publish tool. */
:- use_module(library(rlm_direct)).
:- use_module(library(rlm_tool)).
:- use_module(library(prolog_agent_ui_facade)).
:- use_module(library(uuid)).
:- use_module('./auto_dig_rlm_runner').
:- use_module('./auto_dig_mcp_runner').
:- use_module('./auto_dig_mcp_tools').

:- meta_predicate research_execute(+, 1, +, -).
:- meta_predicate observed_tool(+, +, +, 1, +, -).

% Trusted host metadata, never executable values accepted from wire/model data.
profile_definition(profile{
    abi:prolog_rlm_profile_v1,
    id:"starintel.research",
    title:"StarIntel bounded research",
    runtime_revision:"086cf8bfa66dd58e5c8aa20ad5716b6bc67712a7",
    execute:auto_dig_research_profile:research_execute,
    budget:auto_dig_research_profile:research_budget,
    publication:false
}).

research_budget(Budget) :-
    auto_dig_runtime_options('z-ai/glm-5.3-flash', max, Options),
    memberchk(budget(Budget), Options).

research_execute(Objective, Sink, Run, Outcome) :-
    auto_dig_mcp_servers(Servers),
    setup_call_cleanup(
        auto_dig_mcp_session_open(Servers, research(Run), Session),
        setup_call_cleanup(tool_registry_create(Observed),
                           execute_session(Objective, Sink, Run, Session, Observed, Outcome),
                           tool_registry_destroy(Observed)),
        auto_dig_mcp_session_close(Session)).

execute_session(Objective, Sink, Run, Session, Observed, Outcome) :-
    auto_dig_mcp_session_registry(Session, Registry),
    auto_dig_mcp_session_capabilities(Session, Caps),
    tool_discover(Registry, Schemas),
    forall((member(Schema, Schemas), memberchk(Schema.capability, Caps)),
           tool_register(Observed, Schema,
                         auto_dig_research_profile:observed_tool(Registry, Caps, Schema.name, Sink),
                         ok(_))),
    auto_dig_runtime_options('z-ai/glm-5.3-flash', max, Observed, research(Run), Caps, Options),
    auto_dig_query(Policy),
    string_concat(Policy, "\n\nUser objective:\n", Prefix),
    string_concat(Prefix, Objective, Query),
    rlm_direct_execute(Query, text(Objective),
        [text_delta_handler(prolog_agent_ui_facade:ui_stream_handler(Run, Sink))|Options], Outcome).

observed_tool(Registry, Caps, Name, Sink, Args, Value) :-
    uuid(U), atom_string(U, Id), atom_string(Name, ToolName),
    call(Sink, agent_event(tool_started, Id, ToolName, Args)),
    tool_invoke_execute(Registry, Caps, Name, Args, [], Result),
    ( Result.outcome = ok(Execution)
    -> Value = Execution.value,
       call(Sink, agent_event(tool_output, Id, Value)),
       call(Sink, agent_event(tool_finished, Id, _{status:"ok"}))
    ;  call(Sink, agent_event(tool_finished, Id, _{status:"failed"})),
       throw(error(research_tool_failed, _))
    ).
