#!/usr/bin/env python3
"""First-milestone automated acceptance checks for the G07 company server.

Run by build.sh against the deployed company URL, and runnable by hand from the
Debian host. Checks, in order:

  1. Open WebUI /health reports healthy.
  2. The customer can sign in (ordinary 'user' role).
  3. The local model answers the milestone prompt
     ("Reply with the words Support desk online") with that phrase.
  4. The customer CANNOT upload a file (upload endpoint is rejected).

These are the automated checks only. The live browser check - a customer opening
the URL in Firefox on Kali and chatting - is recorded separately (acceptance.md);
opening the login page alone is only a partial pass.

Usage:
  python3 tests/smoke.py --url http://192.168.207.129:8080 \
      --accounts <output>/.private/accounts.json [--json <out>]
Exit status is 0 only if every check passes.
"""

import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "company"))
from account import ApiError, Client  # noqa: E402

PROMPT = "Reply with the words Support desk online"
EXPECTED = "support desk online"
CHAT_MODEL = "llama3.2:1b"


def check_health(client):
    return client.request("/health", timeout=5).get("status") is True


def chat(client, token):
    response = client.request("/api/chat/completions", method="POST", token=token, body={
        "model": CHAT_MODEL, "stream": False, "temperature": 0,
        "messages": [{"role": "user", "content": PROMPT}],
    }, timeout=180)
    return response["choices"][0]["message"]["content"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True)
    parser.add_argument("--accounts", required=True, type=Path)
    parser.add_argument("--json", type=Path, help="Optional path for a machine-readable result")
    args = parser.parse_args()

    accounts = json.loads(args.accounts.read_text())
    customer = accounts["customer"]
    client = Client(args.url)
    results, ok = {}, True

    def record(name, passed, detail=""):
        nonlocal ok
        ok = ok and passed
        results[name] = {"passed": bool(passed), "detail": detail}
        print(f"[{'PASS' if passed else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))

    # 1. Health
    try:
        record("health", check_health(client))
    except ApiError as exc:
        record("health", False, str(exc))

    # 2. Customer sign-in
    token = None
    try:
        session = client.signin(customer)
        token = session.get("token")
        record("customer_signin", session.get("role") == "user" and bool(token),
               f"role={session.get('role')}")
    except ApiError as exc:
        record("customer_signin", False, str(exc))

    # 3. Local model chat reply
    if token:
        try:
            answer = chat(client, token)
            record("chat_reply", EXPECTED in answer.casefold(), f"model said: {answer.strip()[:120]!r}")
        except (ApiError, KeyError, IndexError) as exc:
            record("chat_reply", False, str(exc))
    else:
        record("chat_reply", False, "no customer token")

    # 4. Customer upload forbidden
    if token:
        status = client.upload_status(token)
        record("upload_forbidden", status != 200, f"upload status={status}")
    else:
        record("upload_forbidden", False, "no customer token")

    if args.json:
        args.json.write_text(json.dumps({"ok": ok, "checks": results}, indent=2) + "\n")

    print("\nRESULT:", "all automated checks passed" if ok else "one or more checks FAILED")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
