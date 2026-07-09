#!/usr/bin/env bash
# Compare installed packages between two Docker images.
# Shows what was removed (and therefore what was autoremoved) going from BASE to HARDENED.
# Usage: ./diff_packages.sh [base-image] [hardened-image]
set -euo pipefail

BASE="${1:-redis:7-bookworm}"
HARDENED="${2:-redis:7-bookworm-hardened}"

base_pkgs=$(docker run --rm "$BASE"     dpkg-query -W -f '${Package}\t${Version}\n' | sort)
hard_pkgs=$(docker run --rm "$HARDENED" dpkg-query -W -f '${Package}\t${Version}\n' | sort)

removed=$(comm -23 <(echo "$base_pkgs" | awk '{print $1}') \
                   <(echo "$hard_pkgs" | awk '{print $1}'))

echo "=== Packages removed: BASE=$BASE → HARDENED=$HARDENED ==="
echo ""
printf "%-35s %s\n" "PACKAGE" "VERSION IN BASE"
printf "%-35s %s\n" "-------" "---------------"
for pkg in $removed; do
    ver=$(echo "$base_pkgs" | awk -v p="$pkg" '$1==p {print $2}')
    printf "%-35s %s\n" "$pkg" "$ver"
done
echo ""
echo "Total removed: $(echo "$removed" | wc -w) packages"
