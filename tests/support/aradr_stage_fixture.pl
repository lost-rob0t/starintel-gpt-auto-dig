:- module(aradr_stage_fixture, [main/0]).
:- use_module('../../agents/aradr_stage', [run_request/3]).
:- use_module(library(http/json)).
:- initialization(main, main).

main :- catch(run, _, halt(2)).
run :-
    json_read_dict(current_input, Request),
    run_request(Request,
      [provider(provider(openai_compatible, [])), provider_name(openai_compatible),
       model_handler(aradr_stage_fixture:model(Request))], Reply),
    json_write_dict(current_output, Reply), nl.

model(Request, _, ok(Response)) :-
    ( Request.observation.id == "synthetic:crash"
    -> halt(3)
    ; Request.observation.id == "synthetic:block"
    -> setup_call_cleanup(
         open(Request.observation.objective, write, Stream),
         (write(Stream, entered), flush_output(Stream), sleep(60)),
         close(Stream))
    ; true ),
    atom_json_dict(Text, json{text:Request.stage,evidence:Request.observation.sources}, [as(string)]),
    Response=model_response{provider:fake,requested_model:fake,selected_model:fake,response_id:"fixture",
      assistant:message{role:assistant,content:Text,tool_calls:[],reasoning:"",reasoning_details:[]},
      text:Text,tool_calls:[],reasoning:"",reasoning_details:[],finish_reason:stop,
      usage:usage{present:true,prompt_tokens:2,completion_tokens:1,total_tokens:3,cost:0.001},
      metadata:provider_metadata{provider:fake,http_status:200,response_received:true}}.
