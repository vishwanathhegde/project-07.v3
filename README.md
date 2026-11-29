# SUASecLab G07 customer-support lab (v3)

First working version. One Debian company server runs a company sign-in page and
a local chat model; a customer on the reused Kali workstation opens the site in
Firefox, signs in, and chats. **Tickets, databases, flags, scoring and attack
exercises are intentionally not built here** - see `PROJECT-SPEC.md`.

The whole lab is created by **one command**, `build.sh`, on a Debian 13 host.
The course entry point `virtual-machines/build-individual-hacking-machines.sh`
still works: it forwards its eight arguments unchanged to `build.sh`. VirtualBox
is optional (local viewing only); the build does not use it.

```
v3/
├── build.sh                                   # the single host build command (8 args)
├── virtual-machines/
│   └── build-individual-hacking-machines.sh   # course entry point -> build.sh
├── company/
│   ├── compose.yaml      # Open WebUI 0.8.12 + Ollama + llama3.2:1b; uploads disabled
│   ├── provision.sh      # guest-only offline install (run by Packer)
│   ├── image.pkr.hcl     # Packer recipe: verified base -> company image (offline)
│   ├── rag.service       # systemd unit that runs the stack at boot
│   └── account.py        # per-instance secrets + the single customer account
├── tests/
│   ├── smoke.py          # automated: health, sign-in, chat reply, upload disabled
│   └── acceptance.md     # browser acceptance from Kali (the actual milestone)
├── README.md
└── PROJECT-SPEC.md       # architecture and interface contract
```

## Prerequisites (build host)

- **Debian 13 x86-64** with hardware virtualisation (KVM). The operator must have
  read/write on `/dev/kvm` and access to system libvirt (`qemu:///system`).
- Packages: `qemu-system-x86`, `qemu-utils`, `libvirt-daemon-system`,
  `libvirt-clients`, `openssh-client`, `openssl`, `curl`, `python3`, and
  **Packer** with the **QEMU plugin installed locally**.
  The team's `v1/setup-build-host.sh` installs these and pre-fetches the plugin
  (run it once, with internet). After it: re-login, then verify
  `test -r /dev/kvm && test -w /dev/kvm` and `virsh -c qemu:///system list --all`.
- A writable output parent directory and a separate writable Kali share.

## Prepared inputs (documented, passed via environment variables)

Prepare these once while connected, verify each by checksum, and keep them
**outside** the output directory and the Kali share. Passwords and keys stay out
of Git and logs.

| Env var | What it is | How to prepare / verify |
| ------- | ---------- | ----------------------- |
| `RAG_BASE_IMAGE` | Verified `rag-base.qcow2` (Debian 13 base) with its `.sha256` alongside | From `v1/build-base-vm.sh`. Available: `v1/output/rag-base/rag-base.qcow2`. Verify: `sha256sum -c rag-base.qcow2.sha256` |
| `RAG_PROVISION_KEY` | The `labadmin` **private** key whose public half is baked into the base (mode 0600/0400) | From base preparation. Keep private. |
| `RAG_BUNDLE_DIR` | Offline bundle: `docker-images.tar`, `ollama-model.tar.gz`, `debs.tar.gz`, `SHA256SUMS` | Produce with `v1/fetch-offline-bundle.sh <base> <key>` (with internet). Pins `ollama/ollama:0.6.1`, `ghcr.io/open-webui/open-webui:v0.8.12`, model `llama3.2:1b`. Verify: `sha256sum -c SHA256SUMS` |
| `RAG_KALI_DIR` | Course Kali disk: `kali_base.qcow2`, `flags.txt`, `SHA256SUMS` | From the course Kali recipe. Verify: `sha256sum -c SHA256SUMS` |
| `RAG_HOST_LOCK` | A regular lock file shared by all G07 operations on the host | `touch` once at a fixed path, e.g. `/srv/g07/g07-host.lock` |
| `RAG_KALI_VNC_LISTEN` | *(optional)* IPv4 for the Kali VNC listener | Default `127.0.0.1` (loopback). |

## One complete example command (instance 07)

```bash
export RAG_BASE_IMAGE="/srv/g07/base/rag-base.qcow2"
export RAG_PROVISION_KEY="/srv/g07/base/provisioning-key"
export RAG_BUNDLE_DIR="/srv/g07/offline-bundle"
export RAG_KALI_DIR="/srv/g07/kali"
export RAG_HOST_LOCK="/srv/g07/g07-host.lock"
touch "$RAG_HOST_LOCK"

# Arguments: output  instance  kali_vnc  company_vnc  cms_vnc  devbox_vnc  vnc_pw  kali_share
./build.sh "/var/lib/libvirt/images/G07 Instance 07" 07 5907 6007 6107 6207 'Demo7X' /srv/g07/student-share-07
```

The course entry point is equivalent:

```bash
./virtual-machines/build-individual-hacking-machines.sh \
    "/var/lib/libvirt/images/G07 Instance 07" 07 5907 6007 6107 6207 'Demo7X' /srv/g07/student-share-07
```

For instance `NN` the builder creates network `hackingNN`, guests `kaliNN` and
`suasploitableNN-cloud`, and the company server at `192.168.2NN.129`.

## Company URL

**`http://192.168.207.129:8080/auth`** (instance 07). General form:
`http://192.168.2NN.129:8080/auth`. Open it in **Firefox on the Kali
workstation**; both guests are on the isolated lab network only.

## How to obtain the customer login

The builder generates one ordinary customer account with a random password and
writes it to:

```
<output>/.private/customer-login.json      (mode 0600, never committed)
```

It contains the customer `email` and `password` and the sign-in URL. Deliver it
to the student through the approved private channel. Passwords are never printed
to the console or written to any Git-tracked file or log.

## What the build does

1. Validates the eight arguments and the host (Debian 13, KVM, libvirt, Packer).
2. Verifies every prepared input by checksum / key fingerprint.
3. Holds the shared host lock and checks for name/port/bridge/subnet collisions.
4. Builds **one** company image offline from the base + bundle (Open WebUI
   0.8.12 + Ollama + `llama3.2:1b`), via Packer.
5. Creates one isolated libvirt network and exactly **two** guests - the reused
   Kali workstation and the company server (1 vCPU, 4 GiB RAM, CPU-only).
6. Boots the company server, writes its per-instance secrets over SSH, creates
   the single customer account, and keeps customer uploads disabled.
7. Starts Kali, runs the automated checks, and writes `.private/ready.json`.

## Recovery

- The build exits non-zero on failure, preserves the output directory and the
  private Packer log (`<output>/.private/packer.log`) for investigation, and
  prints the network/domain names it may have created.
- It refuses to overwrite an existing output directory or an instance whose
  network/domains already exist. Clean those up (or pick a free instance number)
  and re-run with a fresh output path.

---

## Test report (this checkout)

**Target environment:** the lab builds and runs on a **Debian 13 x86-64 host with
KVM/libvirt/Packer**. This repository was assembled and statically verified on a
**Windows** workstation, which has no KVM/libvirt and is not a build host.

**Verified here (static):**
- `bash -n` on `build.sh`, `provision.sh`, and the forwarder (syntax OK).
- `python3 -m py_compile` on `company/account.py` and `tests/smoke.py`.
- Consistency review of `compose.yaml`, `image.pkr.hcl`, and the libvirt XML
  (names, UUIDs, MAC/IP for `192.168.2NN.129`, ports, isolation) against the
  course addressing plan and `PROJECT-SPEC.md`.

**Pending - the live build and the Kali browser check are NOT yet run**, because
the following required inputs are not present in this checkout and the host is
not a Debian 13 KVM machine:

1. **Offline bundle** (`RAG_BUNDLE_DIR`): `docker-images.tar`,
   `ollama-model.tar.gz`, `debs.tar.gz`, `SHA256SUMS` - produce with
   `v1/fetch-offline-bundle.sh` on a connected Debian 13 host.
2. **Kali image** (`RAG_KALI_DIR`): `kali_base.qcow2`, `flags.txt`, `SHA256SUMS`
   - only a 2 MiB VirtualBox placeholder exists in the checkout.
3. **Provisioning private key** (`RAG_PROVISION_KEY`) matching the base image.

The verified Debian base image **is** available
(`v1/output/rag-base/rag-base.qcow2`, checksum present).

To complete the milestone: on a prepared Debian 13 host, set the five environment
variables, run the example command, then follow `tests/acceptance.md` section B
to sign in from Kali's Firefox and confirm the "Support desk online" reply. The
`llama3.2:1b` pin on Open WebUI **0.8.12** should be confirmed at that first live
run (per `PROJECT-SPEC.md`, this pin's runtime compatibility still needs
verification).
