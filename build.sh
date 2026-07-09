#!/usr/bin/env bash
# Builds the hardened Redis image.
# Usage: ./build.sh [--skip-check] [--tag myrepo/redis:hardened]
set -euo pipefail

IMAGE_TAG="redis:7-bookworm-hardened"
SKIP_CHECK=false

for arg in "$@"; do
    case $arg in
        --skip-check) SKIP_CHECK=true ;;
        --tag) shift; IMAGE_TAG="$1" ;;
        --tag=*) IMAGE_TAG="${arg#*=}" ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$SKIP_CHECK" = false ]; then
    echo "==> Running dependency safety check on base image first..."
    bash "$SCRIPT_DIR/check_deps.sh" redis:7-bookworm
    echo ""
    read -r -p "Continue with build? [y/N] " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 1; }
fi

echo "==> Building $IMAGE_TAG ..."
docker build -t "$IMAGE_TAG" "$SCRIPT_DIR"

echo ""
echo "==> Build complete: $IMAGE_TAG"
echo ""
echo "==> CVE surface comparison (requires grype):"
if command -v grype &>/dev/null; then
    echo "  Scanning base image..."
    grype redis:7-bookworm -o table 2>/dev/null > /tmp/grype_base.txt
    echo "  Scanning hardened image..."
    grype "$IMAGE_TAG" -o table 2>/dev/null > /tmp/grype_hardened.txt

    base_count=$(grep -c CVE /tmp/grype_base.txt 2>/dev/null || echo 0)
    hardened_count=$(grep -c CVE /tmp/grype_hardened.txt 2>/dev/null || echo 0)
    echo ""
    echo "  Base image CVEs:     $base_count"
    echo "  Hardened image CVEs: $hardened_count"
    echo "  Eliminated:          $((base_count - hardened_count))"
    cp /tmp/grype_hardened.txt "$SCRIPT_DIR/grype_out_1"
    echo ""
    echo "  Full hardened scan saved to grype_out_1"
else
    echo "  (grype not found — skipping scan comparison)"
fi
