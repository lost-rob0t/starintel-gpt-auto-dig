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


class DurableWorkflowTests(unittest.TestCase):
    def setUp(self):
        import tempfile
        from pathlib import Path
        from agents.auto_dig_service import StateStore, default_state
        from tests.test_auto_dig_service import make_config
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / 'actor.json'
        self.path.write_text(json.dumps(default_state()))
        self.store = StateStore(make_config(state_file=self.path, dry_run=False), None)
        self.plan = select(observation(), depth=0, ancestors=(), limits=Limits())
        self.job = 'workflow:' + digest(self.plan)

    def consumer(self, stage=fixture_stage, guard=lambda: None):
        from scripts.aradr_workflow import DurableWorkflowConsumer
        return DurableWorkflowConsumer(self.store, stage, guard)

    def finish(self, consumer):
        from scripts.aradr_workflow import WorkflowApprovalRequired
        try:
            return consumer.execute(self.plan, self.job)
        except WorkflowApprovalRequired:
            review = self.store.load()['boundedWorkflows'][self.job]['reviewApproval']
            try:
                consumer.decide_review(self.job, review['digest'], allow=True,
                                       actor='synthetic-reviewer', evidence='synthetic:review')
            except ValueError:
                if self.store.load()['boundedWorkflows'][self.job]['reviewApproval']['status'] != 'approved':
                    raise
            return consumer.execute(self.plan, self.job)

    def test_reconnect_replays_completed_without_execution_or_budget_change(self):
        calls = []
        def stage(r, g): calls.append(r['requestId']); return fixture_stage(r, g)
        result = self.finish(self.consumer(stage))
        before = self.path.read_bytes()
        self.assertEqual(self.consumer(stage).execute(self.plan, self.job), result)
        self.assertEqual(len(calls), 5)
        self.assertEqual(self.path.read_bytes(), before)
        state = self.store.load()['boundedWorkflows'][self.job]
        self.assertEqual(state['reservedUsd'], '0.10')
        self.assertEqual(state['approval'], 'pending')
        self.assertEqual(state['candidate']['acceptedRelations'], [])

    def test_crash_after_reservation_never_repeats_or_refunds(self):
        from scripts.aradr_workflow import UncertainStage
        calls = []
        class Crash(BaseException): pass
        def stage(r, g): calls.append(r['requestId']); raise Crash()
        with self.assertRaises(Crash): self.consumer(stage).execute(self.plan, self.job)
        before = self.path.read_bytes()
        with self.assertRaises(UncertainStage): self.consumer(stage).execute(self.plan, self.job)
        self.assertEqual(len(calls), 1)
        self.assertEqual(self.path.read_bytes(), before)
        self.assertEqual(self.store.load()['boundedWorkflows'][self.job]['reservedUsd'], '0.02')

    def test_crash_after_one_completed_stage_retains_evidence(self):
        from scripts.aradr_workflow import UncertainStage
        calls = []
        def stage(r, g):
            calls.append(r['stage'])
            if r['stage'] == 'adversarial-review': raise RuntimeError('crash')
            return fixture_stage(r, g)
        with self.assertRaises(RuntimeError): self.consumer(stage).execute(self.plan, self.job)
        with self.assertRaises(UncertainStage): self.consumer(stage).execute(self.plan, self.job)
        self.assertEqual(calls, ['research', 'adversarial-review'])
        record = self.store.load()['boundedWorkflows'][self.job]
        self.assertEqual(record['reservedUsd'], '0.04')
        self.assertEqual(record['stages'][self.job+':research']['result']['evidence'], observation()['sources'])

    def test_cancellation_after_call_retains_uncertain_reservation(self):
        from scripts.aradr_workflow import UncertainStage
        cancelled = []
        def guard():
            if cancelled: raise LifecycleSuspended('cancelled')
        def stage(r, g): cancelled.append(True); return fixture_stage(r, lambda: None)
        with self.assertRaises(LifecycleSuspended): self.consumer(stage, guard).execute(self.plan, self.job)
        with self.assertRaises(UncertainStage): self.consumer().execute(self.plan, self.job)

    def test_actor_state_save_preserves_workflow_authority(self):
        from agents.auto_dig_service import default_state
        result = self.finish(self.consumer())
        self.store.save(default_state())
        self.assertEqual(self.store.load()['boundedWorkflows'][self.job]['candidate'], result)

    def test_invalid_plan_or_remote_store_never_executes(self):
        from agents.auto_dig_service import StateStore
        from tests.test_auto_dig_service import make_config
        from scripts.aradr_workflow import DurableWorkflowConsumer
        with self.assertRaises(ValueError):
            self.consumer().execute({**self.plan, 'stages': ['design']}, self.job)
        self.assertNotIn('boundedWorkflows', self.store.load())
        with self.assertRaises(RuntimeError):
            DurableWorkflowConsumer(StateStore(make_config(), None), fixture_stage, lambda: None).execute(self.plan, self.job)

    def test_concurrent_consumers_execute_each_stage_once(self):
        from concurrent.futures import ThreadPoolExecutor
        import time
        calls = []
        def stage(r, g):
            calls.append(r['requestId'])
            time.sleep(0.01)
            return fixture_stage(r, g)
        with ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(self.finish, self.consumer(stage)) for _ in range(2)]
            self.assertEqual(futures[0].result(), futures[1].result())
        self.assertEqual(len(calls), 5)
        self.assertEqual(self.store.load()['boundedWorkflows'][self.job]['reservedUsd'], '0.10')

    def test_native_adapter_cancellation_kills_and_reaps_actual_child(self):
        import subprocess
        import sys
        from pathlib import Path
        from unittest.mock import patch
        from scripts.aradr_workflow import NativeStage
        original = subprocess.Popen
        children = []
        def harmless_child(*args, **kwargs):
            child = original([sys.executable, '-c', 'import time; time.sleep(30)'], **kwargs)
            children.append(child)
            return child
        checks = []
        def guard():
            checks.append(1)
            if len(checks) >= 3: raise LifecycleSuspended('cancelled')
        with patch('scripts.aradr_workflow.subprocess.Popen', side_effect=harmless_child):
            with self.assertRaises(LifecycleSuspended):
                NativeStage(Path('.'), Path('.')).__call__({'seconds': 1}, guard)
        self.assertIsNotNone(children[0].returncode)


    def test_review_decision_denial_and_stale_digest_never_run_design(self):
        from scripts.aradr_workflow import WorkflowApprovalRequired
        calls = []
        def stage(r, g): calls.append(r['stage']); return fixture_stage(r, g)
        consumer = self.consumer(stage)
        with self.assertRaises(WorkflowApprovalRequired): consumer.execute(self.plan, self.job)
        review = self.store.load()['boundedWorkflows'][self.job]['reviewApproval']
        with self.assertRaises(ValueError):
            consumer.decide_review(self.job, 'wrong-digest', allow=True, actor='reviewer', evidence='review')
        consumer.decide_review(self.job, review['digest'], allow=False, actor='reviewer', evidence='veto')
        with self.assertRaises(WorkflowApprovalRequired): consumer.execute(self.plan, self.job)
        self.assertEqual(calls, ['research', 'adversarial-review', 'analysis'])
        self.assertEqual(self.store.load()['boundedWorkflows'][self.job]['reservedUsd'], '0.06')
