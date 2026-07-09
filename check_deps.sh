#!/usr/bin/env bash
# Runs inside redis:7-bookworm to verify that candidate packages are safe to remove.
# Usage: docker run --rm redis:7-bookworm bash < check_deps.sh
set -euo pipefail

IMAGE="${1:-redis:7-bookworm}"

# Packages we want to remove and the binary paths owned by each
declare -A PKG_BINS=(
    ["perl-base"]="/usr/bin/perl"
    ["gpgv"]="/usr/bin/gpgv"
    ["tar"]="/bin/tar"
    ["gzip"]="/bin/gzip"
)

REDIS_BINS=(/usr/local/bin/redis-server /usr/local/bin/redis-cli /usr/local/bin/redis-sentinel)

echo "========================================"
echo " Dependency check for: $IMAGE"
echo "========================================"

docker run --rm "$IMAGE" bash -s << 'INNER'
set -euo pipefail

CANDIDATES=(perl-base gpgv tar gzip)
REDIS_BINS=(/usr/local/bin/redis-server /usr/local/bin/redis-cli /usr/local/bin/redis-sentinel)

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() { echo -e "  ${GREEN}PASS${NC} $*"; }
warn() { echo -e "  ${YELLOW}WARN${NC} $*"; }
fail() { echo -e "  ${RED}FAIL${NC} $*"; }

for pkg in "${CANDIDATES[@]}"; do
    echo ""
    echo "----------------------------------------"
    echo "Package: $pkg"
    echo "----------------------------------------"

    # --- Layer 1: package dependency graph ---
    echo "[1] Reverse package dependencies (--installed):"
    # rdepends output starts with the package name itself on the first line, then lists dependents
    rdeps=$(apt-cache rdepends --installed "$pkg" 2>/dev/null | tail -n +2 | grep -v '^ *|' | sed 's/^ *//' | sort -u)
    if [ -z "$rdeps" ]; then
        pass "No installed package declares a dependency on $pkg"
    else
        fail "The following installed packages depend on $pkg:"
        echo "$rdeps" | sed 's/^/      /'
    fi

    # --- Layer 2: ELF shared library linkage ---
    echo "[2] Shared library linkage in Redis binaries:"
    # Get the .so files owned by this package
    pkg_libs=$(dpkg -L "$pkg" 2>/dev/null | grep '\.so' || true)
    if [ -z "$pkg_libs" ]; then
        pass "$pkg owns no shared libraries — no ldd check needed"
    else
        echo "  Libraries owned by $pkg:"
        echo "$pkg_libs" | sed 's/^/    /'
        linked=false
        for bin in "${REDIS_BINS[@]}"; do
            [ -f "$bin" ] || continue
            for lib in $pkg_libs; do
                libname=$(basename "$lib")
                if ldd "$bin" 2>/dev/null | grep -q "$libname"; then
                    fail "$bin links to $libname"
                    linked=true
                fi
            done
        done
        if [ "$linked" = false ]; then
            pass "No Redis binary links to any library owned by $pkg"
        fi
    fi

    # --- Layer 3: runtime invocation in scripts and configs ---
    echo "[3] Runtime invocation check (scripts/configs referencing $pkg binary):"
    pkg_bin=$(dpkg -L "$pkg" 2>/dev/null | grep '^/usr/bin\|^/bin' | head -1 || true)
    if [ -n "$pkg_bin" ]; then
        hits=$(grep -r "$pkg_bin" /etc /usr/local/etc /usr/local/bin 2>/dev/null | grep -v Binary | head -5 || true)
        if [ -z "$hits" ]; then
            pass "No scripts or configs reference $pkg_bin"
        else
            warn "Found references to $pkg_bin:"
            echo "$hits" | sed 's/^/    /'
        fi
    else
        pass "No user-facing binary found for $pkg"
    fi
done

echo ""
echo "========================================"
echo " Summary"
echo "========================================"
echo "Packages that passed all 3 layers can be safely removed."
echo "Packages with FAIL in any layer must be kept."
INNER
