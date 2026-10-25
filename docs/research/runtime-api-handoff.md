## Resolution candidate

Upstream draft PR526 (`de9f4b3126f1dbd776ec2272b5cc63bc85260a14`) exports
the required execute APIs and fixes nested tool import. The downstream runner now
uses these public APIs for start, connect, import, stop and client close.
The historical diagnosis below applies to the previous pin. Downstream native
validation remains required; upstream green checks are not downstream acceptance.

# Runtime owner handoff: MCP lifecycle inside canonical async profiles

Static review at Prolog-RLM `086cf8bfa66dd58e5c8aa20ad5716b6bc67712a7`.
No upstream source changes made by this harness task.

`auto_dig_research_profile:research_execute/4` executes inside `rlm_async`.
The existing MCP runner's synchronous startup/import/cleanup facades create and
await nested Futures. The current single-investigation process may avoid pool
saturation, but this is not safe evidence for a generic concurrent profile host.

| Harness operation | Synchronous facade | Existing private execute ABI |
|---|---|---|
| open_server/4 | rlm_run_mcp_server/3 | rlm_mcp_server:rlm_run_mcp_server_execute/3 |
| connect_and_import/4 | rlm_connect_mcp_server/5 | rlm_mcp_server:rlm_connect_mcp_server_execute/5 |
| import_server_tools/5 | mcp_import_tools/5 → mcp_client_command/4 | rlm_mcp:mcp_client_command_execute/3 |
| safe_stop_handle/1 | rlm_stop_mcp_server/2 | rlm_mcp_server:rlm_stop_mcp_server_execute/2 |
| safe_client_close/1 | mcp_client_close/2 | rlm_mcp:mcp_client_close_execute/2 |

All listed execute predicates are currently absent from public export lists.
The import path additionally needs `mcp_import_tools_execute/5`, using the client
execute result `mcp_command_async_result{client,outcome}`. Exporting only startup
functions does not fix list-tools import or error cleanup. Preserve synchronous
facades through the canonical async-first path; do not add a scheduler.

Imported tool invocation already uses the native client execute path, and
mcp_import_state_destroy/1 is pure state cleanup. Request upstream coverage for
saturated-worker open → connect → import → invoke → cleanup, including failure
cleanup and cancellation. Then pin the reviewed upstream revision and adopt its
supported execute APIs in this harness. Do not silently call private internals
or modify the upstream owner's branch here.
