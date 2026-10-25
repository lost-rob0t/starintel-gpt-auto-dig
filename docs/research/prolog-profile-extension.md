# Trusted downstream Prolog profile interface

AgentProlog is a generic Prolog-RLM agent application. StarIntel is a downstream
profile/application, not a built-in AgentProlog mode. It contributes tools,
prompts, validation and workflow policy through trusted Prolog modules.

`prolog_rlm_profile_v1` below is a **proposed product composition ABI**, not a new
runtime or wire protocol. The current harness implements the module exports;
AgentProlog's generic profile loader/host integration must be coordinated and
validated separately before claiming this ABI is available there. The existing
harness session command is runnable independently once dependencies are installed.

## Implemented module exports

A trusted module exports:

- `profile_definition(-Definition)`: inert `profile{abi, id, title,
  runtime_revision, execute, budget, publication}` metadata.
- `execute(+Objective, +EventSink, +RunId, -Outcome)`: trusted callback named by
  the definition. Executes **inside** the host's `rlm_async` Future, invokes
  `rlm_direct_execute/4` (or another canonical runtime execute ABI), and returns
  its structured native outcome. It must not start a second model/agent loop.
- `budget(-Budget)`: trusted bounded runtime configuration.

`EventSink` is a qualified callable accepting canonical `agent_event(...)` terms.
The generic session host owns run/session/request IDs, canonical facade/reducer,
ordered persistence, negotiation, idempotency and cancellation. The profile owns
its tool registrations and their schemas, capabilities, provider settings and
`setup_call_cleanup` resource lifetimes. The native runtime owns tool validation,
authority, budgets, execution and cancellation semantics. A renderer only sends
commands and renders the canonical `prolog_agent_ui_v1` state.

The host must import configured modules through its **trusted local launch
configuration**. Neither a model nor an NDJSON client may submit a module path,
callable, process command, provider credential, capability grant or authority
upgrade. Profile listing/selection should use only IDs already admitted by that
host. Loading/registering a tool does not grant its capability.

## Generic example

`examples/prolog-profiles/text_metrics.pl` supplies the `example.text-metrics`
profile and one pure typed `count_words` tool. It imports no StarIntel modules,
corpus paths, research prompts or source collectors. Loading the module is inert.
Invoking its executor uses the configured real provider; **do not invoke it in
CI**. Its pure tool registration can be tested without provider credentials.

The StarIntel example is `agents/auto_dig_research_profile.pl`. Its callback
opens the existing MCP read-tool contracts, narrows the native registry to the
research allow-list, emits canonical tool observations, and calls the same
native direct runtime. No shell, coding-tool or canonical-write capability is
included. Provider secrets remain trusted environment references.

## Present integration boundary and remaining adoption

`agents/auto_dig_research_session.pl` currently hosts the StarIntel profile and
its report-specific artifact validation/approval. Generic AgentProlog launches it
as a downstream protocol backend. This demonstrates the wire boundary, but is
**not** proof of an implemented generic AgentProlog profile host. Do not copy
StarIntel report rules, prompts, paths or tool catalogs into AgentProlog. If its
generic host adopts these callbacks, keep artifact validation a downstream hook
and retain one authoritative session lifecycle; do not run both hosts for one
session.

`tests/support/research_session_fixture.pl` substitutes only a trusted test
executor/provider while using the real native direct loop and typed tool registry.
`tests/test_research_session_e2e.py` drives the actual downstream NDJSON process.
Tests must never negotiate a fixture executor from client payload or issue real
research/provider requests.

## Project-local configuration and plugin trust (host adoption requirements)

Proposed precedence is host defaults → admitted installed-plugin definitions →
explicitly trusted project-local Prolog configuration → explicit launch overrides.
Every layer is still intersected with host capability allow-lists and budget
ceilings; later configuration cannot enlarge those limits. Environment variables
supply only documented provider endpoints/secret references, never implicit tool
or publication authority. This precedence must be implemented/tested by the
AgentProlog-owned generic loader; this harness does not pretend to load project
configuration today.

Prolog source is executable trusted code, not passive JSON. Never automatically
consult a project `.pl` file merely because a repository contains it. The generic
host must require explicit operator trust for that canonical project root and
plugin/module revision before loading directives or invoking callbacks. Trust
must not be inferred from model output, project prose, a reconnect cursor, or a
previous approval of a report. Resolve paths against the trusted root and refuse
escapes/unknown plugin IDs. Installed plugins must be pinned/reviewable, and a
changed executable revision requires renewed trust under the host's policy.

Each profile gets an isolated runtime tool registry and run-scoped resource
lifetimes. Reconnect restores canonical state and request receipts, not ambient
`allow_session` grants. The StarIntel host creates fresh MCP lifecycle authority
only inside the explicit trusted research execution; it never exposes lifecycle
process commands as model tools. Use separate state directories/processes for
separate investigations. Do not share mutable registries between profiles.

## Real-model acceptance is separate from mock CI

Broad CI uses deterministic model handlers. Final product acceptance additionally
requires `tests/run_research_real_model.py`: a real configured provider drives the
native direct loop with a synthetic objective and one in-memory fixture search.
It has no corpus, Brave, Fetch, shell, file-reading, publication or ingest tool.
The test approves/rejects local synthetic artifacts only. It is opt-in and never
runs from normal PR CI. At most two turns, each bounded to 4 model calls, 4 tool
calls, 8192 tokens, $0.10 runtime budget and 60 seconds. Actual provider billing
may be delayed or unavailable; this is a runtime budget, not a prepaid billing
reservation. Existing authorized provider access and an accepted spending bound
are required. Missing access is a blocker, not a passing or skipped live test.

This environment currently has none of `OPENROUTER_API_KEY`,
`AUTO_DIG_LLM_API_KEY`, `AUTO_DIG_LLM_ENDPOINT`, or `OPENAI_API_KEY` configured.
No real-model call or spend has occurred. Do not add credentials or broaden CI
secret access to bypass that blocker.

Prolog plugin code is **trusted code, not sandboxed code**. Separate registries
prevent accidental tool leakage; they are not an OS sandbox and cannot constrain
malicious plugin top-level directives. The proposed execute/4 callback currently
receives no host-supplied narrowed policy argument. A generic host must either
admit only fixed reviewed profiles with verified ceilings or extend this ABI with
an immutable host policy before claiming arbitrary plugin capability isolation.

Upstream coordination: the current research MCP lifecycle uses synchronous
`rlm_run_mcp_server/3` and `rlm_connect_mcp_server/5` inside an async profile worker.
The pinned runtime has internal execute implementations but does not export them
from `rlm_mcp_server`. A future concurrent generic host needs the supported
execute boundary to avoid nested Future waits exhausting the bounded pool. The
single-investigation process is not proof of safe multi-session scheduling.
No upstream files are changed by this PR; the parent-designated runtime owner
must settle that public API and downstream adoption.
