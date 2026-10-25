# Auto-Dig research frontend contract

Dependency: Prolog-RLM `086cf8bfa66dd58e5c8aa20ad5716b6bc67712a7`;
Auto-Dig base PR #2752 `4384dbcd02251f1564f7d07580d9c1a0ed31a7aa`.
Backend ownership: Auto-Dig `agents/auto_dig_research_session.pl`.
UI ownership: AgentProlog, separately. No changes to PR #8.

Transport: UTF-8 NDJSON using **prolog_agent_ui_v1**, stdout frames only,
stderr diagnostics. One process/state directory owns one investigation. Launch:

```
swipl -q -p library=/path/to/prolog-rlm/prolog \
  -s agents/auto_dig_research_session.pl -- /absolute/private/state-directory
```

Negotiate first using canonical protocol_versions/required_capabilities/
optional_capabilities. Response is a correlated result then canonical snapshot.
The server creates opaque session_id and investigation_id on first launch;
selecting another investigation means launching its own state directory.
Never derive identity from an objective/title. Store the session ID from snapshot.

Commands (canonical command envelope with session_id and request_id):

| Command | payload | Meaning |
|---|---|---|
| session.create / session.select | `{}` | Return current investigation snapshot |
| session.turn | `{objective: string}` | Start bounded read-only native research |
| session.cancel | `{}` | Cancel active native Future/tool execution |
| session.resume | `{}` | Explicit new run for last objective after terminal/crash state |
| approval.decide | `{approval_id: string, decision: "allow_once" or "deny"}` | Accept/reject a report artifact for local inspection only |
| question.answer | `{question_id: string, answer: string}` | Supply missing objective |

Request IDs are durable idempotency keys, scoped to session. Identical retries
return their receipt; reuse with different command/payload fails. Mutation is
checkpointed before result/event delivery. Reconnect always negotiate → snapshot;
no local log reconstruction. Events use monotonic per-session seq. run_started
contains run_id, investigation_id, objective, profile and budget. Terminal outcome
status is **inside state.run.outcome / run_finished.payload.outcome**: clients must
not interpret protocol state.status=finished as success. Approval pending is not
research completion/publication. Crash recovery yields interrupted, never complete.

Use canonical message, tool, approval, question, verification, usage and trace
events. Trace records expose artifact/evidence references; tool output retains
source URLs and corpus IDs. Generic tool rendering is required. No shell/editing
capabilities, canonical document writes, issue intake, queue claims, ingest,
publication or deployment are enabled by this profile. allow_once only accepts a
local candidate; canonical publication is a separate absent capability and fails
closed. Deterministic fixture providers are loaded only by tests, never negotiated
or selected by client payload.
