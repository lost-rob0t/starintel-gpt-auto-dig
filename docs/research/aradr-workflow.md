# Bounded ARADR workflow

This downstream method is a registered planner option, not another scheduler.
AgentProlog remains generic. STAR KB is the intended reusable facts/rules and
inference boundary; this change does not modify STAR KB or implement Wikidata.

Inspected ARADR source: `starintel-labs/auto-research-harness` at
`55c2b61fd9ff45d42382ad9407079cb75d94820a`, specifically
`systems/starintel-aradr/src/{stages,gate,candidate}.lisp` and the application
runtime. The reusable method stages are research, adversarial review, analysis,
design and design review. The older Common Lisp scheduling runtime and JSONL
bridge are not imported. Native execution uses Prolog-RLM `de9f4b3126f1dbd776ec2272b5cc63bc85260a14`.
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

**Consumer integration remains a gate:** this change does not enable or deploy
a queue consumer. The existing authoritative worker must supply lease fencing,
stage-request deduplication and durable budget reservations before using
`NativeStage` on a replayable job. If a stage call's outcome is uncertain, it
must not be automatically called again. The pure `execute` function does not
create an independent state store and cannot supply crash-safe cost accounting
by itself. Actor dispatch remains the existing actor executor's responsibility;
passing an actor plan to the semantic executor is rejected. Until those host
bindings and native/live acceptance pass, this is a draft integration slice,
not an autonomous or deployed research service.
