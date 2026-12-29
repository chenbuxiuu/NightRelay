"""Optional integration check against the installed Codex queue, with no account.

The reader owns an offline metadata fixture. The second process only queues
an item. No client starts a thread or calls turn/start. The receiver's local
placeholder provider cannot generate an answer. We verify only the handoff.
"""
from contextlib import contextmanager
import json
from pathlib import Path
import signal
import sqlite3
import subprocess
import tempfile
import time
import uuid

CODEX = Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
CONFIG = """
model = "nightrelay-test"
model_provider = "fixture"
web_search = "disabled"
[model_providers.fixture]
name = "Offline fixture"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
requires_openai_auth = false
[analytics]
enabled = false
[feedback]
enabled = false
"""


def require(condition, why):
    if not condition:
        raise RuntimeError(why)


def call(process, method, **params):
    request_id = str(uuid.uuid4())
    request = {"id": request_id, "method": method, "params": params}
    process.stdin.write(json.dumps(request) + "\n")
    process.stdin.flush()
    for line in process.stdout:
        packet = json.loads(line)
        if packet.get("id") == request_id:
            require("result" in packet, f"{method} failed: {packet.get('error')}")
            return packet["result"]
    raise RuntimeError(f"Codex disconnected during {method}")


@contextmanager
def client(home):
    # Inherit no API keys, user configuration, session IDs or remote endpoints.
    env = {
        "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home),
        "CODEX_HOME": str(home / ".codex"), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "en_US.UTF-8",
    }
    with subprocess.Popen(
        [str(CODEX), "app-server", "--stdio"], cwd=home, env=env, text=True,
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    ) as process:
        try:
            call(process, "initialize", clientInfo={"name": "nightrelay_test", "version": "1.2.0"},
                 capabilities={"experimentalApi": True})
            process.stdin.write('{"method":"initialized"}\n')
            process.stdin.flush()
            yield process
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.terminate()
                process.wait(timeout=4)


def fixture(home):
    root = home / ".codex"
    folder = root / "sessions/2026/12/27"
    folder.mkdir(parents=True)
    (root / "config.toml").write_text(CONFIG)
    thread_id, turn_id = str(uuid.uuid4()), str(uuid.uuid4())
    stamp = "2026-12-27T01:10:00.000Z"
    meta = {
        "id": thread_id, "session_id": thread_id, "cwd": str(home), "originator": "test_fixture",
        "cli_version": "0.180.0", "source": "cli", "model_provider": "fixture",
        "timestamp": stamp, "account_scoped": False, "history_mode": "paginated",
    }
    ids = {"turn_id": turn_id, "root_turn_id": turn_id, "started_at": 1798333800}
    records = [
        ("session_meta", meta),
        ("event_msg", dict(ids, type="task_started", collaboration_mode_kind="default")),
        ("event_msg", dict(ids, type="task_complete", completed_at=1798333805, duration_ms=5000,
                           error={"message": "Fixture quota exhausted", "codex_error_info": "usage_limit_exceeded"})),
    ]
    rollout = folder / f"rollout-2026-12-27T09-10-00-{thread_id}.jsonl"
    with rollout.open("w") as output:
        for index, (kind, payload) in enumerate(records):
            print(json.dumps({"timestamp": stamp, "ordinal": index, "type": kind, "payload": payload}), file=output)
    return thread_id, turn_id


def check(home):
    thread, failed = fixture(home)
    root = home / ".codex"
    target = {"threadId": thread}
    with client(home) as sender, client(home) as owner:
        def enqueue():
            token = str(uuid.uuid4())
            contents = [{"type": "text", "text": "Offline receipt fixture"}]
            item = call(sender, "thread/queue/add", **target, clientUserMessageId=token,
                        input=contents)["queuedSubmission"]
            require(item["clientUserMessageId"] == token, "Queue changed client ID")
            return item

        require(call(sender, "thread/queue/list", **target)["data"] == [], "Expected an empty queue")
        require((root / "queue_1.sqlite").exists() and (root / "state_5.sqlite").exists(), "CLI home missing")
        # Neither client owns the fixture yet. Only the sender's own item is withdrawn.
        pending = enqueue()
        require(call(owner, "thread/queue/list", **target)["data"] == [pending], "Queue not shared")
        removed = call(sender, "thread/queue/delete", **target, queuedSubmissionId=pending["id"])
        require(removed["deleted"] and not call(owner, "thread/queue/list", **target)["data"], "Withdrawal failed")
        print("PASS pending submission visible and withdrawn across processes")
        # Simulate the already loaded desktop with a separate app-server process.
        info = call(owner, "thread/resume", **target, modelProvider="fixture",
                    model="nightrelay-test", sandbox="read-only", excludeTurns=True)
        require(info["modelProvider"] == "fixture" and info["thread"]["id"] == thread, "Unexpected owner")
        last = call(sender, "thread/turns/list", **target, limit=1, sortDirection="desc", itemsView="notLoaded")["data"][0]
        require(last["id"] == failed and last["status"] == "failed" and
                last["error"]["codexErrorInfo"] == "usageLimitExceeded", "Unexpected prior turn")
        token = enqueue()["clientUserMessageId"]
        start = time.monotonic()
        history = root / "thread_history_1.sqlite"
        while time.monotonic() - start < 25:
            if history.exists():
                db = sqlite3.connect(f"{history.as_uri()}?mode=ro", uri=True)
                try:
                    matches = db.execute("""
                        SELECT turn_id FROM thread_items WHERE thread_id=? AND item_type='userMessage'
                        AND lower(json_extract(item_json, '$.clientId'))=?
                    """, (thread, token)).fetchall()
                finally:
                    db.close()
                if matches:
                    require(len(matches) == 1 and matches[0][0] != failed, "Missing or duplicate receipt")
                    require(not call(sender, "thread/queue/list", **target)["data"], "Queue not drained")
                    print(f"PASS original owner started one turn in {time.monotonic() - start:.1f}s")
                    return
            time.sleep(0.5)
        raise RuntimeError("No user message receipt in the original fixture within 25 seconds")


def timeout(_signum, _frame):
    raise TimeoutError("Queue protocol timed out")


if __name__ == "__main__":
    signal.signal(signal.SIGALRM, timeout)
    signal.alarm(50)
    with tempfile.TemporaryDirectory(prefix="nightrelay-fixture-") as temp:
        check(Path(temp).resolve())
