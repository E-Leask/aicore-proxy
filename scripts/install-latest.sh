#!/usr/bin/env bash
set -euo pipefail

REPO="E-Leask/aicore-proxy"
ARTIFACT_NAME="AICoreProxy-debug-apk"
PACKAGE_NAME="com.aicoreproxy"
MAIN_ACTIVITY=".MainActivity"
MAX_RETRIES=4

ADB_SERIAL=""
PAIR_ADDR=""
CONNECT_ADDR=""
RUN_ID=""
LAUNCH=false

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Download the latest successful GitHub Actions debug APK and install it via ADB.

Options:
  -p, --pair <ip:port>     Run 'adb pair <ip:port>' before connecting
  -c, --connect <ip:port>  Run 'adb connect <ip:port>' before installing
  -s, --serial <serial>    Target a specific ADB device serial
  -l, --launch             Launch AICore Proxy after installation
  -R, --run <run-id>       Download a specific GitHub Actions run ID
  -r, --repo <owner/repo>  GitHub repository (default: ${REPO})
  -h, --help               Show this help message

Examples:
  $(basename "$0")
  $(basename "$0") -c 192.168.1.42:37421 --launch
  $(basename "$0") -p 192.168.1.42:41235 -c 192.168.1.42:37421 -l
EOF
}

retry() {
    local attempt=1
    while true; do
        if "$@"; then
            return 0
        fi
        if [[ "$attempt" -ge "$MAX_RETRIES" ]]; then
            echo "Command failed after ${MAX_RETRIES} attempts: $*" >&2
            return 1
        fi
        echo "Network/API error (attempt ${attempt}/${MAX_RETRIES}), retrying in 2s..." >&2
        attempt=$((attempt + 1))
        sleep 2
    done
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--pair)
            PAIR_ADDR="${2:-}"
            shift 2
            ;;
        -c|--connect)
            CONNECT_ADDR="${2:-}"
            shift 2
            ;;
        -s|--serial)
            ADB_SERIAL="${2:-}"
            shift 2
            ;;
        -l|--launch)
            LAUNCH=true
            shift
            ;;
        -R|--run)
            RUN_ID="${2:-}"
            shift 2
            ;;
        -r|--repo)
            REPO="${2:-}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

for cmd in gh adb; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Error: '$cmd' is required but not installed." >&2
        exit 1
    fi
done

if [[ -n "$PAIR_ADDR" ]]; then
    echo "Pairing with ${PAIR_ADDR}..."
    adb pair "$PAIR_ADDR"
fi

if [[ -n "$CONNECT_ADDR" ]]; then
    echo "Connecting to ${CONNECT_ADDR}..."
    adb connect "$CONNECT_ADDR"
    if [[ -z "$ADB_SERIAL" ]]; then
        ADB_SERIAL="$CONNECT_ADDR"
    fi
fi

ADB_CMD=(adb)
if [[ -n "$ADB_SERIAL" ]]; then
    ADB_CMD+=(-s "$ADB_SERIAL")
fi

# Verify at least one authorized ADB device is connected
CONNECTED_COUNT=$(adb devices | awk 'NR>1 && $2=="device" {count++} END {print count+0}')
if [[ "$CONNECTED_COUNT" -eq 0 ]]; then
    echo "Error: No authorized ADB device connected." >&2
    echo "Enable Wireless Debugging on your phone, then run:" >&2
    echo "  adb pair <PHONE_IP>:<PAIRING_PORT>   # one-time" >&2
    echo "  $(basename "$0") --connect <PHONE_IP>:<CONNECT_PORT>" >&2
    exit 1
fi

if [[ "$CONNECTED_COUNT" -gt 1 && -z "$ADB_SERIAL" ]]; then
    echo "Error: Multiple ADB devices connected. Specify one with -s <serial>:" >&2
    adb devices >&2
    exit 1
fi

if [[ -z "$RUN_ID" ]]; then
    echo "Finding latest successful CI build for ${REPO}..."
    RUN_ID=$(retry gh run list -R "$REPO" -s success -L 1 --json databaseId -q '.[0].databaseId')
    if [[ -z "$RUN_ID" || "$RUN_ID" == "null" ]]; then
        echo "Error: No successful GitHub Actions run found for ${REPO}." >&2
        exit 1
    fi
fi

TMP_DIR=$(mktemp -d -t aicore-proxy-apk-XXXXXX)
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading artifact '${ARTIFACT_NAME}' from run #${RUN_ID}..."
retry bash -c 'rm -rf "$1"/* && gh run download "$2" -R "$3" -n "$4" -D "$1"' _ \
    "$TMP_DIR" "$RUN_ID" "$REPO" "$ARTIFACT_NAME"

APK_PATH=$(find "$TMP_DIR" -maxdepth 2 -name "*.apk" | head -n 1)
if [[ -z "$APK_PATH" ]]; then
    echo "Error: No APK found inside downloaded artifact." >&2
    exit 1
fi

echo "Installing $(basename "$APK_PATH") via ADB..."
INSTALL_OUT=""
if ! INSTALL_OUT=$("${ADB_CMD[@]}" install -r "$APK_PATH" 2>&1); then
    echo "$INSTALL_OUT" >&2
    if [[ "$INSTALL_OUT" == *"INSTALL_FAILED_UPDATE_INCOMPATIBLE"* ]]; then
        echo "Signature changed from previous install — uninstalling ${PACKAGE_NAME} and reinstalling..."
        "${ADB_CMD[@]}" uninstall "$PACKAGE_NAME"
        "${ADB_CMD[@]}" install "$APK_PATH"
    else
        exit 1
    fi
else
    echo "$INSTALL_OUT"
fi

if [[ "$LAUNCH" == true ]]; then
    echo "Launching ${PACKAGE_NAME}..."
    "${ADB_CMD[@]}" shell am start -n "${PACKAGE_NAME}/${MAIN_ACTIVITY}"
fi

echo "Done!"
