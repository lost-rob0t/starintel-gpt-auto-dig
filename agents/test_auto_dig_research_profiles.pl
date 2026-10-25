:- begin_tests(research_profiles).
:- use_module('./auto_dig_research_profile', []).
:- use_module('../examples/prolog-profiles/text_metrics', []).
:- use_module(library(rlm_tool)).

sink(_).

test(research_profile_exports_trusted_native_callback) :-
    auto_dig_research_profile:profile_definition(P),
    assertion(P.abi == prolog_rlm_profile_v1),
    assertion(P.execute == auto_dig_research_profile:research_execute),
    assertion(P.publication == false),
    call(P.budget, B), assertion(B.max_tool_calls =< 24).

test(generic_profile_uses_same_abi_without_starintel_tools) :-
    text_metrics_profile:profile_definition(P),
    assertion(P.abi == prolog_rlm_profile_v1),
    assertion(P.id == "example.text-metrics"),
    text_metrics_profile:schema(Schema),
    setup_call_cleanup(tool_registry_create(Registry),
      (tool_register(Registry, Schema,
          text_metrics_profile:count_words(plunit_research_profiles:sink), ok(_)),
       tool_discover(Registry, Tools), assertion(Tools = [_]),
       tool_invoke_execute(Registry, [tool(count_words)], count_words,
                           _{text:"one two three"}, [], Result),
       Result.outcome = ok(Execution), assertion(Execution.value.words == 3),
       tool_invoke_execute(Registry, [], count_words,
                           _{text:"one"}, [], Denied),
       assertion(Denied.outcome = error(_)),
       tool_validate_arguments(Registry, count_words,
                               _{text:"one",shell:"ignored?"}, Invalid),
       assertion(Invalid = error(_))),
      tool_registry_destroy(Registry)).
:- end_tests(research_profiles).
