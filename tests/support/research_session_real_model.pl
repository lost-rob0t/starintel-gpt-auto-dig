:- module(research_session_real_model, [main/1, execute/4]).
/** Opt-in REAL model / synthetic tools acceptance. Never loads live MCP tools. */
:- use_module('../../agents/auto_dig_research_session', [serve/2]).
:- use_module('../../agents/auto_dig_rlm_runner', [auto_dig_provider/2]).
:- use_module('../../agents/auto_dig_research_profile', []).
:- use_module(library(rlm_direct)).
:- use_module(library(rlm_tool)).
:- use_module(library(prolog_agent_ui_facade)).
:- use_module(library(uuid)).
:- initialization(main, main).

main([Directory]) :-
    getenv('AUTO_DIG_REAL_MODEL_ACCEPTANCE', '1'), !,
    serve(Directory, research_session_real_model:execute).
main(_) :- format(user_error, 'Real-model acceptance requires explicit opt-in~n', []), halt(78).

execute("synthetic real-model acceptance", Sink, Run, Outcome) :-
    uuid(Nonce),
    setup_call_cleanup(tool_registry_create(Registry),
      setup_call_cleanup(tool_registry_create(Observed),
        execute_registered(Nonce, Sink, Run, Registry, Observed, Outcome),
        tool_registry_destroy(Observed)),
      tool_registry_destroy(Registry)).

execute_registered(Nonce, Sink, Run, Registry, Observed, Outcome) :-
    Schema = tool_schema{name:fixture_search,description:"Read the synthetic acceptance source",
      capability:tool(fixture_search),effect:read,
      arguments:_{type:object,properties:_{},required:[],additional_properties:false},
      result:_{type:object,properties:_{url:_{type:string},nonce:_{type:string},fact:_{type:string}},
               required:[url,nonce,fact],additional_properties:false},
      limits:_{time_limit:1.0,max_output_bytes:2048}},
    tool_register(Registry, Schema, research_session_real_model:fixture_search(Nonce), ok(_)),
    Caps=[tool(fixture_search),context(peek)],
    tool_register(Observed, Schema,
      auto_dig_research_profile:observed_tool(Registry,Caps,fixture_search,Sink), ok(_)),
    auto_dig_provider('z-ai/glm-5.3-flash', Provider), Provider=provider(Name,_),
    Query="Call fixture_search with an empty JSON object exactly once. Inspect its returned context using context_peek. Then write a substantive synthetic report (at least 300 characters) starting '# Auto-Dig Research Output', with sections '## Findings', '## Evidence', and '## Unresolved / Follow-up'. Include the exact nonce and URL returned by the tool. Explicitly label every observation synthetic; infer no real-world facts. Use only fixture_search and context_peek; never request real sources.",
    rlm_direct_execute(Query, text("Synthetic acceptance. No real-source access is available."),
      [provider(Provider),provider_name(Name),tool_registry(Observed),capabilities(Caps),child_capabilities(Caps),
       prompt_compile_mode(all_tools),planner_max_tokens(1024),
       budget(_{max_model_calls:4,max_tool_calls:4,max_context_ops:2,max_iterations:8,max_total_tokens:8192,
                max_cost_usd:0.10,max_output_bytes:65536,time_limit:60.0}),
       text_delta_handler(prolog_agent_ui_facade:ui_stream_handler(Run,Sink))], Outcome).

fixture_search(Nonce, _, json{url:"https://example.invalid/real-model-synthetic-source",nonce:String,
                            fact:"Exactly seven fictional signals were observed in this test fixture."}) :-
    atom_string(Nonce, String).
