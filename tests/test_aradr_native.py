"""Actual SWI/direct runtime with controlled model I/O; never a live provider."""
import json
import os
from pathlib import Path
import shutil
import unittest

from scripts.aradr_workflow import NativeStage, WorkflowApprovalRequired, UncertainStage
from scripts.quasar_autodig_worker import LifecycleSuspended
from tests import test_aradr_workflow as fixtures


@unittest.skipUnless(shutil.which('swipl'), 'SWI-Prolog is not installed')
class NativeWorkflowTests(unittest.TestCase):
    setUp = fixtures.DurableWorkflowTests.setUp
    consumer = fixtures.DurableWorkflowTests.consumer
    finish = fixtures.DurableWorkflowTests.finish
    def native(self):
        repo = Path(__file__).resolve().parents[1]
        runtime = Path(os.environ.get('PROLOG_RLM_SOURCE', repo / '.prolog-rlm'))
        return NativeStage(repo, runtime, entrypoint=repo / 'tests/support/aradr_stage_fixture.pl')

    def test_native_stages_review_pause_resume_and_replay(self):
        calls = []
        native = self.native()
        def stage(r, g): calls.append(r['stage']); return native(r, g)
        with self.assertRaises(WorkflowApprovalRequired):
            self.consumer(stage).execute(self.plan, self.job)
        self.assertEqual(calls, ['research', 'adversarial-review', 'analysis'])
        result = self.finish(self.consumer(stage))
        self.assertEqual(calls, self.plan['stages'])
        before = list(calls)
        self.assertEqual(self.consumer(stage).execute(self.plan, self.job), result)
        self.assertEqual(calls, before)
        self.assertEqual(result['acceptedRelations'], [])
        self.assertFalse(result['published'])

    def test_native_cancellation_blocks_replay_after_handler_entry(self):
        from scripts.aradr_workflow import Limits, digest, select
        marker = Path(self.directory.name) / 'native-entered'
        obs = self.plan['observation'].copy()
        obs.update(id='synthetic:block', objective=str(marker))
        plan = select(obs, depth=0, ancestors=(), limits=Limits(seconds_per_stage=10))
        job = 'workflow:' + digest(plan)
        def guard():
            if marker.exists(): raise LifecycleSuspended('cancel at native model boundary')
        with self.assertRaises(LifecycleSuspended):
            self.consumer(self.native(), guard).execute(plan, job)
        with self.assertRaises(UncertainStage):
            self.consumer(self.native()).execute(plan, job)
        self.assertEqual(self.store.load()['boundedWorkflows'][job]['reservedUsd'], '0.02')

    def test_native_process_crash_leaves_uncertain_stage_without_replay(self):
        from scripts.aradr_workflow import Limits, digest, select
        obs = self.plan['observation'].copy()
        obs['id'] = 'synthetic:crash'
        plan = select(obs, depth=0, ancestors=(), limits=Limits())
        job = 'workflow:' + digest(plan)
        with self.assertRaises(ValueError): self.consumer(self.native()).execute(plan, job)
        before = self.path.read_bytes()
        with self.assertRaises(UncertainStage): self.consumer(self.native()).execute(plan, job)
        self.assertEqual(self.path.read_bytes(), before)


if __name__ == '__main__': unittest.main()
