:- module(auto_dig_research_session,
          [main/1, serve/2, research_event/2]).

/** One durable product session; canonical runtime owns execution and UI reduction.
    Host executor injection is an API for trusted tests, never a wire option. */
:- use_module(library(http/json)).
:- use_module(library(readutil)).
:- use_module(library(filesex)).
:- use_module(library(uuid)).
:- use_module(library(process)).
:- use_module(library(time)).
:- use_module(library(pcre)).
:- use_module(library(lists)).
:- use_module(library(rlm_async)).
:- use_module(library(prolog_agent_ui_v1)).
:- use_module(library(prolog_agent_ui_facade)).
:- use_module('./auto_dig_research_profile').
:- use_module('./auto_dig_rlm_runner', [final_report_content/2, valid_research_report/1]).

:- dynamic checkpoint/1, state_directory/1, executor/1, active/2, negotiated/0, worker_state/2, cleanup_queue/1.
:- initialization(main, main).

main([Directory]) :- !,
    catch(serve(Directory, auto_dig_research_profile:research_execute), _,
          (format(user_error, 'Research session unavailable~n', []), halt(2))).
main(_) :- format(user_error, 'Usage: research-session STATE_DIRECTORY~n', []), halt(2).

serve(Directory, Executor) :-
    make_directory_path(Directory),
    directory_file_path(Directory, 'owner.lock', Lock),
    setup_call_cleanup(open(Lock, write, LockStream, [lock(write), wait(false)]),
        setup_call_cleanup(initialize(Directory, Executor), loop, shutdown),
        close(LockStream)).

initialize(Directory, Executor) :-
    retractall(checkpoint(_)), retractall(state_directory(_)),
    retractall(executor(_)), retractall(active(_, _)), retractall(negotiated),
    retractall(worker_state(_, _)), retractall(cleanup_queue(_)),
    message_queue_create(CleanupQueue), assertz(cleanup_queue(CleanupQueue)),
    assertz(state_directory(Directory)), assertz(executor(Executor)),
    state_path(Path),
    ( exists_file(Path)
    -> setup_call_cleanup(open(Path, read, S), json_read_dict(S, State), close(S)),
       State.version = 1, assertz(checkpoint(State)),
       snapshot(_),
       ( memberchk(State.phase, ["running","cancelling"])
       -> finish(_{status:"interrupted", reason:"host_restart"})
       ; true )
    ; uuid_string(Session), uuid_string(Investigation),
      ui_v1_initial_view(Session, View),
      State = state{version:1, session_id:Session, investigation_id:Investigation,
                    view:View, phase:"idle", objective:"", run_id:"", candidate:"",
                    approval_id:"", evidence:[], document:null, receipts:[]},
      assertz(checkpoint(State)), persist
    ).

shutdown :-
    with_mutex(research_session,
      (retractall(negotiated), checkpoint(S),
       (S.phase == "running" -> request_stop(S.run_id, "interrupted") ; true),
       findall(Run-Future, active(Run, Future), Active),
       forall(member(_-Future, Active), catch(rlm_future_cancel(Future, _), _, true)))),
    forall(member(Run-_, Active), await_cleanup(Run)),
    forall(member(_-Future, Active), catch(rlm_future_destroy(Future), _, true)),
    (retract(cleanup_queue(Queue)) -> message_queue_destroy(Queue) ; true).

await_cleanup(Run) :-
    with_mutex(research_session, (worker_state(Run, State) -> true ; State=not_started)),
    (State == running
    -> cleanup_queue(Queue),
       (thread_get_message(Queue, cleaned(Run), [timeout(10)]) -> true
       ; throw(error(cleanup_unconfirmed, _)))
    ; true).

loop :-
    read_line_to_string(user_input, Line),
    ( Line == end_of_file -> true
    ; catch((handle_line(Line) -> true ; error_frame("invalid_request", "Request rejected", none)),
            _, error_frame("invalid_request", "Request rejected", none)),
      loop ).

handle_line(Line) :-
    string_length(Line, Size), Size =< 65536,
    atom_json_dict(Line, Frame, []),
    ui_v1_validate_frame(Frame, ok(_)),
    with_mutex(research_session, dispatch(Frame)).

dispatch(F) :- F.kind == "negotiate", !,
    P = F.payload,
    memberchk("prolog_agent_ui_v1", P.protocol_versions),
    Supported = ["streaming_text","generic_tools","approvals","questions","verification","usage","traces"],
    ( get_dict(required_capabilities, P, Required) -> true ; Required = [] ),
    ( forall(member(C, Required), memberchk(C, Supported))
    -> (negotiated -> true ; assertz(negotiated)),
       (get_dict(optional_capabilities, P, Optional) -> true ; Optional=[]),
       intersection(Optional, Supported, AcceptedOptional),
       result(F.request_id, _{protocol:"prolog_agent_ui_v1", capabilities:Supported,
                             required_capabilities:Required,
                             accepted_optional_capabilities:AcceptedOptional,
                             profile:"starintel.research"}),
       snapshot(Snapshot), write_frame(Snapshot)
    ; error_frame("unsupported_capability", "Required capability unavailable", F.request_id)
    ).
dispatch(F) :- F.kind == "command", !,
    ( negotiated -> command_frame(F)
    ; error_frame("not_negotiated", "Negotiate first", F.request_id) ).
dispatch(_) :- error_frame("unsupported_frame", "Expected negotiate or command", none).

command_frame(F) :-
    checkpoint(S),
    ( F.session_id \== S.session_id
    -> error_frame("session_mismatch", "Unknown session", F.request_id)
    ; member(Receipt, S.receipts), Receipt.request_id == F.request_id
    -> ( Receipt.command == F.command, Receipt.payload =@= F.payload
       -> write_frame(Receipt.result)
       ; error_frame("request_conflict", "Request ID reused with different payload", F.request_id) )
    ; admit_request(F),
      catch((validate_command_payload(F),
             (execute_command(F, Payload) -> commit_receipt(F, Payload) ; reject("invalid_arguments"))),
            Error, command_error(F, Error))
    ).

execute_command(F, Payload) :-
    memberchk(F.command, ["session.create", "session.select"]), !,
    checkpoint(S), Payload = _{investigation_id:S.investigation_id},
    snapshot(Snapshot), write_frame(Snapshot).
execute_command(F, _{accepted:true}) :- F.command == "session.turn", !,
    (get_dict(objective, F.payload, Objective), string(Objective) -> true ; reject("invalid_objective")),
    string_length(Objective, Len), (Len =< 16000 -> true ; reject("objective_too_large")),
    ensure_inactive,
    ( normalize_space(string(""), Objective)
    -> uuid_string(Id),
       transition([agent_event(question_required, Id, "What should this investigation establish?", [])],
                  _{phase:"awaiting_question"})
    ; start(Objective)
    ).
execute_command(F, _{accepted:true}) :- F.command == "session.resume", !,
    ensure_inactive, checkpoint(S),
    (S.objective \== "" -> start(S.objective) ; reject("missing_objective")).
execute_command(F, _{accepted:true}) :- F.command == "session.cancel", !,
    checkpoint(S),
    ( S.phase == "running"
    -> request_stop(S.run_id, "cancelled")
    ; S.phase == "awaiting_approval"
    -> transition([agent_event(approval_resolved, S.approval_id, "deny"),
                   agent_event(run_finished, _{status:"cancelled"})], _{phase:"cancelled"})
    ; S.phase == "awaiting_question" -> finish(_{status:"cancelled"})
    ; true ).
execute_command(F, _{accepted:true, published:false}) :- F.command == "approval.decide", !,
    checkpoint(S), P = F.payload,
    ( S.phase == "awaiting_approval", P.approval_id == S.approval_id,
      memberchk(P.decision, ["allow_once", "deny"])
    -> ( P.decision == "allow_once"
       -> Outcome = _{status:"complete", artifact:"report", published:false},
          Events = [agent_event(approval_resolved, S.approval_id, P.decision),
                    agent_event(trace, _{kind:"report", run_id:S.run_id,
                                        content:S.candidate, document:S.document, published:false}),
                    agent_event(run_finished, Outcome)]
       ; Outcome = _{status:"rejected", published:false},
         Events = [agent_event(approval_resolved, S.approval_id, P.decision),
                   agent_event(run_finished, Outcome)] ),
       transition(Events, _{phase:Outcome.status})
    ; reject("invalid_approval") ).
execute_command(F, _{accepted:true}) :- F.command == "question.answer", !,
    checkpoint(S), P = F.payload,
    ( S.phase == "awaiting_question", member(Q, S.view.questions),
      Q.id == P.question_id, Q.status == "pending", string(P.answer),
      string_length(P.answer, Len), Len > 0, Len =< 16000,
      normalize_space(string(Answer), P.answer), Answer \== ""
    -> start(P.answer, [agent_event(question_answered, Q.id, P.answer)])
    ; reject("invalid_answer") ).
execute_command(_, _) :- reject("unsupported_command").

reject(Code) :- throw(error(command(Code), _)).
ensure_inactive :- checkpoint(S),
    ( memberchk(S.phase, ["running", "cancelling", "awaiting_approval", "awaiting_question"])
    -> reject("session_busy")
    ; worker_state(_, running) -> reject("cleanup_pending")
    ; true ).

start(Objective) :- start(Objective, []).
start(Objective, BeforeEvents) :-
    check_control,
    uuid_string(Run), checkpoint(S), research_budget(Budget),
    ui_v1_initial_view(S.session_id, Empty),
    (BeforeEvents == [] -> Questions=[] ; Questions=S.view.questions),
    put_dict(_{at_seq:S.view.at_seq,questions:Questions}, Empty, View),
    append(BeforeEvents, [agent_event(run_started, _{run_id:Run, investigation_id:S.investigation_id,
          objective:Objective, profile:"starintel.research", budget:Budget})], StartEvents),
    transition_frames(StartEvents,
          _{view:View, phase:"running", run_id:Run, objective:Objective, candidate:"",
            approval_id:"", evidence:[], document:null}, StartFrames),
    uuid_string(SnapshotId), ui_facade_snapshot(S.session_id, SnapshotId, View, NewSnapshot),
    write_frame(NewSnapshot), maplist(write_frame, StartFrames),
    assertz(worker_state(Run, pending)),
    catch(rlm_async_submit(auto_dig_research_session:work(Run, Objective), Future),
          _, (fail_run(Run), reject("runtime_unavailable"))),
    assertz(active(Run, Future)).

check_control :-
    source_file(auto_dig_research_session:main(_), Source),
    file_directory_name(Source, Agents), file_directory_name(Agents, Root),
    directory_file_path(Root, 'config/auto-dig-control.json', Path),
    catch(setup_call_cleanup(open(Path, read, S), json_read_dict(S, C), close(S)), _, reject("control_unavailable")),
    ( C.enabled == true, C.state == "running" -> true ; reject("operator_paused") ).

work(Run, Objective, Outcome) :-
    setup_call_cleanup(begin_work(Run), work_body(Run, Objective, Outcome), end_work(Run)).
begin_work(Run) :-
    with_mutex(research_session,
      (checkpoint(S), S.run_id == Run, S.phase == "running",
       retractall(worker_state(Run, _)), assertz(worker_state(Run, running)))).
end_work(Run) :-
    with_mutex(research_session,
      (retractall(worker_state(Run, _)), assertz(worker_state(Run, finished)),
       checkpoint(S),
       (S.run_id == Run, S.phase == "cancelling"
       -> finish(_{status:S.stop_status,cleanup_confirmed:true}) ; true))),
    (cleanup_queue(Queue) -> thread_send_message(Queue, cleaned(Run)) ; true).
work_body(Run, Objective, done) :-
    executor(Executor),
    catch(( call(Executor, Objective, auto_dig_research_session:research_event(Run), Run, Outcome)
          -> true ; Outcome = error(failed) ), _, Outcome = error(exception)),
    catch((final_report_content(Outcome, Report), string_length(Report, Size),
           Size =< 65536, valid_research_report(Report),
           artifact_document(Run, Report, Document) -> Prepared=ok(Document) ; Prepared=error(invalid)),
          _, Prepared=error(invalid)),
    with_mutex(research_session,
      catch((complete(Run, Outcome, Prepared) -> true ; fail_run(Run)), _, fail_run(Run))).

research_event(Run, Event) :-
    with_mutex(research_session,
        ( checkpoint(S),
          (S.run_id == Run, S.phase == "running" -> record_evidence(Event), bounded_event(Event, Bounded), event(Bounded) ; true) )).

complete(Run, Outcome, Prepared) :-
    checkpoint(S),
    ( S.run_id == Run, S.phase == "running"
    -> ( Prepared = ok(Document), final_report_content(Outcome, Report)
       ->
          (Outcome = ok(R), get_dict(usage, R, Usage) -> event(agent_event(usage, Usage)) ; true),
          uuid_string(Approval),
          transition([agent_event(verification, "report_contract", _{status:"pass"}),
                      agent_event(approval_required, Approval, Run,
                          _{kind:"local_report", content:Report, published:false}, ["allow_once","deny"])],
                     _{candidate:Report, document:Document, approval_id:Approval, phase:"awaiting_approval"})
       ; failure_reason(Outcome, Reason), finish(_{status:"failed", reason:Reason}) )
    ; true ).

finish(Outcome) :-
    transition([agent_event(run_finished, Outcome)], _{phase:Outcome.status}).

event(Canonical) :- transition([Canonical], _{}).

% Persist phase + canonical projection together. A crash never leaves a
% resolved approval executable or a terminal phase with a running snapshot.
transition(Events, Patch) :-
    transition_frames(Events, Patch, Frames),
    (negotiated -> maplist(write_frame, Frames) ; true).
transition_frames(Events, Patch, Frames) :-
    checkpoint(S), put_dict(Patch, S, Base),
    reduce_events(Events, S.session_id, Base.view, View, Frames),
    ui_facade_snapshot(S.session_id, "bounds_check", View, Bounded),
    ui_v1_validate_frame(Bounded, ok(_)),
    put_dict(view, Base, View, New), replace_checkpoint(New).

reduce_events([], _, View, View, []).
reduce_events([Canonical|Rest], Session, View0, View, [Frame|Frames]) :-
    Seq is View0.at_seq + 1,
    ui_facade_event(Session, Seq, Canonical, Frame),
    ui_v1_apply_event(View0, Frame, ok(View1)),
    reduce_events(Rest, Session, View1, View, Frames).

snapshot(Frame) :-
    checkpoint(S), format(string(Id), 'snapshot_~d', [S.view.at_seq]),
    ui_facade_snapshot(S.session_id, Id, S.view, Frame),
    ui_v1_validate_frame(Frame, ok(_)).

commit_receipt(F, Payload) :-
    checkpoint(S), ui_v1_result_frame(S.session_id, F.request_id, "ok", Payload, Result),
    Receipt = _{request_id:F.request_id, command:F.command, payload:F.payload, result:Result},
    exclude(same_request(F.request_id), S.receipts, OldReceipts),
    append(OldReceipts, [Receipt], Receipts),
    update(_{receipts:Receipts}), write_frame(Result).
result(Request, Payload) :-
    checkpoint(S), ui_v1_result_frame(S.session_id, Request, "ok", Payload, Frame), write_frame(Frame).
error_frame(Code, Message, Request) :-
    checkpoint(S), ui_v1_error_frame(S.session_id, Request, Code, Message, Frame), write_frame(Frame).
write_frame(Frame) :-
    ui_v1_encode_frame(Frame, ok(Line)),
    with_mutex(research_stdout, (format(user_output, '~s~n', [Line]), flush_output(user_output))).

update(Patch) :-
    checkpoint(Old), put_dict(Patch, Old, New),
    replace_checkpoint(New).
replace_checkpoint(New) :-
    persist_state(New), retractall(checkpoint(_)), assertz(checkpoint(New)).
state_path(Path) :- state_directory(D), directory_file_path(D, 'session.json', Path).
persist :- checkpoint(S), persist_state(S).
persist_state(S) :-
    state_path(Path), atom_concat(Path, '.tmp', Temp),
    setup_call_cleanup(open(Temp, write, Stream), json_write_dict(Stream, S, [width(0)]), close(Stream)),
    rename_file(Temp, Path).
uuid_string(Id) :- uuid(U), atom_string(U, Id).

% Admit identity durably before any async dispatch. After a crash an admitted
% request returns an indeterminate receipt, never implicitly resubmits work.
admit_request(F) :-
    checkpoint(S), length(S.receipts, N),
    (N < 1024 -> true ; reject("receipt_limit")),
    ui_v1_result_frame(S.session_id, F.request_id, "ok",
                      _{accepted:true, recovery:"inspect_snapshot_before_retry"}, Result),
    Receipt = _{request_id:F.request_id, command:F.command, payload:F.payload, result:Result},
    append(S.receipts, [Receipt], Receipts), update(_{receipts:Receipts}).
same_request(Id, Receipt) :- Receipt.request_id == Id.
reject_receipt(F, Code) :-
    checkpoint(S), ui_v1_error_frame(S.session_id, F.request_id, Code, "Command rejected", Result),
    Receipt = _{request_id:F.request_id, command:F.command, payload:F.payload, result:Result},
    exclude(same_request(F.request_id), S.receipts, Old),
    append(Old, [Receipt], Receipts), update(_{receipts:Receipts}), write_frame(Result).

record_evidence(agent_event(tool_output, _, Output)) :- !,
    term_string(Output, Text),
    re_foldl(url_match, "https?://[^\\s\\\"<>]+", Text, [], URLs, []),
    checkpoint(S), append(S.evidence, URLs, All), sort(All, Unique),
    length(Unique, N), (N =< 256 -> update(_{evidence:Unique}) ; true).
record_evidence(_).
url_match(Match, Acc, [Match.0|Acc]).

artifact_document(Run, Report, Document) :-
    with_mutex(research_session, checkpoint(S)), S.run_id == Run, S.phase == "running",
    include(cited(Report), S.evidence, URLs), URLs \== [],
    Fields = _{title:"Bounded research report", description:Report, findingType:"research-report",
               status:"draft", sourceUrls:URLs, runId:Run, rootId:S.investigation_id},
    atom_json_dict(FieldsAtom, Fields, [width(0)]),
    source_file(auto_dig_research_session:main(_), Source),
    file_directory_name(Source, Agents), file_directory_name(Agents, Root),
    directory_file_path(Root, 'scripts/starintel.py', Script),
    string_concat("research-report:", Run, Id),
    setup_call_cleanup(
      process_create(path(python3), [Script, create, finding, '--dataset', S.investigation_id,
                     '--id', Id, '--fields', FieldsAtom],
                     [stdout(pipe(Out)), stderr(null), process(Pid)]),
      call_with_time_limit(15, (json_read_dict(Out, Document), process_wait(Pid, exit(0)))),
      (close(Out), catch(process_kill(Pid, term), _, true), catch(process_wait(Pid, _), _, true))).
cited(Report, URL) :- sub_string(Report, _, _, _, URL).

% Keep each native observation useful without allowing a remote page/tool to
% exhaust the canonical snapshot. Full report is bounded independently.
bounded_event(agent_event(tool_output, Id, Value), agent_event(tool_output, Id, Preview)) :- !,
    atom_json_dict(Text, _{value:Value}, [width(0)]), atom_length(Text, N),
    (N =< 8192 -> Preview=Value
    ; sub_atom(Text, 0, 8192, _, Prefix), atom_string(Prefix, String),
      Preview=_{preview:String, truncated:true}).
bounded_event(agent_event(model_delta, Id, Text), agent_event(model_delta, Id, Bounded)) :- !,
    checkpoint(S),
    (member(M, S.view.messages), M.id == Id -> string_length(M.text, Used) ; Used=0),
    Available is max(0, 16384-Used), string_length(Text, N), Keep is min(N, Available),
    sub_string(Text, 0, Keep, _, Bounded).
bounded_event(Event, Event).

command_error(F, error(command(Code), _)) :- !, reject_receipt(F, Code).
command_error(F, _) :- reject_receipt(F, "invalid_arguments").
fail_run(Run) :- checkpoint(S),
    (S.run_id == Run, S.phase == "running"
    -> finish(_{status:"failed", reason:"artifact_validation_failed"}) ; true).

% Closed operator command schemas: do not silently reinterpret a requested
% selection, publish flag, executable or expanded authority as an empty command.
validate_command_payload(F) :-
    (command_keys(F.command, Expected)
    -> dict_pairs(F.payload, _, Pairs), pairs_keys_local(Pairs, Keys),
       sort(Expected, Sorted), (Keys == Sorted -> true ; reject("invalid_arguments"))
    ; true).
command_keys("session.create", []).
command_keys("session.select", []).
command_keys("session.turn", [objective]).
command_keys("session.resume", []).
command_keys("session.cancel", []).
command_keys("approval.decide", [approval_id,decision]).
command_keys("question.answer", [question_id,answer]).
pairs_keys_local([], []).
pairs_keys_local([Key-_|Rest], [Key|Keys]) :- pairs_keys_local(Rest, Keys).

failure_reason(error(Error), Reason) :-
    is_dict(Error), get_dict(kind, Error, Kind),
    memberchk(Kind, [cancelled,timeout,model_call_budget_exhausted,tool_call_budget_exhausted,
                    context_call_budget_exhausted,native_model_step_budget_exhausted,
                    cost_budget_exceeded,token_budget_exceeded,token_budget_exhausted]), !,
    atom_string(Kind, Reason).
failure_reason(_, "research_or_report_validation_failed").

request_stop(Run, Status) :-
    update(_{phase:"cancelling",stop_status:Status}),
    event(agent_event(verification, "cancellation", _{status:"requested",cleanup_confirmed:false})),
    (active(Run, Future) -> rlm_future_cancel(Future, _) ; true),
    (worker_state(Run, running) -> true
    ; finish(_{status:Status,cleanup_confirmed:true})).
