#!/usr/bin/env bash
# Course entry point for SUASecLab G07.
#
# Keeps the original course command working: it forwards all eight positional
# arguments, unchanged, to the single implementation at the repository root
# (build.sh). The repository root is resolved relative to THIS script's own
# location, so the caller's working directory does not matter.
#
#   1 Main directory (output)   5 CMS VNC port (placeholder, no guest)
#   2 Running number            6 Devbox VNC port (placeholder, no guest)
#   3 Kali VNC port             7 VNC password
#   4 Cloud/company VNC port    8 Kali shared directory
set +x
set -euo pipefail

if [ "$#" -le 7 ]; then
    cat <<'EOF'
Parameters:
1. Main directory
2. Running number
3. VNC port (kali)
4. VNC port (cloud/company)
5. VNC port (cms, placeholder)
6. VNC port (devbox, placeholder)
7. VNC password
8. Shared directory (kali)
EOF
    exit 0
fi

ROOT="$(cd -- "$(dirname -- "$(realpath "${BASH_SOURCE[0]}")")/.." && pwd -P)"
exec "$ROOT/build.sh" "$@"
