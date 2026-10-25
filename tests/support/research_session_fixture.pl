:- module(research_session_fixture, [main/1, fixture_execute/4]).
:- use_module('../../agents/auto_dig_research_session', [serve/2]).
:- use_module('../../agents/auto_dig_research_profile', []).
:- use_module(library(rlm_direct)).
:- use_module(library(rlm_tool)).
:- use_module(library(http/json)).
:- use_module(library(uuid)).
:- dynamic fixture_directory/1.
:- initialization(main, main).

main([Directory]) :- assertz(fixture_directory(Directory)),
    serve(Directory, research_session_fixture:fixture_execute).

fixture_execute(Objective, Sink, Run, Outcome) :-
    setup_call_cleanup(tool_registry_create(Registry),
      setup_call_cleanup(tool_registry_create(Observed),
        execute(Objective, Sink, Run, Registry, Observed, Outcome),
        tool_registry_destroy(Observed)),
      tool_registry_destroy(Registry)).

execute(Objective, Sink, Run, Registry, Observed, Outcome) :-
    schema(BaseSchema),
    (memberchk(Objective, ["cancel","crash"])
    -> put_dict(limits, BaseSchema, _{time_limit:60.0,max_output_bytes:4096}, Schema), Time=60.0
    ; Schema=BaseSchema, Time=5.0),
    tool_register(Registry, Schema, research_session_fixture:search(Objective, Sink), ok(_)),
    Caps = [tool(fixture_search), context(peek)],
    tool_register(Observed, Schema,
      auto_dig_research_profile:observed_tool(Registry, Caps, fixture_search, Sink), ok(_)),
    (Objective == "budget" -> Calls = 1 ; Calls = 3),
    Options = [provider(provider(openai_compatible, [])), provider_name(openai_compatible),
      model_handler(research_session_fixture:model(Objective, Sink, Run)),
      tool_registry(Observed), capabilities(Caps), prompt_compile_mode(all_tools),
      budget(_{max_model_calls:Calls, max_tool_calls:2, max_context_ops:1, max_iterations:4, time_limit:Time})],
    rlm_direct_execute(Objective, text("Synthetic fixture corpus only"), Options, Outcome).

schema(tool_schema{name:fixture_search, description:"Search synthetic test corpus",
    capability:tool(fixture_search), effect:read,
    arguments:_{type:object, properties:_{query:_{type:string}}, required:[query], additional_properties:false},
    result:_{type:object, properties:_{url:_{type:string}, fact:_{type:string}},
             required:[url,fact], additional_properties:false},
    limits:_{time_limit:0.5, max_output_bytes:4096}}).

search(Objective, Sink, Args, json{url:"https://example.invalid/synthetic-source", fact:Fact}) :-
    Args.query == "synthetic observatory",
    (memberchk(Objective, ["cancel", "crash"]) -> block_in_handler(Objective, Sink)
    ; Objective == "timeout" -> sleep(20) ; true),
    fixture_directory(Directory), directory_file_path(Directory, Objective, Marker),
    setup_call_cleanup(open(Marker, write, S), write(S, completed), close(S)),
    Fact = "The synthetic observatory recorded exactly seven fictional signals.".

model(Objective, Sink, Run, Request, ok(Response)) :-
    ( member(Peek, Request.messages), Peek.role == tool, Peek.tool_call_id == "peek1"
    -> M=Peek, (sub_string(M.content, _, _, _, "seven fictional signals")
       -> report(Report0), (Objective == "false-complete" -> Report = "done" ; Report = Report0)
       ; Report = "Research failed"),
       Calls = [],
       call(Sink, agent_event(message_started, Run, "assistant")),
       call(Sink, agent_event(model_delta, Run, Report)),
       call(Sink, agent_event(message_completed, Run))
    ; member(Search, Request.messages), Search.role == tool, Search.tool_call_id == "search1"
    -> atom_json_dict(Search.content, Result, []),
       atom_json_dict(Arguments, json{context:Result.value.id,
           selector:json{type:"head",count:2048}}, [as(string)]),
       Report="", Calls=[_{id:"peek1",type:"function",
           function:_{name:"context_peek",arguments:Arguments}}]
    ; Report = "", Calls = [_{id:"search1", type:"function",
         function:_{name:"fixture_search", arguments:"{\"query\":\"synthetic observatory\"}"}}] ),
    Response = model_response{provider:fake, requested_model:fake, selected_model:fake,
      response_id:"fixture", assistant:message{role:assistant,content:Report,tool_calls:Calls,
      reasoning:"",reasoning_details:[]},text:Report,tool_calls:Calls,reasoning:"",reasoning_details:[],
      finish_reason:stop, usage:usage{present:true,prompt_tokens:2,completion_tokens:1,total_tokens:3,cost:0.0},
      metadata:provider_metadata{provider:fake,http_status:200,response_received:true}}.

report("# Auto-Dig Research Output\n\n## Findings\nThe synthetic observatory recorded exactly seven fictional signals. This is a controlled test observation, not a real-world research claim. The native typed search tool supplied the observation, and this report preserves its provenance for inspection. No real sources were queried and no canonical corpus was modified.\n\n## Evidence\nhttps://example.invalid/synthetic-source supports this synthetic assertion.\n\n## Unresolved / Follow-up\nThis fixture establishes no facts about real people or organizations. Publication is disabled.").

block_in_handler(Objective, Sink) :-
    setup_call_cleanup(message_queue_create(Queue),
      catch((call(Sink, agent_event(verification, "fixture_handler_entered", _{status:"pass"})),
             thread_get_message(Queue, never_released)),
            Error, (marker(Objective, '.reason', Error), throw(Error))),
      (message_queue_destroy(Queue), marker(Objective, '.cleanup', cleaned))).
marker(Objective, Suffix, Value) :-
    fixture_directory(Directory), atom_string(Name, Objective), atom_concat(Name, Suffix, File),
    directory_file_path(Directory, File, Path),
    setup_call_cleanup(open(Path, write, Stream), write_term(Stream, Value, [quoted(true)]), close(Stream)).
