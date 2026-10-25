% Durable knowledge: consuming Prolog-RLM from the Auto-Dig harness.
% Verified against prolog-rlm 086cf8bfa66dd58e5c8aa20ad5716b6bc67712a7 (patched).

:- multifile tooling/3, invariant/2, method/2, root_cause/3.

/* Repinning Prolog-RLM
 * ------------------ */

invariant(prolog_rlm_pin_is_exact,
          'The harness pins one exact prolog-rlm commit in three places: '
          -'agents/auto_dig_service.py DEFAULT_PROLOG_RLM_REF and '
          -'env PROLOG_RLM_REF in .github/workflows/auto-dig-prolog-actor{,-check}.yml. '
          -'All three must move together; the workflows verify the checkout SHA before running.').

method(repin_prolog_rlm,
       'Clone upstream (github lost-rob0t/prolog-rlm; it is not hosted on git.starintel.actor), '
       -'git worktree add --detach <dir> <new-sha>, run scripts/apply_prolog_rlm_hotfix.py <dir>, '
       -'then run every agents/test_*.pl suite with -p "library=<dir>/prolog". '
       -'The hotfix uses exact-text replace_exact/3: any patch whose OLD text no longer '
       -'matches upstream must be rewritten against the new tree, never skipped.').

invariant(hotfix_chain_order,
          'scripts/apply_prolog_rlm_hotfix.py selector patches anchor on text that '
          -'apply_prolog_rlm_hotfix_base.py inserts (recoverable_context_error clause). '
          -'Base patch must apply first; verifying selector patches against a pristine '
          -'upstream tree reports old=0/new=0, which is expected, not drift.').

tooling(prolog_rlm_upstream, github, 'https://github.com/lost-rob0t/prolog-rlm (ssh clone; anonymous https clone prompts for credentials on this host)').

/* MCP server facade contract (rlm_mcp)
 * ---------------------------------- */

tooling(mcp_server_facade, swipl,
        'mcp_server_new(TransportKind, ServerInfo, ServerCaps, Options, ok(Server)) then '
        -'mcp_server_handle(Server0, Wire, RequestMeta, Dispatch, Server, Outcome); '
        -'dual-protocol: initialize-method wire selects 2025-11-25, '
        -'_meta io.modelcontextprotocol/protocolVersion selects 2026-07-28. '
        -'stdio transport requires no request-meta headers.').

invariant(mcp_dispatch_shapes,
          'Dispatch receives mcp_command{op:...} dicts (tool names are atoms) and returns '
          -'mcp_tools_page{tools:[mcp_tool{name,title,description,input_schema,output_schema,annotations,icons}],next_cursor} '
          -'or mcp_tool_result{content:[mcp_content{type:text,text}],structured,is_error}. '
          -'Returning error(mcp_error{jsonrpc_code:C,...}) preserves the exact JSON-RPC code; '
          -'throwing from dispatch gets wrapped as generic dispatch_exception (-32603).').

root_cause(swi_dict_partial_unification,
           'Clause heads like pred(tag{key:V}) do not partially unify with fuller tag dicts; '
           -'SWI =/2 requires identical key sets',
           'use is_dict(D,tag) + get_dict/3 instead of dict patterns on bound replies').

root_cause(json_compact_option,
           'atom_json_dict/3 has no compact(true) option; it pretty-prints multiline by default',
           'use [width(0)] for single-line JSON').

invariant(mcp_wire_value_types,
          'Pre-serialization wire values keep their Prolog types: capability_name/2 must '
          -'convert tool(Name) terms to strings, model ids from model_spec are strings, '
          -'reasoning effort is an atom, tool names on the wire are strings (tool_wire '
          -'converts atoms). In-process tests must compare those exact types.').

/* Harness MCP service
 * ------------------ */

tooling(harness_mcp_service, stdio,
        'agents/auto_dig_mcp_server.pl answers MCP 2025-11-25 and 2026-07-28 on stdio with '
        -'three read-only tools (capabilities, model route, select preview). '
        -'Run: swipl -q -p "library=.prolog-rlm/prolog" -s agents/auto_dig_mcp_server.pl --').
