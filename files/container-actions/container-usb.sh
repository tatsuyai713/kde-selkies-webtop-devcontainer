#!/bin/bash
# Make the USB devices attached to WSL/host usable in the current container
# (debug probes, USB serial adapters, ...) via host Docker socket.
#
# Docker copies the device nodes of /dev/bus/usb only when the container
# starts. A device attached later (for example with "usbipd attach --wsl")
# shows up in lsusb, which reads /sys, but has no node in /dev, so libusb
# based tools (OpenOCD, flashing tools) cannot open it.
# The s6 service svc-usb-perms creates the nodes every 2 seconds
# (/usr/local/bin/fix-usb-perms.sh). This script runs one pass of it at once
# as root (docker exec -u root) and shows the devices that are now usable.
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
        --title "USB Devices" 2>/dev/null || \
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
    kdialog --error "Could not detect container name." --title "USB Devices" 2>/dev/null || \
        echo "ERROR: Could not detect container name." >&2
    exit 1
fi

# Hostnames can be shared between containers. Prove that the container found is the one this script runs in:
# both must be in the same PID namespace.
TARGET_PID_NS=$("${DOCKER_CMD[@]}" exec "${REAL_CONTAINER_NAME}" readlink /proc/self/ns/pid 2>/dev/null || true)
if [[ -z "${TARGET_PID_NS}" || "${TARGET_PID_NS}" != "$(readlink /proc/self/ns/pid)" ]]; then
    kdialog --error "Container '${REAL_CONTAINER_NAME}' is not this container. The operation was cancelled." --title "USB Devices" 2>/dev/null || \
        echo "ERROR: Container '${REAL_CONTAINER_NAME}' is not this container." >&2
    exit 1
fi

if ! ERR=$(docker -H "unix://${HOST_DOCKER}" exec -u root "${REAL_CONTAINER_NAME}" \
        /usr/local/bin/fix-usb-perms.sh 2>&1); then
    kdialog --error "Could not create the USB device nodes:\n${ERR}" --title "USB Devices" 2>/dev/null || \
        echo "ERROR: Could not create the USB device nodes: ${ERR}" >&2
    exit 1
fi

DEVICES=$(lsusb 2>/dev/null | grep -v "Linux Foundation" || true)
SERIAL=$(ls /dev/ttyACM* /dev/ttyUSB* 2>/dev/null | tr '\n' ' ' || true)
MESSAGE="USB devices usable in this container:\n\n${DEVICES:-(no USB device attached)}\n\nSerial ports: ${SERIAL:-(none)}\n\nDevices attached later (usbipd attach --wsl) are added automatically within a few seconds."
kdialog --msgbox "${MESSAGE}" --title "USB Devices" 2>/dev/null || echo -e "${MESSAGE}"
