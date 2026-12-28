#!/usr/bin/env bash
# Build gcc 8.5.0 from source on the Jetson Nano, resumable across resets.
# - single-stage (--disable-bootstrap): built with the host gcc, ~60% faster
# - math libs reused from apt (no download/build of gmp/mpfr/mpc/isl)
# - libsanitizer disabled (fragile against glibc >= 2.34; not needed for CUDA work)
set -u
LOG=/var/log/gcc85-build.log
SRC=/opt/build/gcc-8.5.0
BUILD=/opt/build/gcc85-build
PFX=/usr/local/gcc-8.5
STATE=/var/lib/gcc85-build.attempts
DONE=/var/lib/gcc85-build.done

exec >>"$LOG" 2>&1
echo "==== $(date -Is) gcc-8.5 build attempt start ===="

if [ -x "$PFX/bin/gcc-8" ] || [ -x "$PFX/bin/gcc" ]; then
    for c in "$PFX/bin/gcc-8" "$PFX/bin/gcc"; do
        [ -x "$c" ] && { "$c" --version | head -1; break; }
    done
    echo "GCC85_DONE (already built)"
    touch "$DONE"
    exit 0
fi

n=$(cat "$STATE" 2>/dev/null || echo 0)
n=$((n + 1)); echo "$n" >"$STATE"
echo "attempt $n"
if [ "$n" -gt 30 ]; then echo "GIVING_UP gcc build after $n attempts"; exit 1; fi

# ---- prerequisites (idempotent) ----
export DEBIAN_FRONTEND=noninteractive
apt-get -y -o Dpkg::Options::=--force-confold install \
    build-essential gawk bison flex texinfo wget xz-utils \
    libgmp-dev libmpfr-dev libmpc-dev libisl-dev || { echo "prereq install failed"; exit 1; }

mkdir -p /opt/build
cd /opt/build || exit 1

# ---- fetch source ----
for url in \
    https://ftp.gnu.org/gnu/gcc/gcc-8.5.0/gcc-8.5.0.tar.xz \
    https://mirrors.ocf.berkeley.edu/gnu/gcc/gcc-8.5.0/gcc-8.5.0.tar.xz \
    https://mirrors.kernel.org/gnu/gcc/gcc-8.5.0/gcc-8.5.0.tar.xz ; do
    echo "fetch $url"
    wget -q -N "$url" && break
done
[ -s gcc-8.5.0.tar.xz ] || { echo "download failed"; exit 1; }
xz -tq gcc-8.5.0.tar.xz || { echo "corrupt tarball"; exit 1; }
[ -f "$SRC/configure" ] || { tar -xf gcc-8.5.0.tar.xz; }

# ---- configure once ----
cd "$BUILD" || { mkdir -p "$BUILD"; cd "$BUILD"; }
[ -f Makefile ] || {
    echo "configuring"
    "$SRC/configure" \
        --prefix="$PFX" \
        --enable-languages=c,c++ \
        --disable-multilib \
        --disable-bootstrap \
        --disable-libsanitizer \
        --disable-libcc1 \
        --disable-werror \
        --with-system-zlib \
        --with-gmp=/usr --with-mpfr=/usr --with-mpc=/usr --with-isl=/usr \
        || { echo "configure failed"; exit 1; }
}

# ---- compile, resumable; back off -j on OOM ----
J=$(cat /var/lib/gcc85-build.jobs 2>/dev/null || echo 4)
for pass in 1 2 3 4; do
    echo "make -j$J (pass $pass) start $(date -Is)"
    nice -n 15 make -j"$J"
    rc=$?
    echo "make rc=$rc at $(date -Is)"
    if [ $rc -eq 0 ]; then
        break
    fi
    if [ $rc -ge 128 ]; then
        echo "killed (likely OOM); reducing -j"
        J=$((J > 2 ? J - 1 : 1))
    fi
    echo "$J" > /var/lib/gcc85-build.jobs
done
[ "$rc" -eq 0 ] || { echo "make failed; state kept for resume"; exit 1; }

# ---- install ----
make install-strip || { echo "install failed"; exit 1; }

# ---- normalise driver names ----
# A vanilla GCC install produces $prefix/bin/{gcc,g++,cpp} and target-prefixed
# names, NOT the Debian-style "gcc-8"/"g++-8" suffix (that needs
# --program-suffix=-8). Create the suffixed aliases so both conventions work,
# including nvcc -ccbin and any script that expects gcc-8.
for pair in "gcc:gcc-8" "g++:g++-8" "cpp:cpp-8"; do
    src=${pair%%:*}; dst=${pair##*:}
    if [ -x "$PFX/bin/$src" ] && [ ! -e "$PFX/bin/$dst" ]; then
        ln -s "$src" "$PFX/bin/$dst"
    fi
done

# ---- sanity check (must FAIL the build, not just print) ----
GCCBIN=""
for c in "$PFX/bin/gcc-8" "$PFX/bin/gcc"; do
    [ -x "$c" ] && { GCCBIN=$c; break; }
done
if [ -z "$GCCBIN" ]; then
    echo "SANITY FAILED: no gcc driver under $PFX/bin"
    ls -l "$PFX/bin" 2>/dev/null | head -10
    exit 1
fi
"$GCCBIN" --version | head -1

cat >/tmp/gcc85-test.cpp <<'EOF'
#include <cstdio>
#include <complex>
int main(){ std::complex<double> z(1,2); printf("ok %f %g\n", z.real(), z.imag()); return 0; }
EOF
# gcc-8 -> g++-8, gcc -> g++. Do NOT do ${GCCBIN%gcc}g++: "gcc-8" does not end
# in "gcc", so that produced the nonexistent ".../gcc-8g++" and the sanity
# check failed on a perfectly good build.
case "$(basename "$GCCBIN")" in
    gcc-8) GXXBIN="$PFX/bin/g++-8"; [ -x "$GXXBIN" ] || GXXBIN="$PFX/bin/g++" ;;
    *)     GXXBIN="$PFX/bin/g++" ;;
esac
if ! "$GXXBIN" -std=c++14 -o /tmp/gcc85-test /tmp/gcc85-test.cpp; then
    echo "SANITY FAILED: g++ cannot compile (tried $GXXBIN)"
    exit 1
fi
if ! /tmp/gcc85-test; then
    echo "SANITY FAILED: test binary did not run"
    exit 1
fi

echo "GCC85_DONE"
touch "$DONE"
exit 0