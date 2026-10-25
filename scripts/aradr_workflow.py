"""Bounded ARADR method, invoked by a planner; never a queue or scheduler.

IssueQueue owns durable job identity. Prolog-RLM owns each semantic stage.
Outputs remain candidates; promotion is a separate trusted-host decision.
"""
from __future__ import annotations

import hashlib
import json
import math
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from scripts.auto_dig_request import render_body
from scripts.quasar_issue_queue import IssueQueue
from scripts.quasar_autodig_worker import LifecycleWaiting

ARADR_SOURCE = "starintel-labs/auto-research-harness@55c2b61fd9ff45d42382ad9407079cb75d94820a"
STAGES = ("research", "adversarial-review", "analysis", "design", "design-review")
WORKFLOWS = {"aradr": STAGES, "actor": ("research",), "model": ("analysis",)}
RECEIPT = "<!-- bounded-research-evidence:v1 -->"


def digest(value: object) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()).hexdigest()


@dataclass(frozen=True)
class Limits:
    depth: int = 2
    cycles: int = 1
    cost_usd: float = 0.10
    seconds_per_stage: float = 30.0

    def __post_init__(self):
        if (type(self.depth) is not int or not 0 <= self.depth <= 4
                or type(self.cycles) is not int or not 1 <= self.cycles <= 2
                or not math.isfinite(self.cost_usd) or not 0 < self.cost_usd <= 1
                or not math.isfinite(self.seconds_per_stage) or not 0 < self.seconds_per_stage <= 60):
            raise ValueError("invalid workflow limits")


def select(observation: dict, *, depth: int, ancestors: tuple[str, ...], limits: Limits) -> dict:
    """Deterministic gap/contradiction rule; policy precedes durable dispatch."""
    if (set(observation) != {"id", "objective", "sources", "gap", "contradiction", "collection_required"}
            or any(type(observation[k]) is not bool for k in ("gap", "contradiction", "collection_required"))
            or not isinstance(observation["sources"], list) or not observation["sources"]
            or len(observation["sources"]) > 32
            or any(not isinstance(s, str) or not s.strip() or len(s) > 512 for s in observation["sources"])
            or any(not isinstance(observation[k], str) or not observation[k].strip()
                   or len(observation[k]) > 8000 for k in ("id", "objective"))):
        raise ValueError("invalid observation/provenance")
    identity = digest(observation)
    if (type(depth) is not int or depth < 0 or depth >= limits.depth or len(ancestors) != depth
            or len(set(ancestors)) != len(ancestors) or identity in ancestors):
        raise ValueError("depth or cycle policy denied")
    route = ("aradr" if observation["contradiction"] else "actor" if observation["collection_required"]
             else "model" if observation["gap"] else None)
    if route is None:
        raise ValueError("no evidence gap")
    return {"workflow": route, "observation": observation, "observationDigest": identity,
            "depth": depth, "ancestors": list(ancestors), "limits": limits.__dict__,
            "stages": list(WORKFLOWS[route]), "sourceRevision": ARADR_SOURCE}


class WorkflowJobs:
    """One-shot adapter over the existing durable issue queue, no private job DB.

    Host supplies the existing lifecycle/fencing guard. No completion receipt
    is inferred from issue closure, model text or a correlation score.
    """
    def __init__(self, queue: IssueQueue, guard: Callable[[], None]):
        self.queue, self.guard = queue, guard

    def invoke(self, plan: dict) -> dict:
        self.guard()
        # Re-derive the plan before admitting untrusted/model-supplied selection.
        checked = select(plan["observation"], depth=plan["depth"],
                         ancestors=tuple(plan["ancestors"]), limits=Limits(**plan["limits"]))
        if checked != plan:
            raise ValueError("plan policy mismatch")
        job_id = "workflow:" + digest(plan)
        key, body = render_body(subject=plan["observation"]["objective"],
            goal="Execute the registered bounded workflow and return candidate evidence only.",
            scope="Use only host-authorized read capabilities and supplied provenance.",
            seed_sources="\n".join(plan["observation"]["sources"]),
            constraints="No canonical writes, accepted relations, implementation or publication.",
            completion="Return a bounded-research-evidence:v1 receipt; do not publish.",
            priority="normal", dedupe_key=job_id)
        issue = self.queue.find_by_request_key(key)
        if issue is None:
            issue = self.queue.create_issue(title="[Bounded workflow] " + plan["workflow"],
                body=body + "\n\n```json\n" + json.dumps({"jobId": job_id, "plan": plan}, sort_keys=True) + "\n```\n",
                labels=("bounded-research-workflow",))
        self.guard()
        issue = self.queue.refresh_issue(issue.number)
        if issue.state != "closed":
            raise LifecycleWaiting(f"bounded workflow issue #{issue.number} pending")
        for comment in reversed(issue.comments):
            if RECEIPT not in comment:
                continue
            result = json.loads(comment.split(RECEIPT, 1)[1])
            if (result.get("jobId") == job_id and result.get("planDigest") == digest(plan)
                    and result.get("status") == "candidate" and result.get("published") is False
                    and result.get("acceptedRelations") == [] and result.get("evidence")
                    and isinstance(result.get("stages"), list)
                    and [r.get("stage") for r in result["stages"]] == plan["stages"]
                    and result.get("stageDigests") == [digest(r) for r in result["stages"]]
                    and result.get("promotion") == "pending-independent-review-and-approval"):
                for record in result["stages"]:
                    validate_result({k: v for k, v in record.items() if k not in {"stage", "requestId"}},
                                    plan, plan["limits"]["cost_usd"] / len(plan["stages"]))
                    if record.get("requestId") != job_id + ":" + record["stage"]:
                        raise ValueError("stage identity mismatch")
                return result
        raise ValueError("closed workflow lacks a matching candidate evidence receipt")


class NativeStage:
    """Trusted native subprocess, controlled by the existing lifecycle guard."""
    def __init__(self, repo: Path, runtime: Path, *, entrypoint: Path | None = None):
        self.repo, self.runtime = repo.resolve(), runtime.resolve()
        # Trusted host/test configuration, never accepted in a model request.
        self.entrypoint = entrypoint.resolve() if entrypoint else self.repo / "agents/aradr_stage.pl"

    def __call__(self, request: dict, guard: Callable[[], None]) -> dict:
        guard()
        process = subprocess.Popen(["swipl", "-q", "-p", f"library={self.runtime / 'prolog'}",
            "-s", str(self.entrypoint)], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        try:
            import time
            deadline = time.monotonic() + request["seconds"] + 5
            payload = json.dumps(request)
            while True:
                guard()
                if time.monotonic() >= deadline:
                    raise TimeoutError("native stage timed out")
                try:
                    stdout, _ = process.communicate(payload, timeout=0.1)
                    break
                except subprocess.TimeoutExpired:
                    payload = None
            guard()
            if process.returncode != 0 or len(stdout) > 65536:
                raise ValueError("native stage failed")
            return json.loads(stdout)
        finally:
            if process.poll() is None:
                process.kill()
            process.wait()
            for stream in (process.stdin, process.stdout, process.stderr):
                if stream is not None:
                    stream.close()


def execute(plan: dict, job_id: str, stage_runner, guard: Callable[[], None]) -> dict:
    """One bounded invocation; durable dispatch remains the host's authority.

    Retry uses stable stage request IDs. The host must dedupe stage requests
    across crash recovery; this function creates no competing durable state.
    """
    checked = select(plan["observation"], depth=plan["depth"],
                     ancestors=tuple(plan["ancestors"]), limits=Limits(**plan["limits"]))
    if checked != plan or job_id != "workflow:" + digest(plan):
        raise ValueError("unadmitted workflow")
    if plan["workflow"] == "actor":
        raise ValueError("actor route requires the existing authorized collector executor")
    records = []
    cap = plan["limits"]["cost_usd"] / len(plan["stages"])
    for stage in plan["stages"]:
        guard()
        request = {"jobId": job_id, "requestId": job_id + ":" + stage,
                   "stage": stage, "observation": plan["observation"], "prior": records,
                   "costCap": cap, "seconds": plan["limits"]["seconds_per_stage"]}
        result = stage_runner(request, guard)
        guard()
        validate_result(result, plan, cap)
        records.append({"stage": stage, "requestId": request["requestId"], **result})
    return {"jobId": job_id, "planDigest": digest(plan), "status": "candidate",
            "evidence": plan["observation"]["sources"], "stages": records,
            "stageDigests": [digest(r) for r in records], "published": False,
            "acceptedRelations": [], "promotion": "pending-independent-review-and-approval"}


def validate_result(result: dict, plan: dict, cap: float) -> None:
    cost = result.get("costUsd")
    if (set(result) != {"text", "evidence", "costUsd"} or not isinstance(result["text"], str)
            or not result["text"].strip() or len(result["text"]) > 8000
            or not isinstance(cost, (int, float)) or isinstance(cost, bool)
            or not math.isfinite(cost) or not 0 <= cost <= cap
            or not isinstance(result["evidence"], list) or not result["evidence"]
            or any(s not in plan["observation"]["sources"] for s in result["evidence"])):
        raise ValueError("stage result failed budget/provenance validation")


class UncertainStage(RuntimeError):
    """Reservation exists but no durable result: do not repeat semantic I/O."""


class WorkflowApprovalRequired(RuntimeError):
    """Trusted review decision required before the design stage."""


class DurableWorkflowConsumer:
    """One invocation under the existing local actor StateStore authority.

    No scheduler, queue polling, distributed transaction or new state database.
    Guard is the existing lifecycle/lease check, not an authorization flag.
    """
    def __init__(self, state_store, stage_runner, guard):
        self.state_store, self.stage_runner, self.guard = state_store, stage_runner, guard

    def execute(self, plan: dict, job_id: str) -> dict:
        from decimal import Decimal
        self.guard()
        # execute validates the plan before the first runner admission.
        with self.state_store.workflow_transaction(self.guard) as (state, commit):
            jobs = state.setdefault("boundedWorkflows", {})
            job = jobs.get(job_id)
            if job is not None and job.get("planDigest") != digest(plan):
                raise ValueError("durable job identity mismatch")

            def admitted(request, guard):
                nonlocal job
                guard()
                if job is None:
                    job = {"planDigest": digest(plan), "stages": {},
                           "approval": "pending", "reservedUsd": "0"}
                    jobs[job_id] = job
                if request["stage"] == "design":
                    review_digest = digest(request["prior"])
                    review = job.get("reviewApproval")
                    if review is None:
                        review = {"digest": review_digest, "status": "pending"}
                        job["reviewApproval"] = review
                        commit()
                    if review["digest"] != review_digest:
                        raise ValueError("review artifacts changed after decision")
                    if review["status"] != "approved":
                        raise WorkflowApprovalRequired("design requires recorded independent review approval")
                key = request["requestId"]
                fingerprint = digest(request)
                previous = job["stages"].get(key)
                if previous is not None:
                    if previous["requestDigest"] != fingerprint:
                        raise ValueError("stage replay payload mismatch")
                    if previous["status"] == "completed":
                        return previous["result"]
                    raise UncertainStage("stage reserved without durable result; automatic retry denied")
                cap = Decimal(str(request["costCap"]))
                reserved = Decimal(job["reservedUsd"]) + cap
                if reserved > Decimal(str(plan["limits"]["cost_usd"])):
                    raise ValueError("durable workflow budget exhausted")
                job["reservedUsd"] = str(reserved)
                job["stages"][key] = {"requestDigest": fingerprint, "reservedUsd": str(cap),
                                      "status": "reserved"}
                commit()  # durable admission MUST precede any semantic I/O
                guard()
                result = self.stage_runner(request, guard)
                guard()
                validate_result(result, plan, request["costCap"])
                job["stages"][key].update(status="completed", result=result)
                commit()
                return result

            result = execute(plan, job_id, admitted, self.guard)
            job["candidate"] = result
            commit()
            return result


    def decide_review(self, job_id: str, artifact_digest: str, *, allow: bool,
                      actor: str, evidence: str) -> None:
        """Trusted host API; model output cannot call or grant this decision."""
        if type(allow) is not bool or not actor.strip() or not evidence.strip():
            raise ValueError("review decision requires actor and evidence")
        self.guard()
        with self.state_store.workflow_transaction(self.guard) as (state, commit):
            review = state["boundedWorkflows"][job_id]["reviewApproval"]
            if review["status"] != "pending" or review["digest"] != artifact_digest:
                raise ValueError("stale review decision")
            review.update(status="approved" if allow else "denied", actor=actor, evidence=evidence)
            commit()
