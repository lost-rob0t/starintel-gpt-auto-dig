:- module(text_metrics_profile, [profile_definition/1, execute/4, budget/1]).

/** Domain-neutral trusted profile example. Loading is inert; execution can call
    the configured provider and therefore must be explicitly operator invoked. */
:- use_module(library(rlm_direct)).
:- use_module(library(rlm_chain)).
:- use_module(library(rlm_tool)).
:- use_module(library(prolog_agent_ui_facade)).
:- meta_predicate execute(+, 1, +, -).

profile_definition(profile{
    abi:prolog_rlm_profile_v1,
    id:"example.text-metrics",
    title:"Text metrics",
    runtime_revision:"086cf8bfa66dd58e5c8aa20ad5716b6bc67712a7",
    execute:text_metrics_profile:execute,
    budget:text_metrics_profile:budget,
    publication:false
}).

budget(_{max_model_calls:4,max_tool_calls:4,max_iterations:8,
         max_total_tokens:8192,max_cost_usd:0.10,time_limit:30.0}).

execute(Objective, Sink, Run, Outcome) :-
    setup_call_cleanup(tool_registry_create(Registry),
      execute_registered(Objective, Sink, Run, Registry, Outcome),
      tool_registry_destroy(Registry)).
execute_registered(Objective, Sink, Run, Registry, Outcome) :-
    schema(Schema),
    tool_register(Registry, Schema, text_metrics_profile:count_words(Sink), ok(_)),
    openrouter_provider('openai/gpt-5.6-luna', Provider),
    budget(Budget),
    rlm_direct_execute(Objective, text(Objective),
        [provider(Provider),provider_name(openrouter),budget(Budget),
         capabilities([tool(count_words)]),child_capabilities([tool(count_words)]),
         tool_registry(Registry),prompt_compile_mode(all_tools),
         text_delta_handler(prolog_agent_ui_facade:ui_stream_handler(Run, Sink))], Outcome).

schema(tool_schema{
    name:count_words,description:"Count whitespace-separated words in supplied text",
    capability:tool(count_words),effect:read,
    arguments:_{type:object,properties:_{text:_{type:string}},required:[text],additional_properties:false},
    result:_{type:object,properties:_{words:_{type:integer}},required:[words],additional_properties:false},
    limits:_{time_limit:1.0,max_output_bytes:1024}
}).
count_words(Sink, Args, json{words:Count}) :-
    flag(text_metrics_call, N, N+1), format(string(Id), 'count_words_~d', [N]),
    call(Sink, agent_event(tool_started, Id, "count_words", Args)),
    split_string(Args.text, " \t\n\r", " \t\n\r", Words), length(Words, Count),
    call(Sink, agent_event(tool_output, Id, _{words:Count})),
    call(Sink, agent_event(tool_finished, Id, _{status:"ok"})).
