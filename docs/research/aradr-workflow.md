# Bounded ARADR workflow

This downstream method is a registered planner option, not another scheduler.
AgentProlog remains generic. STAR KB is the intended reusable facts/rules and
inference boundary; this change does not modify STAR KB or implement Wikidata.

Inspected ARADR source: `starintel-labs/auto-research-harness` at
`55c2b61fd9ff45d42382ad9407079cb75d94820a`, specifically
`systems/starintel-aradr/src/{stages,gate,candidate}.lisp` and the application
runtime. The reusable method stages are research, adversarial review, analysis,
design and design review. The older Common Lisp scheduling runtime and JSONL
bridge are not imported. The ARADR CI candidate now uses Prolog-RLM
`4716ba8aa0bbf3fa1b96d80e8ed8e91d99973c85`. The change from `de9f4b31` adds
opt-in native approval continuations; existing direct calls retain their default
contract. PR2753's runtime metadata/base remains untouched. ARADR review approval
below is a deterministic workflow gate; this read-only, tool-free stage does not
request a native write-tool continuation.
Canonical schema/runtime locks inherited from PR2753 are unchanged. These are
internal job descriptors, not new StarIntel wire documents.

`scripts.aradr_workflow.select` deterministically routes contradiction to ARADR,
collection gap to an existing actor, and other gaps to one bounded model stage.
No gap, missing provenance, repeated lineage, or exhausted depth fails closed.
`WorkflowJobs.invoke` re-derives policy before using the existing `IssueQueue`
contract for durable dispatch. Job and stage request IDs are content-derived.
A new adapter can reconnect using the same queue. The new queue label is
`bounded-research-workflow`; it does not activate the existing publication actor.
No issue or actor was created or enabled during implementation.

Example (use an offline queue in tests):

```python
from scripts.aradr_workflow import Limits, WorkflowJobs, select
plan = select(observation, depth=0, ancestors=(), limits=Limits())
# guard is the existing authoritative lifecycle/lease check.
# Returns candidate evidence or raises LifecycleWaiting; no polling loop.
result = WorkflowJobs(existing_issue_queue, guard).invoke(plan)
```

The authorized consumer may invoke `execute(plan, job_id, stage_runner, guard)`
under its existing durable claim. `NativeStage(repo, runtime)` calls
`agents/aradr_stage.pl`: one canonical `rlm_direct_execute` per semantic stage,
no tools, no shell arguments from model data, no unrestricted filesystem or
collection capability. Supplied observation text is explicitly untrusted input.
Each stage gets an equal share of the total cost ceiling; unused shares are not
reallocated. Default limits are one workflow cycle, depth below two, total
$0.10 and 30 seconds per stage. No retries or aggregator revision loop is run.
Cancellation checks the existing guard during subprocess execution, kills and
waits for that process, and propagates the host's lifecycle exception.

Stage output requires nonempty bounded text, existing source references and
finite recorded usage within its reserved share. Queue closure alone is not
completion. Candidate receipts bind plan/job/stage identities and artifact
digests. Candidates always return `acceptedRelations: []`, `published: false`
and pending independent review/approval. Model scores or apparent correlations
cannot promote evidence. There is deliberately no promotion/write API here:
the existing canonical validation and trusted review/approval path must perform
any later acceptance. Completion never grants implementation approval.

## Validation and remaining integration gates

`python3 -m unittest tests.test_aradr_workflow tests.test_auto_dig_quasar -v`
uses an offline queue and controlled semantic results. It proves the synthetic
observation → contradiction rule → ARADR selection → policy → queue dispatch →
five stage artifacts → candidate evidence receipt, plus reconnect, cancellation,
provenance/budget rejection and false-completion rejection. This is mock model
I/O evidence only. No live investigations or provider calls were performed.

The native module load is included in hosted CI, but SWI is absent locally.
Native semantic stages and real-model acceptance are not yet validated.
The opt-in real-model product gate remains separate and requires existing
authorized provider access. No credentials or billing changes are introduced.

## Durable local consumer

`DurableWorkflowConsumer(existing_state_store, NativeStage(repo, runtime), guard)`
executes one admitted job inside the existing actor `StateStore` local-file
backend. It creates no separate job database or scheduler. The store's exclusive
file lock serializes competing consumers and actor saves; workflow records are
preserved when the actor refreshes its own projection. Atomic replacement and
file fsync protect process-crash checkpoints; power-loss guarantees are not
claimed. Cancellation is checked while waiting for the lock.

Before semantic I/O the consumer persists a stable stage request digest and its
full cost share. Completed results replay without another call or reservation.
A reservation without a durable result is uncertain: reconnect fails closed and
never retries or refunds it automatically. Completed evidence and pending approval
are retained in the same actor checkpoint. An authoritative operator would need
to reconcile an uncertain stage; no automatic override API is introduced here.
These rules avoid overspending on automatic replay, including a crash after
provider completion but before the result checkpoint. They do not claim
exactly-once remote provider execution.

The remote issue-backed StateStore is explicitly rejected for native execution:
it has no atomic compare-and-swap ABI. The queue remains intake/evidence transport;
no atomic commit across queue and actor state is claimed. A crash before a queue
receipt may be recovered by replaying the completed local candidate and publishing
that same receipt under existing authorization. No production consumer is enabled.
Actor plans still require the existing authorized actor executor.

Additional deterministic tests cover process-crash reservation boundaries,
reconnect/replay, concurrent consumers, retained evidence/approval, actor-state
refresh, cancellation and remote-backend rejection. The NativeStage cancellation
test starts and reaps an actual harmless Python child via a test-only Popen
substitution; it is not a native SWI/model execution test.

The workflow always runs one cycle, within the configured ceiling; it has no
aggregator revision loop. Recursive admission checks depth and lineage before any
reservation. Native SWI semantic execution and the separate real-model gate remain
unrun here because SWI/provider access is unavailable. No Wikidata source was
retrieved or published; that work remains with its separately authorized owner.


## Review pause and native validation lane

After analysis, `DurableWorkflowConsumer` pauses before design with
`WorkflowApprovalRequired`. `reviewApproval.digest` binds the exact prior stage
artifacts. A trusted host may call `decide_review(job_id, digest, allow=..., actor=...,
evidence=...)`; this API is not a model tool or model-supplied configuration.
Approval resumes at design without repeating research/review/analysis. Denial,
stale digests and duplicate decisions fail closed. This review decision does not
accept candidate relations or grant implementation/publication approval.

The production native stage module exports `run_request/3` for trusted host
composition. The test-only fixture supplies a controlled `model_handler` to that
same canonical direct executor. `tests.test_aradr_native` exercises actual SWI
subprocesses for stage order/review pause/resume/replay, forced native-process
crash and handler-entry cancellation with uncertain reservations. The fixture
is never selected by wire/model input; its executable path is trusted test config.

Local toolchain check found no `swipl`, SWI libraries or Nix executable. The prior
permitted apt acquisition returned proxy HTTP403 and was not retried or bypassed.
Native tests therefore skip locally; CI explicitly requires swipl before running
them. Do not interpret local skipped tests as native acceptance. Final real-model
validation remains a separate gate and no model spending was performed here.
