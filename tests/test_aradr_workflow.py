import json
import unittest
from scripts.aradr_workflow import Limits, WorkflowJobs, RECEIPT, digest, execute, select
from scripts.quasar_issue_queue import IssueSnapshot
from scripts.quasar_autodig_worker import LifecycleWaiting, LifecycleSuspended


class Queue:
    def __init__(self): self.issue = None; self.creates = 0
    def find_by_request_key(self, key): return self.issue
    def create_issue(self, **kw):
        self.creates += 1
        self.issue = IssueSnapshot(1, "open", kw["title"], kw["body"], ())
        return self.issue
    def refresh_issue(self, number): return self.issue


def observation(**changes):
    return dict(id="synthetic:one", objective="Resolve synthetic sensor discrepancy",
                sources=["synthetic:source-a", "synthetic:source-b"], gap=True,
                contradiction=True, collection_required=False, **changes)


def fixture_stage(request, guard):
    guard()
    return dict(text="Synthetic stage: " + request["stage"],
                evidence=request["observation"]["sources"], costUsd=0.001)


class WorkflowTests(unittest.TestCase):
    def test_synthetic_rule_dispatch_evidence_and_reconnect(self):
        plan = select(observation(), depth=0, ancestors=(), limits=Limits())
        queue = Queue(); jobs = WorkflowJobs(queue, lambda: None)
        with self.assertRaises(LifecycleWaiting): jobs.invoke(plan)
        with self.assertRaises(LifecycleWaiting): WorkflowJobs(queue, lambda: None).invoke(plan)
        self.assertEqual(queue.creates, 1)
        result = execute(plan, "workflow:" + digest(plan), fixture_stage, lambda: None)
        self.assertEqual([s["stage"] for s in result["stages"]], plan["stages"])
        queue.issue = IssueSnapshot(1, "closed", queue.issue.title, queue.issue.body,
                                    (RECEIPT + json.dumps(result),))
        self.assertEqual(jobs.invoke(plan), result)
        self.assertEqual(result["acceptedRelations"], [])
        self.assertFalse(result["published"])
        self.assertIn("pending", result["promotion"])

    def test_route_policy(self):
        obs = observation(); obs["contradiction"] = False
        self.assertEqual(select(obs, depth=0, ancestors=(), limits=Limits())["workflow"], "model")
        obs["collection_required"] = True
        self.assertEqual(select(obs, depth=0, ancestors=(), limits=Limits())["workflow"], "actor")
        for depth, ancestors in [(2, ()), (0, (digest(obs),))]:
            with self.assertRaises(ValueError): select(obs, depth=depth, ancestors=ancestors, limits=Limits())

    def test_failure_closed(self):
        plan = select(observation(), depth=0, ancestors=(), limits=Limits())
        for patch in [{"costUsd": 1}, {"costUsd": float("nan")},
                      {"evidence": ["invented:source"]}, {"text": ""}]:
            def stage(r, g): return {**fixture_stage(r, g), **patch}
            with self.assertRaises(ValueError): execute(plan, "workflow:"+digest(plan), stage, lambda: None)
        bad = {**plan, "stages": ["design"]}
        with self.assertRaises(ValueError): WorkflowJobs(Queue(), lambda: None).invoke(bad)

    def test_cancellation_uses_host_guard(self):
        plan = select(observation(), depth=0, ancestors=(), limits=Limits())
        calls = []
        def guard():
            calls.append(1)
            if len(calls) == 3: raise LifecycleSuspended("cancelled")
        with self.assertRaises(LifecycleSuspended):
            execute(plan, "workflow:"+digest(plan), fixture_stage, guard)
        self.assertEqual(len(calls), 3)

    def test_closed_without_receipt_is_not_complete(self):
        plan = select(observation(), depth=0, ancestors=(), limits=Limits())
        queue = Queue(); queue.issue = IssueSnapshot(1, "closed", "done", "", ())
        with self.assertRaises(ValueError): WorkflowJobs(queue, lambda: None).invoke(plan)


if __name__ == "__main__": unittest.main()
