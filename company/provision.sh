#!/usr/bin/env bash
# =============================================================================
# provision.sh - GUEST-ONLY installation, run by Packer inside the company VM.
#
# Runs entirely offline from the local bundle uploaded to /var/tmp by Packer:
#   - Docker (docker.io + docker-compose) from local .deb packages
#   - the ollama + open-webui:v0.8.12 images from a local tar
#   - the llama3.2:1b model from a local tarball
# No apt mirror, no docker pull, no model download - not once.
#
# It installs the rag.service unit and the compose file, runs a build-time
# smoke test (model answers under the 1 vCPU / 4 GiB budget, Open WebUI healthy)
# with a throwaway secret, then discards that state so the deployed instance
# writes its own /opt/rag/.env and starts clean. Do not add accounts here: the
# single customer is created per instance by the host after deployment.
# =============================================================================
set -euo pipefail
umask 077

BUNDLE=/var/tmp/g07-bundle

echo "== prepare /opt/rag =="
install -d -m 700 /opt/rag /opt/rag/ollama-data /opt/rag/open-webui-data

echo "== install docker from local .debs (no apt network) =="
install -d -m 700 "$BUNDLE/debs"
tar xzf "$BUNDLE/debs.tar.gz" -C "$BUNDLE/debs"
dpkg -i "$BUNDLE"/debs/*.deb
rm -rf -- "$BUNDLE/debs" "$BUNDLE/debs.tar.gz"
systemctl enable --now docker

echo "== load the Docker images from the local tar (no registry) =="
docker load -i "$BUNDLE/docker-images.tar"
rm -f -- "$BUNDLE/docker-images.tar"

echo "== restore the llama3.2:1b model from the local tarball =="
tar xzf "$BUNDLE/ollama-model.tar.gz" -C /opt/rag/ollama-data
rm -f -- "$BUNDLE/ollama-model.tar.gz"

echo "== install compose + the systemd unit =="
install -m 600 "$BUNDLE/compose.yaml" /opt/rag/docker-compose.yml
install -m 644 "$BUNDLE/rag.service" /etc/systemd/system/rag.service
systemctl enable rag.service

echo "== build-time smoke test with a throwaway secret =="
cd /opt/rag
cat > .env <<EOF
WEBUI_SECRET_KEY=$(openssl rand -hex 32)
WEBUI_ADMIN_EMAIL=buildcheck@lab.invalid
WEBUI_ADMIN_NAME=BuildCheck
WEBUI_ADMIN_PASSWORD=$(openssl rand -hex 24)
EOF
docker-compose up -d --pull never

echo "== wait for ollama, confirm the model is present (NOT pulled) =="
for _ in $(seq 1 60); do
    docker exec ollama ollama list 2>/dev/null | grep -q 'llama3.2:1b' && break
    sleep 2
done
docker exec ollama ollama list 2>/dev/null | grep -q 'llama3.2:1b' \
    || { echo "Model not present offline - bundle restore failed" >&2; exit 1; }

echo "== model answers under the 1 vCPU / 4 GiB budget =="
SMOKE="$(docker exec ollama ollama run llama3.2:1b 'Reply with exactly one word: OK' 2>&1)"
echo "Smoke test response: $SMOKE"
grep -qi 'ok' <<<"$SMOKE" || { echo "Model smoke test did not return the expected reply" >&2; exit 1; }

echo "== wait for Open WebUI health =="
for _ in $(seq 1 90); do
    wget -q -O /dev/null http://127.0.0.1:8080/health 2>/dev/null && break
    sleep 2
done
wget -q -O /dev/null http://127.0.0.1:8080/health 2>/dev/null \
    || { echo "Open WebUI never became healthy" >&2; exit 1; }

echo "== record what got installed =="
docker images --format '{{.Repository}}:{{.Tag}} {{.ID}}' > /tmp/image-versions.txt
docker exec ollama ollama list > /tmp/ollama-models.txt
chmod 644 /tmp/image-versions.txt /tmp/ollama-models.txt

echo "== discard build-time state; the deployed instance writes its own .env =="
docker-compose down
rm -rf -- open-webui-data
install -d -m 700 open-webui-data
rm -f -- .env
rm -rf -- "$BUNDLE"

echo "== each VM copy regenerates its own machine-id and SSH host keys =="
truncate -s 0 /etc/machine-id
rm -f /etc/ssh/ssh_host_*
mkdir -p /etc/systemd/system/ssh.service.d
cat > /etc/systemd/system/ssh.service.d/10-host-keys.conf <<'CONF'
[Service]
ExecStartPre=
ExecStartPre=/usr/bin/ssh-keygen -A
ExecStartPre=/usr/sbin/sshd -t
CONF

apt-get clean
echo "== provision.sh complete =="
