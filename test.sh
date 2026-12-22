#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
README_FILE="${README_FILE:-${SCRIPT_DIR}/README.md}"
GIMMIE_SCRIPT="${SCRIPT_DIR}/gimmie.sh"
BAR_WIDTH=25
IS_TTY=0
if [ -t 1 ]; then
    IS_TTY=1
fi

WORKDIR="$(mktemp -d)"
ACTIVE_PID=""

cleanup() {
    if [ -n "${ACTIVE_PID}" ] && kill -0 "${ACTIVE_PID}" 2>/dev/null; then
        kill "${ACTIVE_PID}" 2>/dev/null || true
    fi
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT

extract_readme_url() {
    awk '/\.\/gimmie\.sh[[:space:]]+https?:\/\// {
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^https?:\/\//) {
                print $i
                exit
            }
        }
    }' "${1}"
}

extract_readme_concurrency() {
    awk '/\.\/gimmie\.sh[[:space:]]+https?:\/\// {
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^https?:\/\// && (i + 1) <= NF && $(i + 1) ~ /^[0-9]+$/) {
                print $(i + 1)
                exit
            }
        }
    }' "${1}"
}

file_size() {
    local path="${1}"
    if stat -c%s "${path}" >/dev/null 2>&1; then
        stat -c%s "${path}"
    else
        stat -f%z "${path}"
    fi
}

compute_md5() {
    local file="${1}"
    if command -v md5sum >/dev/null 2>&1; then
        md5sum "${file}" | awk '{print $1}'
    elif command -v md5 >/dev/null 2>&1; then
        md5 -q "${file}"
    else
        echo "Error: neither md5sum nor md5 is installed" >&2
        return 1
    fi
}

format_mb() {
    awk -v bytes="${1}" 'BEGIN { printf "%.1f MB", bytes / 1048576 }'
}

draw_status_bar() {
    local pct="${1}"
    local label="${2}"
    local final="${3:-0}"

    if [ "${pct}" -lt 0 ]; then pct=0; fi
    if [ "${pct}" -gt 100 ]; then pct=100; fi

    local filled=$((pct * BAR_WIDTH / 100))
    local empty=$((BAR_WIDTH - filled))
    local bar=""
    local i
    for ((i = 0; i < filled; i++)); do
        bar="${bar}#"
    done
    for ((i = 0; i < empty; i++)); do
        bar="${bar}-"
    done

    if [ "${IS_TTY}" -eq 1 ]; then
        if [ "${final}" -eq 1 ]; then
            printf '\r\033[K[%s] %3d%% | %s\n' "${bar}" "${pct}" "${label}"
        else
            printf '\r\033[K[%s] %3d%% | %s' "${bar}" "${pct}" "${label}"
        fi
    else
        printf '[%s] %3d%% | %s\n' "${bar}" "${pct}" "${label}"
    fi
}

current_download_bytes() {
    local mode="${1}"
    local target="${2}"
    local total=0
    local f size

    if [ "${mode}" = "single" ]; then
        if [ -f "${target}" ]; then
            total=$(file_size "${target}" 2>/dev/null || echo 0)
        fi
    else
        for f in "${WORKDIR}"/*.part "${target}"; do
            if [ -f "${f}" ]; then
                size=$(file_size "${f}" 2>/dev/null || echo 0)
                total=$((total + size))
            fi
        done
    fi
    printf '%s' "${total}"
}

monitor_progress() {
    local pid="${1}"
    local expected_bytes="${2}"
    local start_pct="${3}"
    local end_pct="${4}"
    local label="${5}"
    local mode="${6}"
    local target="${7}"
    local last_milestone=-1

    while kill -0 "${pid}" 2>/dev/null; do
        local bytes pct sub_pct milestone
        bytes=$(current_download_bytes "${mode}" "${target}")
        if [ "${bytes}" -gt "${expected_bytes}" ]; then
            bytes="${expected_bytes}"
        fi

        if [ "${expected_bytes}" -gt 0 ]; then
            sub_pct=$((bytes * 100 / expected_bytes))
            pct=$((start_pct + (end_pct - start_pct) * bytes / expected_bytes))
        else
            sub_pct=0
            pct="${start_pct}"
        fi

        if [ "${IS_TTY}" -eq 1 ]; then
            draw_status_bar "${pct}" "${label} ($(format_mb "${bytes}") / $(format_mb "${expected_bytes}"))" 0
            sleep 0.5
        else
            milestone=$((sub_pct / 25 * 25))
            if [ "${milestone}" -gt "${last_milestone}" ]; then
                draw_status_bar "${pct}" "${label} (${milestone}% - $(format_mb "${bytes}") / $(format_mb "${expected_bytes}"))" 1
                last_milestone="${milestone}"
            fi
            sleep 2
        fi
    done

    draw_status_bar "${end_pct}" "${label} - complete" 1
}

# Step 1: Parse and verify README.md URL
if [ ! -f "${README_FILE}" ]; then
    echo "Error: README file not found at ${README_FILE}" >&2
    exit 1
fi

if [ ! -x "${GIMMIE_SCRIPT}" ]; then
    echo "Error: gimmie.sh not found or not executable at ${GIMMIE_SCRIPT}" >&2
    exit 1
fi

URL="${URL:-$(extract_readme_url "${README_FILE}")}"
CONCURRENCY="${CONCURRENCY:-$(extract_readme_concurrency "${README_FILE}")}"
CONCURRENCY="${CONCURRENCY:-20}"

if [ -z "${URL}" ]; then
    echo "Error: Failed to extract test URL from ${README_FILE}" >&2
    exit 1
fi

draw_status_bar 0 "Step 1/5: Verifying README.md URL (${URL})" 1

HEADERS="$(curl -fsSI "${URL}")" || {
    draw_status_bar 0 "Step 1/5: FAILED - URL unreachable: ${URL}" 1
    exit 1
}

EXPECTED_SIZE="$(printf '%s\n' "${HEADERS}" | awk 'tolower($1) == "content-length:" { gsub("\r", "", $2); print $2; exit }')"
if [ -z "${EXPECTED_SIZE}" ] || [ "${EXPECTED_SIZE}" -le 0 ]; then
    draw_status_bar 0 "Step 1/5: FAILED - Could not determine Content-Length for ${URL}" 1
    exit 1
fi

draw_status_bar 10 "Step 1/5: URL verified ($(format_mb "${EXPECTED_SIZE}"), concurrency=${CONCURRENCY})" 1

# Step 2: Download with standard curl
CURL_FILE="${WORKDIR}/standard_curl.dat"
curl -fsSL "${URL}" -o "${CURL_FILE}" 2>"${WORKDIR}/curl.err" &
ACTIVE_PID=$!
monitor_progress "${ACTIVE_PID}" "${EXPECTED_SIZE}" 10 50 "Step 2/5: Downloading with standard curl" "single" "${CURL_FILE}"
if ! wait "${ACTIVE_PID}"; then
    ACTIVE_PID=""
    draw_status_bar 50 "Step 2/5: FAILED - Standard curl download failed" 1
    cat "${WORKDIR}/curl.err" >&2 || true
    exit 1
fi
ACTIVE_PID=""

# Step 3: Download with gimmie.sh
GIMMIE_OUT="gimmie_output.dat"
GIMMIE_FILE="${WORKDIR}/${GIMMIE_OUT}"
(cd "${WORKDIR}" && "${GIMMIE_SCRIPT}" "${URL}" "${CONCURRENCY}" "${GIMMIE_OUT}") >"${WORKDIR}/gimmie.log" 2>&1 &
ACTIVE_PID=$!
monitor_progress "${ACTIVE_PID}" "${EXPECTED_SIZE}" 50 90 "Step 3/5: Downloading with gimmie.sh" "parts" "${GIMMIE_FILE}"
if ! wait "${ACTIVE_PID}"; then
    ACTIVE_PID=""
    draw_status_bar 90 "Step 3/5: FAILED - gimmie.sh exited with an error" 1
    cat "${WORKDIR}/gimmie.log" >&2 || true
    exit 1
fi
ACTIVE_PID=""

# Step 4: Compute MD5 checksums
draw_status_bar 92 "Step 4/5: Computing MD5 checksums" 1
CURL_SIZE="$(file_size "${CURL_FILE}")"
GIMMIE_SIZE="$(file_size "${GIMMIE_FILE}")"
CURL_MD5="$(compute_md5 "${CURL_FILE}")"
GIMMIE_MD5="$(compute_md5 "${GIMMIE_FILE}")"
draw_status_bar 95 "Step 4/5: MD5 checksums computed" 1

# Step 5: Compare MD5 checksums and sizes
echo ""
echo "Test URL:          ${URL}"
echo "Expected size:     ${EXPECTED_SIZE} bytes"
echo "standard_curl:     ${CURL_MD5} (${CURL_SIZE} bytes)"
echo "gimmie.sh:         ${GIMMIE_MD5} (${GIMMIE_SIZE} bytes)"
echo ""

if [ "${CURL_SIZE}" -ne "${EXPECTED_SIZE}" ] || [ "${GIMMIE_SIZE}" -ne "${EXPECTED_SIZE}" ]; then
    draw_status_bar 100 "Step 5/5: FAIL - File sizes do not match Content-Length" 1
    exit 1
fi

if [ -z "${CURL_MD5}" ] || [ "${CURL_MD5}" != "${GIMMIE_MD5}" ]; then
    draw_status_bar 100 "Step 5/5: FAIL - MD5 checksums do not match" 1
    exit 1
fi

draw_status_bar 100 "Step 5/5: PASS - MD5 checksums match!" 1
