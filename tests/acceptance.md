# G07 customer-support lab - acceptance (first milestone)

The milestone is: a customer on Kali opens the company site in Firefox, signs
in, and chats with the local model on the Debian company server. Tickets,
databases, flags, scoring and attack exercises are out of scope here.

Record the browser observation **separately** from the automated checks. Opening
the login page alone is only a **partial** pass - a reply must actually appear.

## A. Automated checks (the builder runs these; re-runnable by hand)

Run on the Debian host after a build:

```bash
python3 tests/smoke.py --url http://192.168.2NN.129:8080 \
    --accounts /path/to/output/.private/accounts.json
```

| # | Check | Pass criteria |
| - | ----- | ------------- |
| A1 | Open WebUI health | `GET /health` returns `{"status": true}` |
| A2 | Customer sign-in | `/api/v1/auths/signin` returns role `user` + token |
| A3 | Local model reply | chat with "Reply with the words Support desk online" contains that phrase |
| A4 | Upload disabled | customer file upload is rejected (non-2xx) |

All four must pass; the builder writes them to `.private/smoke.json` and only
sets `.private/ready.json` `automated_checks_passed: true` when they do.

## B. Live browser check from Kali (manual - the actual milestone)

With external internet access disabled on the host:

1. Open the Kali console (VNC on the Kali port; loopback by default - tunnel over
   SSH for a remote client). Confirm Kali has only the lab NIC on `hackingNN`.
2. In Kali, launch **Firefox** and browse to `http://192.168.2NN.129:8080/auth`.
3. Sign in with the customer email and password from
   `output/.private/customer-login.json` (delivered to the student privately).
4. In a new chat, send exactly: **Reply with the words Support desk online**
5. **Expected:** a reply from the local model appears containing
   "Support desk online". (Record the exact text and the response time.)
6. Click **+ / attach** in the message box and confirm there is **no working file
   upload** for the customer (the control is absent or rejected).

| # | Observation | Pass criteria |
| - | ----------- | ------------- |
| B1 | Login page loads in Kali Firefox | `/auth` renders the sign-in form (partial pass only) |
| B2 | Customer signs in | customer reaches the chat UI |
| B3 | Chat reply appears | a model reply containing "Support desk online" is shown |
| B4 | No customer upload | the customer cannot attach/upload a file |

**Full pass** requires B2 + B3 (and B4). B1 alone is a partial pass.

## C. Isolation check

- From Kali, confirm the company server is reachable (`http://192.168.2NN.129:8080`).
- Confirm the lab network has no route off-host (the libvirt network has no
  `<forward>`; external interfaces are disabled for the offline test).
