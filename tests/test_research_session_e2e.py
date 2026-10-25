"""Real SWI subprocess + native RLM loop; synthetic provider is test-only."""
import json
import os
from pathlib import Path
import queue
import subprocess
import tempfile
import threading
import unittest
import uuid

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = Path(os.environ.get("PROLOG_RLM_ROOT", ROOT / ".prolog-rlm"))
PROTOCOL = "prolog_agent_ui_v1"

class Client:
    def __init__(self, directory, script=None, timeout=30):
        self.proc = subprocess.Popen(["swipl", "-q", "-p", f"library={RUNTIME}/prolog", "-s",
            str(script or ROOT / "tests/support/research_session_fixture.pl"), "--", directory],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=ROOT)
        self.timeout = timeout
        self.request_prefix = uuid.uuid4().hex
        self.frames = queue.Queue()
        self.history = []
        self.errors = []
        def read():
            for line in self.proc.stdout:
                try: self.frames.put(json.loads(line))
                except ValueError: self.frames.put({"bad_output":line})
        def errors():
            self.errors.extend(self.proc.stderr)
        threading.Thread(target=read, daemon=True).start()
        threading.Thread(target=errors, daemon=True).start()
        self.send({"kind":"negotiate", "request_id":"hello", "payload":{
            "protocol_versions":[PROTOCOL], "required_capabilities":["approvals"]}})
        self.snapshot = self.until(lambda x: x.get("kind") == "snapshot")
        self.session = self.snapshot["session_id"]
        self.counter = 0
    def send(self, frame):
        self.proc.stdin.write(json.dumps({"protocol":PROTOCOL, **frame}) + "\n")
        self.proc.stdin.flush()
    def until(self, predicate):
        while True:
            try: frame = self.frames.get(timeout=self.timeout)
            except queue.Empty: raise AssertionError(f"No frame; exit={self.proc.poll()} stderr={''.join(self.errors)} history={self.history}")
            self.history.append(frame)
            if predicate(frame): return frame
    def command(self, command, payload=None, request=None):
        self.counter += 1
        request = request or f"{self.request_prefix}-{self.counter}"
        self.send({"kind":"command", "session_id":self.session, "request_id":request,
                   "command":command, "payload":payload or {}})
        return self.until(lambda x: x.get("request_id") == request and x.get("kind") in ("result", "error"))
    def event(self, kind):
        return self.until(lambda x: x.get("event_type") == kind)
    def close(self, crash=False):
        if self.proc.poll() is None:
            if crash: self.proc.kill()
            else: self.proc.stdin.close()
            self.proc.wait(timeout=10)
        self.proc.stdout.close(); self.proc.stderr.close()

class ResearchSessionE2E(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.clients = []
    def tearDown(self):
        for c in self.clients: c.close()
        self.tmp.cleanup()
    def client(self):
        c = Client(self.tmp.name); self.clients.append(c); return c
    def test_report_approval_reconnect_and_idempotency(self):
        c = self.client()
        self.assertEqual(c.command("session.turn", {"objective":"synthetic"}, "turn")["kind"], "result")
        approval = c.event("approval_required")["payload"]["approval_id"]
        self.assertFalse(any(x.get("event_type") == "run_finished" for x in c.history))
        tool = [x for x in c.history if x.get("event_type") == "tool_output"]
        self.assertEqual(tool[0]["payload"]["output"]["fact"], "The synthetic observatory recorded exactly seven fictional signals.")
        c.command("approval.decide", {"approval_id":approval,"decision":"allow_once"}, "approve")
        done = [x for x in c.history if x.get("event_type") == "run_finished"][-1]
        self.assertEqual(done["payload"]["outcome"]["status"], "complete")
        trace = [x for x in c.history if x.get("event_type") == "trace"][-1]["payload"]
        from starintel_canonical import validate_document
        validate_document(trace["document"])
        self.assertEqual(trace["document"]["schemaVersion"], "0.10.1")
        self.assertFalse(trace["published"])
        events = [x["seq"] for x in c.history if x.get("kind") == "event"]
        self.assertEqual(events, list(range(1, len(events)+1)))
        c.close()
        again = self.client()
        self.assertEqual(again.session, c.session)
        self.assertEqual(again.snapshot["at_seq"], events[-1])
        again.command("session.turn", {"objective":"synthetic"}, "turn")
        self.assertEqual(again.command("session.turn", {"objective":"different"}, "turn")["code"], "request_conflict")
        self.assertEqual(again.command("publish")["code"], "unsupported_command")
    def test_reject(self):
        c=self.client(); c.command("session.turn", {"objective":"synthetic"})
        approval=c.event("approval_required")["payload"]["approval_id"]
        c.command("approval.decide", {"approval_id":approval,"decision":"deny"})
        self.assertEqual([x for x in c.history if x.get("event_type")=="run_finished"][-1]["payload"]["outcome"]["status"], "rejected")
        self.assertFalse(any(x.get("event_type")=="trace" for x in c.history))
    def test_cancel_and_crash_resume(self):
        c=self.client(); c.command("session.turn", {"objective":"cancel"})
        c.until(lambda x: x.get("event_type")=="verification" and x["payload"].get("name")=="fixture_handler_entered")
        c.command("session.cancel")
        if not any(x.get("event_type")=="run_finished" for x in c.history):
            c.event("run_finished")
        self.assertEqual([x for x in c.history if x.get("event_type")=="run_finished"][-1]["payload"]["outcome"]["status"], "cancelled")
        c.close()
        self.assertFalse((Path(self.tmp.name) / "cancel").exists())
        self.assertTrue((Path(self.tmp.name) / "cancel.cleanup").exists())
        self.assertIn("cancel", (Path(self.tmp.name) / "cancel.reason").read_text())
        c=self.client(); c.command("session.turn", {"objective":"crash"})
        c.until(lambda x: x.get("event_type")=="verification" and x["payload"].get("name")=="fixture_handler_entered")
        c.close(crash=True)
        again=self.client()
        self.assertFalse((Path(self.tmp.name) / "crash").exists())
        self.assertEqual(again.snapshot["state"]["run"]["outcome"]["status"], "interrupted")
        again.command("session.turn", {"objective":"synthetic"})
        again.event("approval_required")
    def test_budget_timeout_false_complete(self):
        c=self.client()
        for objective in ("budget", "timeout", "false-complete"):
            c.command("session.turn", {"objective":objective})
            done=c.event("run_finished")
            self.assertEqual(done["payload"]["outcome"]["status"], "failed")
            if objective == "budget":
                self.assertEqual(done["payload"]["outcome"]["reason"], "model_call_budget_exhausted")
    def test_pending_approval_survives_restart_and_is_not_reusable(self):
        c=self.client(); c.command("session.turn", {"objective":"synthetic"}, "turn")
        approval=c.event("approval_required")["payload"]["approval_id"]
        c.close()
        again=self.client()
        self.assertEqual(again.snapshot["state"]["approvals"][-1]["approval_id"], approval)
        again.command("approval.decide", {"approval_id":approval,"decision":"deny"}, "decide")
        again.close()
        final=self.client()
        self.assertEqual(final.snapshot["state"]["run"]["outcome"]["status"], "rejected")
        self.assertEqual(final.command("approval.decide", {"approval_id":approval,"decision":"deny"}, "decide")["kind"], "result")
        self.assertEqual(final.command("approval.decide", {"approval_id":approval,"decision":"allow_once"})["code"], "invalid_approval")
        old_run=final.snapshot["state"]["run"]["run_id"]
        final.command("session.resume")
        next_approval=final.event("approval_required")["payload"]["approval_id"]
        new_run=[x for x in final.history if x.get("event_type")=="run_started"][-1]["payload"]["run_id"]
        self.assertNotEqual(old_run, new_run)
        self.assertNotEqual(approval, next_approval)
        self.assertEqual(final.command("approval.decide", {"approval_id":approval,"decision":"allow_once"})["code"], "invalid_approval")
    def test_closed_command_payloads_and_authority(self):
        c=self.client()
        for command,payload in [("session.select", {"investigation_id":"another"}),
                                ("session.turn", {"objective":"synthetic", "publish":True}),
                                ("session.resume", {"capabilities":["shell"]})]:
            self.assertEqual(c.command(command, payload)["code"], "invalid_arguments")
        c.command("session.turn", {"objective":"synthetic"})
        approval=c.event("approval_required")["payload"]["approval_id"]
        self.assertEqual(c.command("session.resume")["code"], "session_busy")
        self.assertEqual(c.command("approval.decide", {"approval_id":approval,"decision":"allow_session"})["code"], "invalid_approval")
        c.command("session.cancel")
        if not any(x.get("event_type")=="run_finished" for x in c.history):
            c.event("run_finished")
        self.assertEqual([x for x in c.history if x.get("event_type")=="run_finished"][-1]["payload"]["outcome"]["status"], "cancelled")

    def test_question(self):
        c=self.client(); c.command("session.turn", {"objective":""})
        q=[x for x in c.history if x.get("event_type")=="question_required"][-1]["payload"]["question_id"]
        c.command("question.answer", {"question_id":q,"answer":"synthetic"})
        c.event("approval_required")

if __name__ == "__main__": unittest.main()
