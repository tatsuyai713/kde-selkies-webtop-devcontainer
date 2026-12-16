#!/bin/bash
# Stop and remove the current container via host Docker socket
set -euo pipefail

CONTAINER_NAME="${CONTAINER_NAME:-${HOSTNAME}}"
HOST_DOCKER="${HOST_DOCKER_SOCK:-}"

if ! command -v docker >/dev/null 2>&1; then
    kdialog --error "docker CLI is not installed in this container." --title "Container Action" 2>/dev/null || \
        echo "ERROR: docker CLI is not installed in this container." >&2
    exit 1
fi

# Detect host docker socket
# Prefer the socat proxy socket (user-accessible) over the raw host socket
if [ -S "/var/run/host-docker-proxy.sock" ]; then
    HOST_DOCKER="/var/run/host-docker-proxy.sock"
elif [ -S "/var/run/docker-proxy.sock" ]; then
    HOST_DOCKER="/var/run/docker-proxy.sock"
elif [ -S "/var/run/host-docker.sock" ]; then
    HOST_DOCKER="/var/run/host-docker.sock"
elif [ -S "/var/run/docker.sock" ] && [ "${START_DOCKER:-true}" = "false" ]; then
    HOST_DOCKER="/var/run/docker.sock"
fi

if [ -z "${HOST_DOCKER}" ]; then
    kdialog --error "Host Docker socket not available.\nThis feature requires host-docker.sock mount (DinD) or docker.sock (DooD)." \
        --title "Container Stop" 2>/dev/null || \
        echo "ERROR: Host Docker socket not available." >&2
    exit 1
fi

# Detect this container by exact name first, then by its configured hostname.
# (Not the first running container of the host: other containers may be running.)
DOCKER_CMD=(docker -H "unix://${HOST_DOCKER}")
REAL_CONTAINER_NAME=$("${DOCKER_CMD[@]}" ps --filter "name=^/${CONTAINER_NAME}$" --format '{{.Names}}' | head -1)
if [[ -z "${REAL_CONTAINER_NAME}" ]]; then
    while IFS= read -r candidate; do
        candidate_hostname=$("${DOCKER_CMD[@]}" inspect --format '{{.Config.Hostname}}' "${candidate}" 2>/dev/null || true)
        if [[ "${candidate_hostname}" == "${HOSTNAME}" ]]; then
            REAL_CONTAINER_NAME=$("${DOCKER_CMD[@]}" inspect --format '{{.Name}}' "${candidate}")
            REAL_CONTAINER_NAME=${REAL_CONTAINER_NAME#/}
            break
        fi
    done < <("${DOCKER_CMD[@]}" ps -q)
fi

if [ -z "${REAL_CONTAINER_NAME}" ]; then
    kdialog --error "Could not detect container name." --title "Container Stop" 2>/dev/null
    exit 1
fi

# Hostnames can be shared between containers. Prove that the container found is the one this script runs in:
# both must be in the same PID namespace.
TARGET_PID_NS=$("${DOCKER_CMD[@]}" exec "${REAL_CONTAINER_NAME}" readlink /proc/self/ns/pid 2>/dev/null || true)
if [[ -z "${TARGET_PID_NS}" || "${TARGET_PID_NS}" != "$(readlink /proc/self/ns/pid)" ]]; then
    kdialog --error "Container '${REAL_CONTAINER_NAME}' is not this container. The operation was cancelled." --title "Container Stop" 2>/dev/null || \
        echo "ERROR: Container '${REAL_CONTAINER_NAME}' is not this container." >&2
    exit 1
fi

# Confirmation
if ! kdialog --yesno "Stop and remove container '${REAL_CONTAINER_NAME}'?\n\nWARNING: Uncommitted changes will be lost!" \
    --title "Confirm Stop & Remove" 2>/dev/null; then
    exit 0
fi

# Force-remove the container (stops + removes in a single API call).
# This avoids the issue where stopping the container kills the socat proxy
# before we can send the rm command.
docker -H "unix://${HOST_DOCKER}" rm -f "${REAL_CONTAINER_NAME}" >/dev/null 2>&1
