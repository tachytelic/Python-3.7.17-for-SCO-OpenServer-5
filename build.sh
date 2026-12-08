#!/bin/sh
# Build Python 3.7.17 natively on SCO OpenServer 5.0.7.
#
# Run this script ON the SCO machine, in a writable directory on /u1.
#
# Required:
#   GCC 3.4.6 or later.  The stock 2.95.3 is C89 only and will not build
#       Python 3.  Set GCC=/path/to/gcc before running, or leave it and the
#       script looks for /usr/local/bin/gcc-3.4.6.
#   FSU pthreads 3.14 at /usr/local/fsu-pthreads-3.14.  This is a hard
#       prerequisite, not an option: Python 3.7 removed --without-threads
#       (bpo-31370) and OpenServer's libc exports no pthread_* at all.
#       See ../fsu-pthreads-probe/README.md for how to build it.
#   /usr/gnu/bin/{gmake,gtar}, /usr/bin/patch, /bin/sed
#   bash 5.2 at /usr/local/bash-5.2, or any bash on PATH.  SCO's /bin/sh is
#       the original Bourne shell and configure is very slow under it.
#   curl or wget, OR drop Python-3.7.17.tgz next to this script.
#
# Recommended, each enabling an optional module:
#   OpenSSL 1.0.2q configured WITH threads, at
#       /usr/local/openssl-1.0.2q-threads  ->  ssl, hashlib
#       The copy at /usr/local that curl-sco uses was configured without
#       threads, and _ssl.c refuses to compile against it.  Build one with:
#         CC=gcc-3.4.6 ./Configure threads -D_REENTRANT no-shared no-asm \
#             --prefix=/usr/local/openssl-1.0.2q-threads sco5-gcc
#         gmake depend && gmake && gmake install_sw
#       The explicit -D_REENTRANT is needed because the sco5-gcc target
#       leaves thread_cflag as "(unknown)", and Configure then refuses
#       "threads" until a compiler option is given by hand.
#   XZ Utils at /usr/local/xz-5.8.3                      ->  lzma
#   SQLite at /usr/local/{include,lib}                   ->  sqlite3
#
# Output: ./py_install/ - a relocatable Python install.

set -e

SCRIPT_DIR=`cd \`dirname "$0"\` && pwd`
VERSION=3.7.17
TARBALL=Python-${VERSION}.tgz
SRCDIR=Python-${VERSION}

FSU=/usr/local/fsu-pthreads-3.14
SSL_THREADS=/usr/local/openssl-1.0.2q-threads
XZ=/usr/local/xz-5.8.3

PATH=/usr/local/bin:/usr/gnu/bin:/usr/ccs/bin:/usr/bin:/bin
export PATH

if [ -n "$GCC" ]; then
    CC="$GCC"
elif [ -x /usr/local/bin/gcc-3.4.6 ]; then
    CC=/usr/local/bin/gcc-3.4.6
else
    CC="${CC:-gcc}"
fi
export CC

gcc_ver=`$CC -dumpversion 2>/dev/null`
case "$gcc_ver" in
    2.*)
        echo "ERROR: $CC is GCC $gcc_ver, which is C89 only." >&2
        echo "       Python 3.7 needs GCC 3.4.6 or later." >&2
        exit 1 ;;
esac
echo "Using $CC (GCC $gcc_ver)"

if [ ! -f "$FSU/lib/libgthreads.a" ]; then
    echo "ERROR: FSU pthreads not found at $FSU." >&2
    echo "       Python 3.7 cannot be built without threads on this" >&2
    echo "       platform.  See ../fsu-pthreads-probe/README.md." >&2
    exit 1
fi
echo "Using FSU pthreads at $FSU"

# Pick a shell for configure.  Bourne works but takes many times longer.
CONFIG_SHELL=/bin/sh
for b in /usr/local/bash-5.2/bin/bash /usr/local/bin/bash /bin/bash; do
    if [ -x "$b" ]; then CONFIG_SHELL="$b"; break; fi
done
echo "Running configure under $CONFIG_SHELL"

if [ ! -f "$TARBALL" ]; then
    echo "Fetching $TARBALL..."
    if [ -x /usr/local/bin/curl ]; then
        /usr/local/bin/curl -LO "https://www.python.org/ftp/python/${VERSION}/${TARBALL}"
    elif which wget >/dev/null 2>&1; then
        wget --no-check-certificate "https://www.python.org/ftp/python/${VERSION}/${TARBALL}"
    else
        echo "ERROR: no curl or wget.  Drop $TARBALL next to this script." >&2
        exit 1
    fi
fi

if [ ! -d "$SRCDIR" ]; then
    echo "Unpacking $TARBALL..."
    gtar xzf "$TARBALL"
fi

echo "Applying SCO compatibility patches..."
cd "$SRCDIR"
if [ -f .sco_patched ]; then
    echo "  (already applied, skipping)"
else
    patch -p1 < "$SCRIPT_DIR/patches/python-${VERSION}-sco.patch"
    touch .sco_patched
fi

INC="-I$FSU/include"
LIB="-L$FSU/lib"

if [ -f "$SSL_THREADS/include/openssl/opensslconf.h" ]; then
    if grep -q "define OPENSSL_THREADS" "$SSL_THREADS/include/openssl/opensslconf.h"; then
        echo "Using thread-safe OpenSSL at $SSL_THREADS"
        INC="-I$SSL_THREADS/include $INC"
        LIB="-L$SSL_THREADS/lib $LIB"
    else
        echo "NOTE: $SSL_THREADS exists but OPENSSL_THREADS is not defined in"
        echo "      its opensslconf.h.  ssl and hashlib will be skipped."
    fi
else
    echo "NOTE: no thread-safe OpenSSL at $SSL_THREADS."
    echo "      The 'ssl' and 'hashlib' modules will be skipped: Python 3.7"
    echo "      refuses to build them unless OPENSSL_THREADS is defined, and"
    echo "      the OpenSSL at /usr/local was configured without threads."
    echo "      See the header of this script for the Configure line."
fi

if [ -f "$XZ/include/lzma.h" ]; then
    echo "Using XZ Utils at $XZ"
    INC="$INC -I$XZ/include"
    LIB="$LIB -L$XZ/lib"
else
    echo "NOTE: no lzma.h at $XZ/include.  The 'lzma' module will be skipped."
fi

INC="$INC -I/usr/local/include"
LIB="$LIB -L/usr/local/lib"

if [ ! -f /usr/local/lib/libsqlite3.a ] && [ ! -f /usr/local/lib/libsqlite3.so ]; then
    echo "NOTE: no libsqlite3 at /usr/local/lib.  'sqlite3' will be skipped."
fi

echo "Configuring..."
# Three configure arguments and one environment variable need explaining.
#
# unistd_defines_pthreads=no works round a bug in CPython's configure.  When
# pthreads link with no special option it takes the ac_cv_pthread_is_default
# branch, which sets posix_threads=yes but never runs the test for
# _POSIX_THREADS in <unistd.h>.  The later
#     if test "$unistd_defines_pthreads" = "no"
# then compares an empty string, so _POSIX_THREADS is never defined and
# Include/pythread.h stops the build with "Require native threads".
# OpenServer's <unistd.h> certainly does not define it, so answer the
# question configure forgot to ask.
#
# --without-c-locale-coercion turns off PEP 538.  That code calls setenv(),
# which OpenServer's libc has not got (only putenv), so the link fails;
# and the coercion has nothing to coerce to, since the box has no UTF-8
# locale at all.
#
# --without-pymalloc, as for 3.4 and 3.6 before it.
unistd_defines_pthreads=no
export unistd_defines_pthreads

CFLAGS="-O2 -std=gnu99 -DSCO5" \
CPPFLAGS="$INC" \
LDFLAGS="$LIB" \
LIBS="-lgthreads" \
"$CONFIG_SHELL" ./configure \
    --prefix="$SCRIPT_DIR/py_install" \
    --without-pymalloc \
    --without-c-locale-coercion

echo "Post-configure tweaks..."
# 1. Disable HAVE_KQUEUE.  SCO has a <sys/event.h> from some package but the
#    kqueue API is incomplete; without this, Modules/selectmodule.c will not
#    compile and the select extension is silently dropped.
sed "s|^#define HAVE_KQUEUE 1\$|/* #undef HAVE_KQUEUE */|" pyconfig.h > pyconfig.h.new
mv pyconfig.h.new pyconfig.h

# 2. Disable HAVE_POLL.  poll() is unreliable once FSU pthreads has
#    initialised: it is correct whenever a descriptor is already ready or the
#    timeout is 0, and it never returns at all when it has to wait for more
#    than two or three clock ticks.  Reproducible in C, so it is not a
#    CPython problem; see ../fsu-pthreads-probe/README.md.  CPython reaches
#    for poll() in two places that matter, socketmodule.c's internal_select
#    (so every socket timeout) and selectors.py (so asyncio, subprocess and
#    socketserver), and both hang with it enabled.  select() is correct, and
#    is what CPython falls back to.
sed "s|^#define HAVE_POLL 1\$|/* #undef HAVE_POLL */|" pyconfig.h > pyconfig.h.new
mv pyconfig.h.new pyconfig.h

# 3. Disable HAVE_WCSFTIME.  configure finds wcsftime() in OpenServer's libc
#    and time_strftime() then uses it in place of strftime().  SCO's
#    wcsftime returns 0 for almost every real format string, so
#    time.strftime and datetime.strftime hand back an empty string with no
#    error: "%Y" gives "2026" but "%Y-%m-%d", "%H:%M" and even "%%" all give
#    "".  The same formats against the same struct tm are correct through
#    strftime, so this is wcsftime alone.  CPython already does exactly this
#    for Windows in Modules/timemodule.c, for a narrower wcsftime fault.
sed "s|^#define HAVE_WCSFTIME 1\$|/* #undef HAVE_WCSFTIME */|" pyconfig.h > pyconfig.h.new
mv pyconfig.h.new pyconfig.h

# 4. Replace -std=c99 with -std=gnu99.  Strict C99 hides POSIX declarations
#    such as struct sigaction in SCO's headers.
sed "s|-std=c99|-std=gnu99|g" Makefile > Makefile.new
mv Makefile.new Makefile

# 5. Declare the POSIX clocks.  OpenServer's libc has none of them; FSU
#    pthreads supplies clock_gettime and clock_getres, both over
#    gettimeofday.  Its declarations live in
#    <pthread/types.h> and <pthread/signal.h>, which the interpreter's timing
#    code does not include, so they are restated here.  The guard names are
#    shared with those headers, so whichever is seen first wins.
#    The 3.6 port shipped its own implementation appended to pytime.c; with
#    FSU present that would be a duplicate definition.
if grep -q "_SCO_CLOCK_DECLS" pyconfig.h; then
    echo "  clock declarations already present"
else
    END_LINE=`grep -n '^#endif /\*Py_PYCONFIG_H\*/' pyconfig.h | head -1 | cut -d: -f1`
    BEFORE_END=`expr $END_LINE - 1`
    head -$BEFORE_END pyconfig.h > pyconfig.h.new
    cat >> pyconfig.h.new <<'EOF'

/* POSIX clocks, supplied by FSU pthreads.  See build.sh. */
#ifndef _SCO_CLOCK_DECLS
#define _SCO_CLOCK_DECLS
#ifndef _CLOCKID_T_DEFINED
#define _CLOCKID_T_DEFINED
typedef int clockid_t;
#endif
#ifndef CLOCK_REALTIME
#define CLOCK_REALTIME  0
#endif
#ifndef CLOCK_MONOTONIC
#define CLOCK_MONOTONIC 1
#endif
struct timespec;
extern int clock_gettime(int, struct timespec *);
extern int clock_getres(int, struct timespec *);
#endif /* _SCO_CLOCK_DECLS */

/* Every thread gets a 1 MiB stack.  FSU's default is 12288 bytes, which is
 * about twenty five frames of the evaluation loop: enough to start a thread
 * and nothing like enough to run Python in one.  Overrunning it does not
 * fault, it corrupts the thread below, so the symptom is a crash or a wedge
 * somewhere unrelated.  This has to be done here rather than with
 * threading.stack_size(), which is accepted and read back on this platform
 * but has no effect.  See README.md. */
#ifndef THREAD_STACK_SIZE
#define THREAD_STACK_SIZE 0x100000
#endif

#endif /*Py_PYCONFIG_H*/
EOF
    mv pyconfig.h.new pyconfig.h
fi

echo "Compiling (long - go make tea)..."
gmake

echo "Installing to $SCRIPT_DIR/py_install/..."
umask 022
# The ensurepip step fails: pip's vendored rich imports platform.uname(),
# which runs `uname -p` through os.popen and gets EINVAL back on 5.0.7.
# The interpreter and the standard library install correctly first.
gmake -s install || true

echo "Stripping binaries..."
strip "$SCRIPT_DIR/py_install/bin/python3.7" 2>/dev/null || true
find "$SCRIPT_DIR/py_install" -name "*.so" -exec strip {} \; 2>/dev/null || true

# Wire up an HTTPS-capable CA bundle.  OpenSSL's compile-time default cafile
# is /usr/local/ssl/cert.pem, which is where Python's ssl module looks.  If
# curl-sco is installed, Mozilla's bundle is already at
# /usr/local/etc/ssl/cert.pem.
if [ ! -e /usr/local/ssl/cert.pem ] && [ -f /usr/local/etc/ssl/cert.pem ]; then
    if mkdir -p /usr/local/ssl/certs 2>/dev/null && \
       ln -s /usr/local/etc/ssl/cert.pem /usr/local/ssl/cert.pem 2>/dev/null; then
        echo "Linked CA bundle: /usr/local/ssl/cert.pem -> /usr/local/etc/ssl/cert.pem"
    fi
fi
if [ ! -e /usr/local/ssl/cert.pem ]; then
    echo
    echo "WARNING: no CA bundle at /usr/local/ssl/cert.pem."
    echo "  HTTPS verification will fail until you provide one.  Either"
    echo "  install curl-sco, which provides /usr/local/etc/ssl/cert.pem and"
    echo "  then re-run this script, drop a Mozilla bundle there yourself, or"
    echo "  set SSL_CERT_FILE per invocation."
fi

ls -l "$SCRIPT_DIR/py_install/bin/python3"
echo
echo "Built: $SCRIPT_DIR/py_install/"
echo "Test it: $SCRIPT_DIR/py_install/bin/python3 --version"
echo
echo "To package: gtar czf python-${VERSION}-sco.tar.gz py_install"
