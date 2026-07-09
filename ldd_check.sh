#!/usr/bin/env bash
# Run ldd on every Redis binary in an image and show their shared library dependencies.
# Usage: ./ldd_check.sh [image]
set -euo pipefail

IMAGE="${1:-redis:7-bookworm-hardened}"

docker run --rm "$IMAGE" bash -c '
for bin in /usr/local/bin/redis-*; do
    echo "=== $(basename $bin) ==="
    ldd "$bin" 2>/dev/null || echo "  (not a dynamic executable)"
    echo ""
done
'
