# G07 customer-support lab: repository and build contract

**Status:** Proposed layout for the shared course checkout. This document defines the interface before implementation. The existing v1 and v2 directories are development history. The submitted project uses stable, descriptive paths.

## Repository layout

The tree shows the files G07 owns or changes. The rest of the original course checkout stays in place.

```text
course-checkout/
├── build.sh                                   # Single implementation of the host build command
├── virtual-machines/
│   └── build-individual-hacking-machines.sh   # Course entry point; forwards arguments to build.sh
├── company/
│   ├── compose.yaml                           # Company services, local model and persistent storage
│   ├── provision.sh                           # Guest-only installation and service startup
│   ├── tickets/                               # Later: ticket form, authenticated intake and indexing
│   └── fixtures/                              # Later: synthetic templates for customers and tickets
├── tests/
│   ├── smoke.py                               # First milestone: sign-in, local chat and upload restrictions
│   └── acceptance.md                          # Browser, ownership, reset and flag acceptance cases
├── README.md                                  # Prerequisites, inputs, build command and recovery
└── PROJECT-SPEC.md                            # This architecture and interface contract
```

Create files as their features are implemented. Operators run one command. The existing course entry point resolves the repository root relative to its own location and executes the same build.sh with all eight original arguments unchanged. Guest provisioning runs automatically inside Debian. VirtualBox is optional for local inspection.

## build.sh interface

**Host:** Debian 13 x86-64 with KVM, system libvirt, QEMU disk tools and the installed Packer QEMU plugin. The operator needs access to KVM and libvirt. Run as the build operator using the permissions and storage paths in the README.

```bash
./build.sh "$OUTPUT" "$INSTANCE" "$KALI_VNC" "$COMPANY_VNC" \
  "$CMS_VNC" "$DEVBOX_VNC" "$VNC_PASSWORD" "$KALI_SHARE"
```

| Position | Contract |
| --- | --- |
| 1 | Absolute output directory for one new instance. Preserve spaces in paths. |
| 2 | Two-digit instance number from 00 through 55. Retain leading zeroes. |
| 3–4 | Distinct Kali and company VM console TCP ports, 5900–65535. The company VM uses the course Cloud slot. |
| 5–6 | CMS and Devbox console port placeholders. Validate as TCP ports. These slots have no guest in this design. |
| 7 | Course VNC password, 1–8 printable ASCII characters. Disable command tracing and exclude the value from logs and public artifacts. |
| 8 | Existing host directory exported read-only to Kali. Keep private inputs and expected answers elsewhere. |

**Prepared inputs:** A checksummed Debian base, matching provisioning key, prepared course Kali disk and its checksum manifest, verified offline package/image/model bundle, and common host lock. The README must document preparation, exact versions, checksums and environment variables. The selected Open WebUI release is 0.8.12; compatibility of the existing provisioning code with this pin still requires verification.

**Host behavior:** Check inputs and resource collisions before creating guests. Stage files per instance. Create independent writable disks, one isolated network and exactly two guest definitions. Provision the company guest and start the existing Kali workstation. Exit nonzero on failure, preserve diagnostics privately, and identify resources created by the attempt. Refuse to overwrite an unrelated or completed instance.

## Runtime and acceptance

| Component | Responsibility |
| --- | --- |
| Kali workstation | Browser client for the student. One interface on the isolated network. |
| Debian company VM | One vCPU, up to 4 GiB RAM, CPU inference. Hosts company sign-in, Open WebUI and the local model. Customer file uploads disabled. |
| Later ticket service | The authenticated session supplies the ticket owner. SQLite holds canonical tickets and ownership. ChromaDB indexes passages linked to ticket IDs. Retrieval checks ownership before releasing passages or citations. |
| Later exercise fixtures | Generate instance-specific markers at build time. Keep the private verification manifest separate from the student handoff. Verify course attribution and snapshot reset separately. |

For instance 07, the existing addressing plan names the network hacking07 and the guests kali07 and suasploitable07-cloud. The company address is 192.168.207.129. The browser sign-in route is http://192.168.207.129:8080/auth. Both guests attach only to the lab network during the exercise.

**First milestone acceptance:** With external connectivity disabled, an ordinary customer opens the sign-in route in Firefox on Kali, signs in, and receives a local model reply. Verify that the customer cannot upload files. Record the browser observation separately from automated health and API checks. Publish the build-ready marker only after automated checks succeed; record any pending browser check explicitly.

**Generated outputs:** Place guest disks, VM definitions and the instance journal under the operator-selected output path outside the checkout. Protect configuration containing credentials. Keep build caches, keys, real passwords, generated flags, and private evidence out of Git. Deliver the project via its shared repository URL and exact submission commit.
