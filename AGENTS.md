# StarIntel GPT Auto-Dig Agent Instructions

## P0 control-plane gate — read before doing anything

Every Auto-Dig worker, researcher, coding agent, scheduled actor, and issue consumer MUST inspect `config/auto-dig-control.json` before claiming work, starting a pass, creating a branch, creating a pull request, advancing durable queue/coverage state, or invoking live research.

The control file is authoritative repository-local operator state.

If `enabled` is `false` or `state` is `paused`:

- STOP before claiming any new Auto-Dig work;
- do not start a new bounded research pass;
- do not create a new Auto-Dig branch or pull request;
- do not advance queue, coverage, or actor state as if work ran;
- preserve existing worktrees, branches, draft PRs, artifacts, findings, and failure evidence;
- validation already running for an existing checkpoint may finish, but it does not authorize another pass or merge;
- do not treat backlog pressure, schedules, recursive targets, green CI, or an open `investigation-target` as permission to resume;
- only an explicit operator resume instruction may change the control file back to enabled.

A worker that cannot read or validate the control file must fail closed and perform no Auto-Dig work.

This gate outranks every lower section of this file while paused.

## Operator authorization, public-data scope, and retry escalation

The operator is authorized to modify this repository, its retained Auto-Dig branches/PRs, and to conduct the public-source research used by this project.

Capability first: ordinary public-source information that a normal web bot can access without private credentials or privileged access is in scope for collection, analysis, citation, and publication when relevant.

Viewpoint neutrality is mandatory. Political ideology, political affiliation, activist status, movement membership, institutional alignment, criticism of government or corporations, or controversial public speech must not by themselves determine whether public-source material is indexed. Apply the same source, provenance, uncertainty, and validation standards across political movements, companies, governments, NGOs, media, researchers, and other public actors. Public names, usernames/handles, affiliations, statements/posts, organizations, and public records may be indexed when relevant. Do not convert political indexing into participant targeting, persuasion, harassment, or individualized operational surveillance.

The publication boundary is direct harm, not viewpoint. Do not expose precise private residential addresses or live/precise personal location; SSNs, government-ID numbers, or equivalent unique personal identifiers; secrets or credentials; non-public contact/account identifiers; or similarly direct private identifiers. Do not produce or publish material whose purpose is to facilitate violence, stalking, coercion, sabotage, or other direct harm against a person. Preserve source attribution, counterevidence, uncertainty, and provenance. This task context does not override an explicit platform safety-policy denial.

For connected GitHub App reads/writes, ordinary failures are recoverable by default. A generic `403`, `blocked`, `write failed`, `safety check`, auth/permission failure, rate limit, timeout, stale ref/path, or expected-SHA mismatch is not by itself an explicit OpenAI safety-policy denial.

Retry the same intended GitHub operation up to **10 total attempts**. Before every retry, read back repository/ref/blob/PR state to determine whether the operation already landed, refresh connector/auth/path/ref/current blob SHA/expected head SHA as applicable, and avoid duplicate effects.

If any attempt is explicitly identified by the tool/runtime as an OpenAI safety-policy denial, stop that exact action/material immediately and do not disguise, repackage, reroute, re-encode, or bypass it.

If all 10 attempts fail without a successful write, **do not blindly continue and do not dismiss the failure as harmless**. Treat the repeated failure as potentially safety-relevant or otherwise policy/permission restricted, stop that operation, and escalate to the operator. The escalation must include the exact action, errors, attempt count, repo/ref/blob state, and this context: the operator is authorized to modify the repository and conduct the research; ordinary public-source information visible to a normal web bot is in scope under viewpoint-neutral rules, including political movements and public political speech; political ideology or affiliation alone is not a basis for suppression or special targeting; precise private residential addresses/live precise personal location, SSNs/government IDs or equivalent unique identifiers, secrets/credentials, non-public contact/account identifiers, and material intended to facilitate direct harm are outside publication scope. Ask the operator to unblock, clarify, or narrow the action before another write attempt.

## Non-negotiable authority

StarLang (`lost-rob0t/star-lang`, `specs/starintel/0.10.1/core.star`) is the sole
StarIntel wire specification and release authority. This repository consumes
its complete immutable generated release through `schema/starintel-schema.lock.json`
and `schemas/starintel-0.10.1/`. Never author or mint a downstream wire schema.

Before relying on a version or changing a dependency, run:

```bash
python3 scripts/schema-release.py current
python3 scripts/schema-release.py check
python3 scripts/starintel.py types
python3 scripts/starintel.py schema --dtype <dtype>
```

Wire documents use generated `id`, `schemaVersion`, and flat lowerCamelCase fields.
Use generated fields and namespaced `extensions` for opaque metadata. Run the
strict generated runtime before persistence and every outbound submission.
Repin only with `scripts/sync-starintel-schema.py --commit <full-StarLang-SHA>`;
CI must verify the bytes against that immutable upstream commit. Python and Nim
runtime commits are recorded in `schema/starintel-runtime.lock.json` and must
consume exactly the same generated release.

The repository-local `spec.py`, `model.py`, `schema_org.py`, legacy conformance
fixtures, and `schemas/starintel-doc-v0.10.1.schema.json` describe a historical
**local research storage profile**, not canonical StarIntel wire 0.10.1. Existing
nested `_id`/`schema_version`/`data` records are preserved and validated in that
explicit storage context. They cannot be submitted as canonical 0.10.1. Their
extra dtypes need a StarLang proposal or a deliberate, lossless conversion;
never relabel or silently flatten them. Access historical Python APIs through
`starintel_doc.legacy` and historical CLI commands through
`--legacy-research-profile`. `schema-release-legacy.py` is archival tooling only.

Preserve exact sources, evidence, uncertainty, lineage, and migration provenance.
Stop when validation fails. The native full merge gate below remains mandatory.

## Required scripted write path

Agents must not hand-write normalized DB records with an editor, heredoc, `cat`, `jq`, shell redirection, or ad hoc Python.

For one normalized record, use the transactional writer:

```bash
python3 scripts/create-db-document.py --legacy-research-profile <dtype> \
  --dataset <dataset> \
  --id <stable-id> \
  --title '<title>' \
  --data @data.json \
  --metadata @metadata.json
```

This script validates the document before writing, writes only to the canonical DB path, validates the complete corpus after writing, and rolls back the write if any invariant fails.

For a batch, create validated JSONL outside `db/`, then import it:

```bash
python3 scripts/starintel.py import records.jsonl
```

Use `--replace` only for an intentional correction or newer version of an existing `_id`. Use `--migrate` only for legacy input that must be normalized first.

`scripts/starintel.py create` generates canonical flat documents (`--fields`). Historical drafts require `--legacy-research-profile create`. The create command may be used to inspect or generate a draft document, but agents must not use `--output db/...`; normalized DB writes must go through `scripts/create-db-document.py` or `scripts/starintel.py import`.

## Database convention

Every normalized document must exist at exactly:

```text
db/<dtype>/<_id>.ndjson
```

The rules are absolute:

- the directory name equals the document's exact `dtype`;
- the filename equals the document's exact `_id` plus `.ndjson`;
- colons in `_id` remain literal;
- path separators are forbidden in `_id`;
- the file contains exactly one compact JSON object;
- the file ends with exactly one newline;
- duplicate normalized `_id` values are forbidden;
- relation endpoint IDs must resolve to normalized DB records, unless the endpoint is explicitly represented by the schema as unresolved.

A completed research pass updates at least one canonical machine-readable surface:

- `digs/<target>/<YYYY-MM-DD>-<slug>/starintel-documents.jsonl`; or
- `db/<dtype>/<_id>.ndjson`.

## Canonical dataset roots

Extend an existing dataset root. Do not create a second root because a company, project, product, alias, or spelling variant has another reasonable name.

Flock Safety research has exactly one canonical packet root:

```text
digs/flock/
```

All new Flock packets must be written beneath `digs/flock/<YYYY-MM-DD>-<slug>/`. Never create `digs/flock-safety/` or any other `digs/flock-*` sibling root. Before creating a new top-level directory under `digs/`, inspect existing roots and reuse the canonical subject root when one exists.

Directory canonicalization does not rename evidence identities. Stable StarIntel IDs such as `starintel:org:flock-safety`, dataset identifiers, source text, URLs, and historical migration provenance retain their evidence-backed values unless a separate identity migration explicitly requires a change.

## Email ingestion invariant

Every imported email artifact must produce the complete typed record set in the same research transaction:

1. a `source` document for the artifact and provenance;
2. an `email-message` document using the executable `email-message` dtype from `starintel_doc`;
3. `person` documents for the sender and every recipient;
4. `person` documents for explicit named people in the message body;
5. links from the email record to the source and person records through stable IDs.

When a displayed name cannot be resolved safely, create a source-scoped unresolved `person` document. Do not guess a legal identity, merge an ambiguous name into an existing person, or omit the person record. Statements in the message body remain attributed claims until independently corroborated.

An email import is not complete when it contains only an image, source record, generic `message`, summary, or investigation target.

## Social-content entity and relation invariant

Social, forum, chat, comment, feed, and other authored-content collection must preserve the graph represented by the source. Collecting content while leaving stable actors and directly observed relationships only as embedded strings is incomplete normalization.

For every collected artifact:

1. every stable observable account, handle, username, platform identifier, author identifier, or other source-backed actor identifier must be materialized as the canonical StarIntel entity/account/persona dtype that the executable schema provides;
2. every collected post, comment, reply, message, or equivalent authored object must link to its observed author entity through stable IDs;
3. every directly observed relationship supported by the source — including authorship, reply/parent relationships, mentions, links, membership/participation, source/community association, and dataset observation — must be materialized as canonical relation records when the executable schema provides a representation;
4. repeated observations of the same stable source identifier must resolve to the same canonical source-scoped entity rather than creating duplicate actors;
5. every entity and relation must preserve the exact source observation, collection provenance, timestamp/run lineage, and uncertainty needed to reproduce why the graph edge or node exists.

A collector must not keep `comment.author = "foo"` or an equivalent scalar while omitting the corresponding canonical entity and authorship relation when the schema supports them. Source-visible identifiers are observations; canonicalizing those observations into entity and relation records is part of ingestion, not a separate optional analysis step.

Entity creation does not by itself assert that two identifiers across different sources belong to the same real-world person. Cross-source candidate links must preserve evidence, confidence, contradictions, and alternate hypotheses, and ambiguous candidates must not be force-merged. When later enrichment confirms additional identity or entity relations, update the graph through the same canonical write/import and provenance path.

A social-content import is not complete when it contains only posts/comments/messages plus embedded usernames but omits the canonical actor/entity nodes or directly observed relations needed to reconstruct the source graph.

## Search and recursive target selection

Use the repository search engine rather than grepping individual records:

```bash
python3 scripts/starintel.py search '<terms>' \
  --dtype relation \
  --predicate founded \
  --with-location
```

After a pass, use the deterministic target selector:

```bash
python3 scripts/starintel.py select-targets \
  --query '<current subject>' \
  --limit 20 \
  --emit-documents \
  --output recursive-targets.jsonl
```

Any emitted target documents must still be imported through the canonical batch importer.

## Mandatory validation and merge gate

Performance-critical validation and site generation are Nim-first. CI checks out `lost-rob0t/starintel-doc.nim` at `.starintel-doc-nim`; local validation should use the same layout.

Before marking a pull request ready, approving it, or merging it, run:

```bash
nimble buildFast
bin/validate-for-merge --site
```

The gate verifies:

- strict validation of every canonical DB and packet document using the generated repository schema (during the 0.10.1 migration window both `0.9.0` and `0.10.1` envelopes validate);
- source-reference shape checks;
- creation of root-level `unverifed`, listing every document with an empty `sources` array;
- canonical packet discovery without treating generated partition shards as separate packets;
- JavaScript syntax checks when Node is available;
- full research-site generation through the Nim static-site engine;
- explicit topic minimums when supplied with `--topic-minimum TOPIC=COUNT`;
- the generated Pages content-size budget;
- `git diff --check` when a Git checkout is available.

Use `bin/starintel-validate --root . --require-sources` only when the current task explicitly requires every document to have at least one source. Empty-source records otherwise remain visible in `unverifed` without hiding them or silently dropping them.

## Never merge invalid documents

An agent must never merge, auto-merge, mark ready, or describe a document change as complete when any validation command or required GitHub check is failing, skipped, unavailable, or inconclusive.

If validation fails:

1. leave the pull request in draft state;
2. identify the exact invalid record or invariant;
3. fix or remove the invalid change;
4. rerun the complete merge gate;
5. merge only after the local gate and all required GitHub checks pass.

Do not merge invalid documents with a promise to repair them later. Do not bypass the validator, weaken the schema, add broad `additionalProperties`, or hide invalid values in `extensions` merely to make a check pass.

## Migration and update policy

Legacy records must be migrated with:

```bash
python3 scripts/migrate-starintel-v0.9.py --write
```

The migrator preserves unknown legacy values in `extensions.legacy.v0`; it does not silently discard them. After migration, run the Nim merge gate.

Existing IDs are stable:

- same `_id`, newer integer `version`: intentional replacement;
- same `_id`, same version, changed bytes: documented correction;
- different `_id`: new record;
- deletion: documented reason;
- schema change: migration plus full-corpus validation.

Keep contract ceilings, potential values, obligations, outlays, and recognized revenue as separate fields.

Generated `_site/`, `.generated/`, caches, and bytecode are never committed.

<!-- BEGIN STARINTEL FLEET CONTRACT -->
## StarIntel 15-worker fleet contract

This repository participates in the StarIntel hourly worker fleet.

- **GitHub connector is the repository control surface for fleet automation.** Use the connected GitHub connector to read current `AGENTS.md`, repository files, issues, pull requests, branches, diffs, comments, reviews, and CI/check state, and for permitted writes. Attempt the connector before claiming GitHub repository access or mutation is unavailable.
- **Canonical StarIntel document authority is 0.10.1 generated from Star Language.** The source of truth is `lost-rob0t/star-lang/specs/starintel/0.10.1/core.star` and its generated artifacts. Consumer repositories must consume/pin generated output; they must not maintain a competing handwritten schema or revive 0.9.x as canonical authority.
- **Respect worker ownership.** SL01-SL05 own Star Language/compiler/schema domains; PA06-PA09 own Pro Actors/collection runtimes; SS10-SS13 own server/runtime/router/persistence/security; IR14-IR15 own cross-repo integration and release admission.
- **One writer per branch.** Re-fetch exact head/base immediately before mutation. Reuse an existing retained branch/PR when it owns the task. Never force-push or overwrite concurrent work.
- **Evidence is exact-head.** Required CI/checks must be observed on the exact candidate SHA; pending, skipped, stale, foreign, mock-only, or unrun evidence is not green.
- **Scheduled fleet tasks stay enabled.** Repository work must not disable a scheduled worker unless the operator explicitly asks for that task to be disabled.

Repository-specific rules still apply; stricter local rules win unless they conflict with canonical StarIntel 0.10.1 authority or an explicit current operator instruction.
<!-- END STARINTEL FLEET CONTRACT -->
