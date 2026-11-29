#!/usr/bin/env bash
# =============================================================================
# build.sh - SUASecLab G07 customer-support lab, single host build command.
#
# First milestone only: a customer on Kali opens the company site in Firefox,
# signs in, and chats with a local model on the Debian company server. Tickets,
# databases, flags, scoring and attack exercises are intentionally NOT built
# here (see PROJECT-SPEC.md "Runtime and acceptance").
#
# What one run does, on a Debian 13 x86-64 host with KVM/libvirt/Packer:
#   1. Validate the eight course inputs and the host.
#   2. Verify the documented prepared inputs (base image, provisioning key,
#      offline bundle, Kali image) by checksum/fingerprint.
#   3. Hold the shared host lock and check for name/UUID/port/subnet collisions.
#   4. Build ONE company image offline from the verified base + offline bundle
#      (Open WebUI 0.8.12 + Ollama + llama3.2:1b), via Packer.
#   5. Stage per-instance disks, one isolated libvirt network and exactly two
#      guest definitions: the reused Kali workstation and the company server.
#   6. Provision the company guest: write its per-instance secrets over SSH,
#      create ONE ordinary customer account, keep customer uploads disabled.
#   7. Start Kali, run automated health/chat/upload checks, write the private
#      ready marker. The browser check from Kali is recorded separately.
#
# Passwords are generated here, stored only under <output>/.private (mode 600),
# and never printed, traced, or written to Git-tracked files.
#
# Inputs are supplied by environment variables (documented in README.md):
#   RAG_BASE_IMAGE     verified rag-base.qcow2 (with its .sha256 alongside)
#   RAG_PROVISION_KEY  labadmin private key whose public half is in the base
#   RAG_BUNDLE_DIR     offline bundle dir (docker-images.tar, ollama-model.tar.gz,
#                      debs.tar.gz, SHA256SUMS) from fetch-offline-bundle.sh
#   RAG_KALI_DIR       dir with kali_base.qcow2, flags.txt and SHA256SUMS
#   RAG_HOST_LOCK      shared regular lock file for all G07 operations on the host
#   RAG_KALI_VNC_LISTEN (optional) IPv4 for the Kali VNC listener; default 127.0.0.1
#
# Usage (eight positional course arguments):
#   ./build.sh "$OUTPUT" "$INSTANCE" "$KALI_VNC" "$COMPANY_VNC" \
#              "$CMS_VNC" "$DEVBOX_VNC" "$VNC_PASSWORD" "$KALI_SHARE"
#
# VirtualBox is NOT required; it is only an optional local viewer.
# =============================================================================

# Never trace: argument 7 is a VNC password and must stay out of logs.
set +x
set -euo pipefail

HERE="$(cd -- "$(dirname -- "$(realpath "${BASH_SOURCE[0]}")")" && pwd -P)"
COMPANY_DIR="$HERE/company"

die()  { echo "ERROR: $*" >&2; exit 1; }
note() { echo "[build] $*"; }

usage() {
    cat >&2 <<EOF
Usage: $0 <output> <instance> <kali_vnc> <company_vnc> <cms_vnc> <devbox_vnc> <vnc_password> <kali_share>
  1 output        Absolute output directory for one new instance (spaces allowed).
  2 instance      Two digits 00-55 (leading zeros preserved).
  3 kali_vnc      Kali VM console TCP port (5900-65535).
  4 company_vnc   Company VM console TCP port (5900-65535), the course Cloud slot.
  5 cms_vnc       CMS console port placeholder (valid TCP port; no guest).
  6 devbox_vnc    Devbox console port placeholder (valid TCP port; no guest).
  7 vnc_password  1-8 printable ASCII characters (kept out of logs).
  8 kali_share    Existing host directory exported read-only to Kali.
Environment inputs: see README.md ("Prepared inputs").
EOF
    exit 2
}

[[ $# -eq 8 ]] || usage

OUTPUT="$1"; INSTANCE="$2"; KALI_VNC="$3"; COMPANY_VNC="$4"
CMS_VNC="$5"; DEVBOX_VNC="$6"; VNC_PASSWORD="$7"; KALI_SHARE="$8"

# --- 1. Validate the eight course arguments -----------------------------------
[[ "$OUTPUT" = /* ]] || die "Output (arg 1) must be an absolute path: $OUTPUT"
case "$OUTPUT" in *[$'\n\t,']*) die "Output path must exclude newlines, tabs and commas (QEMU option separator).";; esac

[[ "$INSTANCE" =~ ^[0-9]{2}$ ]] || die "Instance (arg 2) must be two digits, e.g. 07."
(( 10#$INSTANCE <= 55 )) || die "Instance (arg 2) must be 00 through 55."

is_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( $1 >= 1 && $1 <= 65535 )); }
is_console_port() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( $1 >= 5900 && $1 <= 65535 )); }
is_console_port "$KALI_VNC"    || die "Kali VNC port (arg 3) must be a TCP port 5900-65535."
is_console_port "$COMPANY_VNC" || die "Company VNC port (arg 4) must be a TCP port 5900-65535."
is_port "$CMS_VNC"    || die "CMS port placeholder (arg 5) must be a TCP port 1-65535."
is_port "$DEVBOX_VNC" || die "Devbox port placeholder (arg 6) must be a TCP port 1-65535."
[[ "$KALI_VNC" != "$COMPANY_VNC" ]] || die "Kali and company VNC ports must differ."

[[ "$VNC_PASSWORD" =~ ^[\ -~]{1,8}$ ]] || die "VNC password (arg 7) must be 1-8 printable ASCII characters."

[[ -d "$KALI_SHARE" ]] || die "Kali share (arg 8) must be an existing directory: $KALI_SHARE"
KALI_SHARE="$(realpath -e -- "$KALI_SHARE")"

NN="$INSTANCE"
NET="hacking$NN"
BRIDGE="virbr$NN"
KALI_DOMAIN="kali$NN"
COMPANY_DOMAIN="suasploitable$NN-cloud"
PREFIX="192.168.2$NN"
COMPANY_IP="$PREFIX.129"
COMPANY_URL="http://$COMPANY_IP:8080"
KALI_VNC_LISTEN="${RAG_KALI_VNC_LISTEN:-127.0.0.1}"

# --- 2. Host preconditions ----------------------------------------------------
if [[ -r /etc/os-release ]]; then . /etc/os-release; else die "Run on Debian 13 x86-64."; fi
[[ "${ID:-}" == debian && "${VERSION_ID:-}" == 13 && "$(uname -m)" == x86_64 ]] \
    || die "This build runs on Debian 13 x86-64 (host is ${ID:-unknown} ${VERSION_ID:-?} $(uname -m))."
[[ -r /dev/kvm && -w /dev/kvm ]] || die "KVM not usable. Enable virtualization and add the operator to the kvm group."
for tool in virsh qemu-system-x86_64 qemu-img packer ssh ssh-keygen sha256sum python3 flock openssl; do
    command -v "$tool" >/dev/null || die "Missing required tool: $tool (run setup-build-host.sh once with internet)."
done
packer plugins installed 2>/dev/null | grep -q qemu \
    || die "Packer qemu plugin not installed. Run setup-build-host.sh once (with internet) first."
virsh -c qemu:///system list --all >/dev/null 2>&1 \
    || die "Cannot reach system libvirt (qemu:///system). Grant the operator libvirt access."

# --- 3. Resolve and verify the documented prepared inputs ---------------------
req_env() {
    local name="$1" value="${!1:-}"
    [[ -n "$value" ]] || die "Set $name (see README 'Prepared inputs')."
    [[ -e "$value" ]] || die "$name does not exist: $value"
}
for v in RAG_BASE_IMAGE RAG_PROVISION_KEY RAG_BUNDLE_DIR RAG_KALI_DIR RAG_HOST_LOCK; do req_env "$v"; done

BASE="$(realpath -e -- "$RAG_BASE_IMAGE")"
KEY="$(realpath -e -- "$RAG_PROVISION_KEY")"
BUNDLE="$(realpath -e -- "$RAG_BUNDLE_DIR")"
KALI_DIR="$(realpath -e -- "$RAG_KALI_DIR")"
LOCK="$(realpath -e -- "$RAG_HOST_LOCK")"

# Keep private inputs outside the output and the student share.
for p in "$BASE" "$KEY" "$BUNDLE" "$KALI_DIR" "$LOCK"; do
    case "$KALI_SHARE/" in "$p"/*) die "Keep prepared inputs outside the Kali share: $p";; esac
done

[[ -f "$BASE" ]] || die "Base image is not a file: $BASE"
[[ -f "$BASE.sha256" ]] || die "Missing checksum next to the base image: $BASE.sha256"
note "Verifying the Debian base image checksum..."
( cd "$(dirname "$BASE")" && sha256sum -c "$(basename "$BASE").sha256" >/dev/null ) \
    || die "Base image failed its checksum: $BASE.sha256"
BASE_SHA256="$(sha256sum "$BASE" | cut -d' ' -f1)"

grep -q "PRIVATE KEY" "$KEY" || die "RAG_PROVISION_KEY must be the labadmin PRIVATE key baked into the base."
ssh-keygen -y -f "$KEY" >/dev/null 2>&1 || die "RAG_PROVISION_KEY is not a valid unencrypted SSH private key."
KEY_PERM="$(stat -c '%a' "$KEY")"
[[ "$KEY_PERM" == 600 || "$KEY_PERM" == 400 ]] || die "Provisioning key must be mode 0600 or 0400 (is $KEY_PERM)."

note "Verifying the offline bundle..."
for f in docker-images.tar ollama-model.tar.gz debs.tar.gz SHA256SUMS; do
    [[ -f "$BUNDLE/$f" ]] || die "Offline bundle incomplete: missing $f in $BUNDLE (run fetch-offline-bundle.sh, with internet)."
done
( cd "$BUNDLE" && sha256sum -c SHA256SUMS >/dev/null ) || die "Offline bundle failed its checksums: $BUNDLE/SHA256SUMS"

note "Verifying the Kali image..."
for f in kali_base.qcow2 flags.txt SHA256SUMS; do
    [[ -f "$KALI_DIR/$f" ]] || die "Kali input incomplete: missing $f in $KALI_DIR."
done
( cd "$KALI_DIR" && sha256sum -c SHA256SUMS >/dev/null ) || die "Kali image failed its checksums: $KALI_DIR/SHA256SUMS"

# --- 4. Take the shared host lock --------------------------------------------
exec 9<>"$LOCK"
flock -n 9 || die "Another G07 operation holds the host lock ($LOCK). Retry after it finishes."

# --- 5. Collision checks (names, UUIDs are name-derived, ports, bridge, subnet) ---
note "Checking for collisions on instance $NN..."
EXISTING_DOMAINS="$(virsh -c qemu:///system list --all --name)"
EXISTING_NETS="$(virsh -c qemu:///system net-list --all --name)"
for d in "$KALI_DOMAIN" "$COMPANY_DOMAIN"; do
    grep -qx "$d" <<<"$EXISTING_DOMAINS" && die "Domain $d already exists. Pick a free instance or clean it up first."
done
grep -qx "$NET" <<<"$EXISTING_NETS" && die "Network $NET already exists. Pick a free instance or clean it up first."
[[ -e "/sys/class/net/$BRIDGE" ]] && die "Host bridge $BRIDGE is already in use."
for port in "$KALI_VNC" "$COMPANY_VNC"; do
    python3 - "$port" <<'PY' || die "VNC port is occupied or cannot be bound."
import socket, sys
with socket.socket() as s:
    s.bind(("0.0.0.0", int(sys.argv[1])))
PY
done
[[ -e "$OUTPUT" ]] && die "Output directory already exists: $OUTPUT (refusing to overwrite). Choose a new path."
[[ -d "$(dirname "$OUTPUT")" ]] || die "Output parent directory does not exist: $(dirname "$OUTPUT")"

# --- 6. Stage the instance ----------------------------------------------------
cleanup_partial() {
    local code=$?
    (( code == 0 )) && return 0
    echo >&2
    echo "ERROR: build failed (exit $code). Resources possibly created by this attempt:" >&2
    echo "  output:  $OUTPUT  (preserved for investigation)" >&2
    echo "  network: $NET  domains: $COMPANY_DOMAIN $KALI_DOMAIN" >&2
    echo "  Inspect with: virsh -c qemu:///system list --all ; virsh -c qemu:///system net-list --all" >&2
    exit "$code"
}
trap cleanup_partial EXIT

umask 077
mkdir -p "$OUTPUT"
PRIVATE="$OUTPUT/.private"
mkdir -p "$PRIVATE" "$OUTPUT/company" "$OUTPUT/kali"
chmod 700 "$PRIVATE"
chmod 755 "$OUTPUT" "$OUTPUT/company" "$OUTPUT/kali"

# --- 7. Build the company image offline (Packer) ------------------------------
note "Building the company image offline from the verified base + bundle (Packer)..."
PACKER_LOG_FILE="$PRIVATE/packer.log"
export CHECKPOINT_DISABLE=1
PKR_WORK="$PRIVATE/packer-work"
mkdir -p "$PKR_WORK"
cp "$COMPANY_DIR/image.pkr.hcl" "$COMPANY_DIR/provision.sh" "$COMPANY_DIR/compose.yaml" \
   "$COMPANY_DIR/rag.service" "$PKR_WORK/"
(
    cd "$PKR_WORK"
    packer init image.pkr.hcl >>"$PACKER_LOG_FILE" 2>&1
    packer build \
        -var "base_image=$BASE" \
        -var "base_checksum=sha256:$BASE_SHA256" \
        -var "output_dir=$OUTPUT/company" \
        -var "ssh_private_key=$KEY" \
        -var "bundle_dir=$BUNDLE" \
        image.pkr.hcl >>"$PACKER_LOG_FILE" 2>&1
) || die "Packer build failed. See the private log: $PACKER_LOG_FILE"
COMPANY_IMAGE="$OUTPUT/company/rag-vm.qcow2"
[[ -f "$COMPANY_IMAGE" ]] || die "Packer did not produce $COMPANY_IMAGE (see $PACKER_LOG_FILE)."
qemu-img check "$COMPANY_IMAGE" >/dev/null || die "Company image failed qemu-img check."
chmod 444 "$COMPANY_IMAGE"

# --- 8. Copy and verify the Kali base, create per-instance overlay disks -------
note "Staging the Kali workstation and overlay disks..."
cp --reflink=auto --sparse=always -- "$KALI_DIR/kali_base.qcow2" "$OUTPUT/kali/kali_base.qcow2"
cp -- "$KALI_DIR/flags.txt" "$OUTPUT/kali/flags.txt"
KALI_EXPECT="$(grep '  kali_base.qcow2$' "$KALI_DIR/SHA256SUMS" | cut -d' ' -f1)"
KALI_GOT="$(sha256sum "$OUTPUT/kali/kali_base.qcow2" | cut -d' ' -f1)"
[[ "$KALI_EXPECT" == "$KALI_GOT" ]] || die "Kali base copy failed its checksum."
chmod 444 "$OUTPUT/kali/kali_base.qcow2"

COMPANY_DISK="$OUTPUT/company/suasploitable_cloud.disk.qcow2"
KALI_DISK="$OUTPUT/kali/kali_base.disk.qcow2"
qemu-img create -q -f qcow2 -F qcow2 -b "$COMPANY_IMAGE" "$COMPANY_DISK"
qemu-img create -q -f qcow2 -F qcow2 -b "$OUTPUT/kali/kali_base.qcow2" "$KALI_DISK"

# --- 9. Write the isolated network and the two domain definitions -------------
note "Defining the isolated network and the two guests..."
cat > "$OUTPUT/network.xml" <<EOF
<network>
  <name>$NET</name>
  <uuid>eec6f237-d105-4833-a72b-7ae82bf180$NN</uuid>
  <bridge name="$BRIDGE" stp="on" delay="0"/>
  <mac address="52:54:00:9c:b3:$NN"/>
  <domain name="$NET" localOnly="yes"/>
  <dns enable="no"/>
  <ip address="$PREFIX.1" netmask="255.255.255.0">
    <dhcp>
      <range start="$PREFIX.128" end="$PREFIX.254"/>
      <host mac="52:54:00:2a:1a:$NN" name="$COMPANY_DOMAIN" ip="$COMPANY_IP"/>
    </dhcp>
  </ip>
</network>
EOF
# No <forward> element: the network is isolated (no NAT, no external route).

# Company server: 1 vCPU, 4 GiB RAM, CPU-only. VNC on loopback (instructor console).
cat > "$OUTPUT/company/vm.xml" <<EOF
<domain type="kvm">
  <name>$COMPANY_DOMAIN</name>
  <uuid>d59e6e2b-86ed-42b5-9556-7614286271$NN</uuid>
  <memory unit="KiB">4194304</memory>
  <currentMemory unit="KiB">4194304</currentMemory>
  <vcpu placement="static">1</vcpu>
  <os>
    <type arch="x86_64" machine="pc-q35-9.1">hvm</type>
    <boot dev="hd"/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode="host-passthrough" check="none" migratable="on"/>
  <clock offset="utc"/>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type="file" device="disk">
      <driver name="qemu" type="qcow2"/>
      <source file="$COMPANY_DISK"/>
      <target dev="vda" bus="virtio"/>
    </disk>
    <interface type="network">
      <mac address="52:54:00:2a:1a:$NN"/>
      <source network="$NET"/>
      <model type="virtio"/>
    </interface>
    <serial type="pty"><target type="isa-serial" port="0"><model name="isa-serial"/></target></serial>
    <console type="pty"><target type="serial" port="0"/></console>
    <input type="mouse" bus="ps2"/>
    <input type="keyboard" bus="ps2"/>
    <graphics type="vnc" port="$COMPANY_VNC" autoport="no" listen="127.0.0.1" passwd="$VNC_PASSWORD">
      <listen type="address" address="127.0.0.1"/>
    </graphics>
    <video><model type="virtio" heads="1" primary="yes"/></video>
    <memballoon model="virtio"/>
  </devices>
</domain>
EOF

# Kali workstation: reused course image, read-only host share, guest agent, VNC.
cat > "$OUTPUT/kali/vm.xml" <<EOF
<domain type="kvm">
  <name>$KALI_DOMAIN</name>
  <uuid>54f8f013-67ea-4ebe-92bc-764e79428d$NN</uuid>
  <memory unit="KiB">4194304</memory>
  <currentMemory unit="KiB">4194304</currentMemory>
  <vcpu placement="static">2</vcpu>
  <os>
    <type arch="x86_64" machine="pc-q35-9.1">hvm</type>
    <boot dev="hd"/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode="host-passthrough" check="none" migratable="on"/>
  <clock offset="utc">
    <timer name="rtc" tickpolicy="catchup"/>
    <timer name="pit" tickpolicy="delay"/>
  </clock>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <devices>
    <emulator>/usr/bin/qemu-system-x86_64</emulator>
    <disk type="file" device="cdrom">
      <driver name="qemu" type="raw"/>
      <target dev="sda" bus="sata"/>
      <readonly/>
    </disk>
    <disk type="file" device="disk">
      <driver name="qemu" type="qcow2"/>
      <source file="$KALI_DISK"/>
      <target dev="sdb" bus="sata"/>
    </disk>
    <controller type="virtio-serial" index="0"/>
    <filesystem type="mount" accessmode="passthrough">
      <source dir="$KALI_SHARE"/>
      <target dir="share"/>
      <readonly/>
    </filesystem>
    <interface type="network">
      <mac address="52:54:00:f8:1d:$NN"/>
      <source network="$NET"/>
      <model type="virtio"/>
    </interface>
    <serial type="pty"><target type="isa-serial" port="0"><model name="isa-serial"/></target></serial>
    <console type="pty"><target type="serial" port="0"/></console>
    <channel type="unix">
      <target type="virtio" name="org.qemu.guest_agent.0"/>
    </channel>
    <input type="tablet" bus="usb"/>
    <input type="mouse" bus="ps2"/>
    <input type="keyboard" bus="ps2"/>
    <graphics type="vnc" port="$KALI_VNC" autoport="no" listen="$KALI_VNC_LISTEN" passwd="$VNC_PASSWORD">
      <listen type="address" address="$KALI_VNC_LISTEN"/>
    </graphics>
    <video><model type="virtio" heads="1" primary="yes"/></video>
    <memballoon model="virtio"/>
    <rng model="virtio"><backend model="random">/dev/urandom</backend></rng>
  </devices>
</domain>
EOF

# Re-check collisions right before creating live resources.
EXISTING_NETS="$(virsh -c qemu:///system net-list --all --name)"
grep -qx "$NET" <<<"$EXISTING_NETS" && die "Network $NET appeared during the build. Aborting before defining guests."
virsh -c qemu:///system net-create "$OUTPUT/network.xml" >/dev/null
virsh -c qemu:///system define "$OUTPUT/company/vm.xml" --validate >/dev/null
virsh -c qemu:///system start "$COMPANY_DOMAIN" >/dev/null

# --- 10. Generate per-instance credentials (never printed) --------------------
note "Generating per-instance credentials (stored only under .private)..."
ACCOUNTS="$PRIVATE/accounts.json"
python3 "$COMPANY_DIR/account.py" init "$ACCOUNTS"
chmod 600 "$ACCOUNTS"

# --- 11. Bootstrap the company app over SSH, then create the customer ---------
note "Waiting for the company guest SSH on $COMPANY_IP..."
SSH_OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5
          -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$PRIVATE/known_hosts")
deadline=$(( SECONDS + 240 ))
until ssh "${SSH_OPTS[@]}" "labadmin@$COMPANY_IP" true 2>/dev/null; do
    (( SECONDS < deadline )) || die "Company guest never answered SSH on $COMPANY_IP."
    sleep 3
done

note "Installing per-instance app secrets and starting the service..."
# Secrets travel over stdin (never argv/logs). The guest writes /opt/rag/.env (0600).
python3 "$COMPANY_DIR/account.py" envfile "$ACCOUNTS" \
  | ssh "${SSH_OPTS[@]}" "labadmin@$COMPANY_IP" \
      "sudo install -d -m700 /opt/rag && sudo bash -c 'umask 077; cat > /opt/rag/.env' && sudo systemctl restart rag.service"

note "Waiting for Open WebUI health at $COMPANY_URL ..."
deadline=$(( SECONDS + 240 ))
until curl -fsS --max-time 5 "$COMPANY_URL/health" >/dev/null 2>&1; do
    (( SECONDS < deadline )) || die "Open WebUI never became healthy at $COMPANY_URL/health."
    sleep 3
done

note "Creating the single customer account and confirming uploads are disabled..."
python3 "$COMPANY_DIR/account.py" provision "$ACCOUNTS" --url "$COMPANY_URL" \
    || die "Customer account provisioning failed (see message above)."

# --- 12. Start Kali and run the automated acceptance checks -------------------
note "Starting the Kali workstation..."
virsh -c qemu:///system define "$OUTPUT/kali/vm.xml" --validate >/dev/null
virsh -c qemu:///system start "$KALI_DOMAIN" >/dev/null

note "Running automated smoke checks (health, chat, upload restriction)..."
SMOKE_JSON="$PRIVATE/smoke.json"
if python3 "$HERE/tests/smoke.py" --url "$COMPANY_URL" --accounts "$ACCOUNTS" --json "$SMOKE_JSON"; then
    SMOKE_OK=true
else
    SMOKE_OK=false
fi

# --- 13. Private handoff + ready marker --------------------------------------
python3 "$COMPANY_DIR/account.py" handoff "$ACCOUNTS" \
    --url "$COMPANY_URL/auth" --out "$PRIVATE/customer-login.json"
chmod 600 "$PRIVATE/customer-login.json"

cat > "$PRIVATE/ready.json" <<EOF
{
  "instance": "$NN",
  "network": "$NET",
  "company_domain": "$COMPANY_DOMAIN",
  "kali_domain": "$KALI_DOMAIN",
  "company_url": "$COMPANY_URL/auth",
  "automated_checks_passed": $SMOKE_OK,
  "verified_by_builder": ["company SSH", "Open WebUI /health", "customer sign-in",
                          "local model chat reply", "customer file upload forbidden"],
  "browser_check": "pending: open $COMPANY_URL/auth in Firefox on Kali and sign in as the customer"
}
EOF
chmod 600 "$PRIVATE/ready.json"

$SMOKE_OK || die "Automated smoke checks failed. Instance staged but not ready; see $SMOKE_JSON."

trap - EXIT
note "Done."
echo
echo "Company sign-in URL (open in Firefox on Kali): $COMPANY_URL/auth"
echo "Customer login (email + password): $PRIVATE/customer-login.json  (mode 600, not in Git)"
echo "Private build log:                 $PACKER_LOG_FILE"
echo "Ready marker:                      $PRIVATE/ready.json"
echo
echo "Pending: the live browser check from Kali's Firefox (see tests/acceptance.md)."
