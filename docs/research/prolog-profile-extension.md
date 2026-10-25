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
