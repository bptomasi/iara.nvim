#!/bin/sh
# Download a pinned GitHub release asset without reusing signed redirects.
set -eu

if [ "$#" -ne 3 ]; then
  printf 'Usage: %s URL OUTPUT SHA256\n' "$0" >&2
  exit 2
fi

for tool in curl sha256sum; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'Missing required command: %s\n' "$tool" >&2
    exit 1
  fi
done

url=$1
output=$2
checksum=$3
temporary=$(mktemp "$output.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Downloading %s\n' "$url"
for attempt in 1 2 3; do
  # GitHub returns short-lived redirects that caches may keep too long.
  request="$url?iara-download=$(date +%s)-$$-$attempt"
  if curl --fail --location --silent --show-error --connect-timeout 15 \
    --max-time 120 --output "$temporary" "$request"; then
    if printf '%s  %s\n' "$checksum" "$temporary" \
      | sha256sum --check --quiet; then
      mv -T -- "$temporary" "$output"
      exit 0
    fi
  fi
  if [ "$attempt" -lt 3 ]; then
    sleep "$attempt"
  fi
done

printf 'Could not download and verify %s after 3 attempts\n' "$url" >&2
exit 1
