"""Opt-in real model acceptance. Synthetic source tool only; no publication."""
import json
import os
from pathlib import Path
import tempfile
from test_research_session_e2e import Client, ROOT


def main():
    if os.environ.get("AUTO_DIG_REAL_MODEL_ACCEPTANCE") != "1":
        print(json.dumps({"status":"blocked", "reason":"explicit_real_model_opt_in_required"}))
        return 78
    if os.environ.get("AUTO_DIG_LLM_ENDPOINT"):
        available = bool(os.environ.get("AUTO_DIG_LLM_API_KEY"))
    else:
        available = bool(os.environ.get("OPENROUTER_API_KEY"))
    if not available:
        print(json.dumps({"status":"blocked", "reason":"authorized_provider_credentials_missing"}))
        return 78
    from starintel_canonical import validate_document
    receipts = []
    with tempfile.TemporaryDirectory(prefix="autodig-live-synthetic-") as directory:
        c = Client(directory, script=ROOT / "tests/support/research_session_real_model.pl", timeout=120)
        try:
            for decision in ("deny", "allow_once"):
                offset = len(c.history)
                c.command("session.turn", {"objective":"synthetic real-model acceptance"})
                approval = c.until(lambda f: f.get("event_type") in ("approval_required", "run_finished"))
                assert approval.get("event_type") == "approval_required", "native research failed before approval"
                frames = c.history[offset:]
                sources = [f["payload"]["output"] for f in frames if f.get("event_type") == "tool_output"]
                assert len(sources) == 1, "real model must use exactly one synthetic tool observation"
                source = sources[0]
                report = approval["payload"]["diff"]["content"]
                assert source["nonce"] in report and source["url"] in report, "report lacks tool-only evidence"
                c.command("approval.decide", {"approval_id":approval["payload"]["approval_id"], "decision":decision})
                frames = c.history[offset:]
                terminal = [f["payload"]["outcome"] for f in frames if f.get("event_type") == "run_finished"][-1]
                assert terminal["status"] == ("complete" if decision == "allow_once" else "rejected")
                assert terminal["published"] is False
                if decision == "allow_once":
                    artifact = [f["payload"] for f in frames if f.get("event_type") == "trace"][-1]
                    validate_document(artifact["document"])
                    assert source["nonce"] in artifact["document"]["description"]
                usage = [f["payload"] for f in frames if f.get("event_type") == "usage"]
                receipts.append({"lane":"real-model/synthetic-tools", "model":"z-ai/glm-5.3-flash",
                                 "status":terminal["status"], "tool_observations":len(sources), "usage":usage})
        finally:
            c.close()
    print(json.dumps({"status":"passed", "published":False, "receipts":receipts}))
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
