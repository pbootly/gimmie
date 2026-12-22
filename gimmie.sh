#!/usr/bin/env bash

# Concurrency tracking
pids=()

err() {
    echo "$1"
    exit 1
}

supports_ranges() {
    local status
    status=$(curl -sL -r 0-0 --max-filesize 1 \
        -o /dev/null -w '%{http_code}' "$1")
    [[ "$status" == "206" ]]
}

# Sanitize currently just removes any carrige returns that may be interpreted
# by the http response
sanitize() {
    printf '%s' "${1//$'\r'/}"
}

download() {
    local startrange="${1}"
    local endrange="${2}"
    local chunk="${3}"
    echo "Chunk: $chunk"
    if [ ! -z "${endrange}" ]; then
        curl -s -H "range: bytes=${startrange}-${endrange}" "${URL}" \
            -o "${chunk}.part" &
        pids+=($!)
    else
        curl -s -H "range: bytes=${startrange}-" "${URL}" \
            -o "${chunk}.part"
        pids+=($!)
    fi
}

URL=$(sanitize "${1}")
CONCURRENCY=$(sanitize "${2}")
FILENAME="${3}"

[ -z "${URL}" ] &&
    err "Please enter a URL"
! supports_ranges "$URL" &&
    err "Server does not support range requests or probe failed"

[ -z "${CONCURRENCY}" ] &&
    err "Please enter a concurrency value"

[ -z "${FILENAME}" ] &&
    FILENAME="output.file"

[ -z "$(which curl)" ] &&
    err "curl required - either not installed or not in path"

# Content-Length response from server determines the file size required
filesize=$(sanitize "$(curl -sI "${URL}" | grep -i Content-Length | awk '{print $2}')") ||
    err "Failed to determinie size"

# Divide the file into multiple parts based on concurrency given
# e.g. if a 1G file is found, and a concurrency of 10 is given
# then download 10 100MB chunks (though data is handled in bytes)
rangestart=0
rangesize=$(sanitize $(sanitize $(($filesize / $CONCURRENCY))))
rangechunk="${rangesize}"
for range in $(seq "${CONCURRENCY}"); do
    download $rangestart "${rangesize}" "${range}"
    remaining=$((${filesize} - ${rangesize}))
    rangestart=$((${rangesize} + 1))
    rangesize=$((${rangechunk} + ${rangesize}))
    if [ "${remaining}" -le "${rangechunk}" ]; then
        echo "Getting last chunk"
        lastchunk=$((range + 1))
        echo "Lastchunk number: ${lastchunk}"
        download "${rangestart}" "" "${lastchunk}"
        break
    fi

done

for pid in "${pids[@]}"; do
    wait "${pid}"
done

echo "Rebuilding chunks..."
for chunk in $(seq "${lastchunk}"); do
    cat "${chunk}.part" >>"${FILENAME}"
    rm "${chunk}.part"
done
