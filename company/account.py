#!/usr/bin/env python3
"""Per-instance account handling for the G07 company server (first milestone).

Subcommands (run by build.sh; secrets travel via files/stdin, never argv):

  init     <accounts.json>                 Generate admin + one customer, random
                                           passwords and the signing key. Mode 600.
  envfile  <accounts.json>                 Print /opt/rag/.env to stdout (secret
                                           key + admin bootstrap) for piping over SSH.
  provision<accounts.json> --url URL       Bootstrap the admin, create the single
                                           ordinary customer, confirm the customer
                                           cannot upload files.
  handoff  <accounts.json> --url AUTH_URL --out FILE
                                           Write the student's customer-login.json.

No account passwords are printed to stdout or logs.
"""

import argparse
import json
import os
from pathlib import Path
import secrets
import sys
import urllib.error
import urllib.request

AUTH = "/api/v1/auths"
FILES = "/api/v1/files/"
TIMEOUT = 30


class ApiError(RuntimeError):
    def __init__(self, method, path, status):
        self.status = status
        super().__init__(f"Open WebUI {method} {path.split('?')[0]} failed ({status}).")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


class Client:
    def __init__(self, base_url):
        self.base_url = base_url.rstrip("/")
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def request(self, path, *, method="GET", token=None, body=None,
                content_type="application/json", timeout=TIMEOUT):
        headers = {"Content-Type": content_type}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        if isinstance(body, dict):
            body = json.dumps(body).encode()
        req = urllib.request.Request(self.base_url + path, data=body, headers=headers, method=method)
        try:
            with self.opener.open(req, timeout=timeout) as response:
                return json.load(response)
        except urllib.error.HTTPError as exc:
            raise ApiError(method, path, exc.code) from None
        except (OSError, ValueError) as exc:
            raise ApiError(method, path, type(exc).__name__) from None

    def signin(self, account):
        return self.request(AUTH + "/signin", method="POST",
                            body={"email": account["email"], "password": account["password"]})

    def signup(self, account):
        return self.request(AUTH + "/signup", method="POST", body={
            "name": account["name"], "email": account["email"], "password": account["password"]})

    def add_user(self, admin_token, account, role="user"):
        return self.request(AUTH + "/add", method="POST", token=admin_token, body={
            "name": account["name"], "email": account["email"],
            "password": account["password"], "role": role})

    def upload_status(self, token, filename="probe.txt", content="probe"):
        """Attempt a file upload as this user; return the HTTP status (or error name)."""
        boundary = "g07" + secrets.token_hex(16)
        data = (
            f"--{boundary}\r\nContent-Disposition: form-data; name=\"file\"; "
            f"filename=\"{filename}\"\r\nContent-Type: text/plain\r\n\r\n{content}\r\n"
            f"--{boundary}--\r\n"
        ).encode()
        try:
            self.request(FILES, method="POST", token=token, body=data,
                        content_type=f"multipart/form-data; boundary={boundary}")
            return 200
        except ApiError as exc:
            return exc.status


def write_json(path, value, mode=0o600):
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode), "w") as stream:
        json.dump(value, stream, indent=2)
        stream.write("\n")
    tmp.replace(path)


def load(path):
    accounts = json.loads(Path(path).read_text())
    for role in ("admin", "customer"):
        account = accounts[role]
        for field in ("name", "email", "password"):
            if not isinstance(account.get(field), str) or not account[field]:
                raise ValueError(f"Incomplete credentials for {role}.")
    if not accounts.get("secret_key"):
        raise ValueError("Missing signing key in the accounts file.")
    return accounts


def cmd_init(args):
    path = Path(args.accounts)
    if path.exists():
        load(path)  # Idempotent: keep existing per-instance credentials.
        return
    accounts = {
        "admin": {"name": "Instructor", "email": "instructor@lab.invalid"},
        "customer": {"name": "Customer", "email": "customer@lab.invalid"},
        "secret_key": secrets.token_hex(32),
    }
    for role in ("admin", "customer"):
        accounts[role]["password"] = secrets.token_urlsafe(24)
    write_json(path, accounts)


def cmd_envfile(args):
    accounts = load(args.accounts)
    # Printed to stdout for piping straight into /opt/rag/.env over SSH.
    sys.stdout.write(
        f"WEBUI_SECRET_KEY={accounts['secret_key']}\n"
        f"WEBUI_ADMIN_EMAIL={accounts['admin']['email']}\n"
        f"WEBUI_ADMIN_NAME={accounts['admin']['name']}\n"
        f"WEBUI_ADMIN_PASSWORD={accounts['admin']['password']}\n"
    )


def cmd_provision(args):
    accounts = load(args.accounts)
    client = Client(args.url)

    # 1. Admin: sign in if already bootstrapped (WEBUI_ADMIN_* or resume),
    #    otherwise create the first user (always allowed, becomes admin).
    try:
        admin = client.signin(accounts["admin"])
    except ApiError:
        try:
            client.signup(accounts["admin"])
        except ApiError as exc:
            sys.exit(f"Could not bootstrap the admin account: {exc}")
        admin = client.signin(accounts["admin"])
    if admin.get("role") != "admin" or not admin.get("token"):
        sys.exit("First account is not an administrator; check the company image configuration.")

    # 2. The single ordinary customer.
    try:
        customer = client.signin(accounts["customer"])
    except ApiError:
        client.add_user(admin["token"], accounts["customer"], role="user")
        customer = client.signin(accounts["customer"])
    if customer.get("role") != "user" or not customer.get("token"):
        sys.exit("Customer account was not created as an ordinary user.")

    # 3. Confirm customer file uploads are disabled.
    status = client.upload_status(customer["token"])
    if status == 200:
        sys.exit("Customer file upload succeeded but must be disabled for the first milestone.")
    print(f"Customer created; upload attempt correctly rejected (status {status}).")


def cmd_handoff(args):
    accounts = load(args.accounts)
    write_json(Path(args.out), {
        "url": args.url,
        "email": accounts["customer"]["email"],
        "password": accounts["customer"]["password"],
        "instructions": [
            "In Kali, open Firefox at the URL above.",
            "Sign in with the customer email and password.",
            "Send: Reply with the words Support desk online",
            "A reply from the local model should appear.",
        ],
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("init", "envfile"):
        sub.add_parser(name).add_argument("accounts")
    provision = sub.add_parser("provision")
    provision.add_argument("accounts")
    provision.add_argument("--url", required=True)
    handoff = sub.add_parser("handoff")
    handoff.add_argument("accounts")
    handoff.add_argument("--url", required=True)
    handoff.add_argument("--out", required=True)
    args = parser.parse_args()
    os.umask(0o077)
    {"init": cmd_init, "envfile": cmd_envfile,
     "provision": cmd_provision, "handoff": cmd_handoff}[args.command](args)


if __name__ == "__main__":
    main()
