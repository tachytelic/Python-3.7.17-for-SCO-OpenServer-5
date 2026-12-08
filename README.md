# Python 3.7.17 for SCO OpenServer 5

A working build of [Python 3.7.17](https://www.python.org/) (June 2023, the
final 3.7 release) for **SCO OpenServer 5.0.7**, **with real threads**,
TLS via OpenSSL 1.0.2q, and `sqlite3`.

```
$ python3 --version
Python 3.7.17

$ python3 -c 'import threading; print(threading.active_count())'
1

$ python3 -c 'from dataclasses import dataclass; print("dataclasses too")'
dataclasses too
```

Just want to run Python 3.7 on your SCO box? Skip to **[Install](#install)**.

## Why this is the interesting one

Every earlier port here stopped at Python 3.6, for one reason: 3.7 removed
the `--without-threads` configure option, so the interpreter has to have a
working `pthread_create`, and OpenServer's libc exports no `pthread_*` at
all. The only threading on the box was GNU Pth, which is cooperative: no
preemption, and one blocking system call stops every thread.

That changed with [FSU pthreads 3.14](https://github.com/tachytelic/FSU-Pthreads-3.14-for-SCO-OpenServer-5),
which gives 5.0.7 real preemptive threads with I/O that blocks only the
calling thread. This build is its first consumer, and finding what it took
to run turned up three bugs in the threads library and two in the platform.

What you get over 3.6:

- **Real `threading`**, `queue`, `concurrent.futures`, `asyncio` with a
  running event loop, and `multiprocessing`
- **`dataclasses`** (PEP 557)
- **`contextvars`** (PEP 567)
- **Postponed annotation evaluation** (`from __future__ import annotations`)
- **`breakpoint()`** (PEP 553)
- `importlib.resources`, `time.*_ns()` nanosecond clocks, dict insertion
  order as a language guarantee, and the `async`/`await` keywords proper

What you still do not get, because they are 3.8 or later: the walrus
operator, positional-only parameters, `match`/`case`, and the 3.9 generics.

## Install

> **Fresh SCO box?** Install [curl with TLS](https://github.com/tachytelic/curl-7.88.1-for-SCO-OpenServer-5)
> first. That is the only file that has to be transferred with `scp`;
> everything else is then fetched over HTTPS from GitHub.

The tarball is 46 MB compressed and 151 MB unpacked, so check `df -k /u1`
first and unpack somewhere with room.

```sh
# On the SCO box
/usr/local/bin/curl -LO https://github.com/tachytelic/Python-3.7.17-for-SCO-OpenServer-5/releases/download/v1.0.1/python-3.7.17-sco.tar.gz
gtar xzf python-3.7.17-sco.tar.gz
mv py_install /usr/local/python-3.7.17
ln -s /usr/local/python-3.7.17/bin/python3 /usr/local/bin/python3
python3 --version       # Python 3.7.17
```

OpenSSL and SQLite are statically linked into the extension modules, so
there is no runtime dependency on either. **There is no runtime dependency
on the threads library either**: `libgthreads.a` is static and is linked
into the interpreter.

The release tarball was verified that way, by installing it on a second
5.0.7 machine that has no threads library, no GCC 3.4.6 and no OpenSSL 3 of
its own: 11 of 11 threading checks, 284 of 285 modules, three concurrent
HTTPS fetches across three threads, and `pip` twelve runs out of twelve.

### HTTPS needs a CA bundle

OpenServer has no system CA bundle, so `urllib.request.urlopen("https://...")`
fails with `CERTIFICATE_VERIFY_FAILED` until one is in place. The build
looks for it at `/usr/local/ssl/cert.pem`. Either point that at curl's copy:

```sh
mkdir -p /usr/local/ssl
ln -s /usr/local/etc/ssl/cert.pem /usr/local/ssl/cert.pem
```

or fetch Mozilla's bundle from https://curl.se/ca/cacert.pem and put it
there. After that, `urllib.request.urlopen("https://www.python.org/")`
returns 200, and so do three of them at once from three threads.

### Non-ASCII output

SCO's locale is unconfigured, and `nl_langinfo(CODESET)` returns an empty
string, which would stop CPython starting. The patch falls back to `ascii`,
so `print("café")` raises `UnicodeEncodeError` by default. For non-ASCII
output set:

```sh
PYTHONIOENCODING=utf-8 python3
```

## The one rule for threaded code

**Set a timeout on any socket you use from a thread.**

```python
c = socket.create_connection(addr, timeout=15.0)   # right
c = socket.create_connection(addr)                 # hangs
```

A socket with a timeout is driven through `select()`, which the threads
library handles. A socket left blocking goes straight into `libsocket`,
which takes the whole process into the kernel where no other thread can
run, and `connect()` is the call that does not come back. Measured over
three runs of each combination: with a timeout on the connecting socket it
works every time, without one it hangs every time. A blocking `accept()` is
fine; it is the connect that has to be timed.

Everything else behaves. `threading.Lock`, `Event`, `Condition`, `Queue`,
`Timer`, `concurrent.futures`, a thread blocking on `recv` while another
computes, and `time.sleep` in several threads at once all work without
special handling.

One thing that does **not** work is `threading.stack_size()`. It is
accepted and reads back, and has no effect. The threads library gives a
thread 12 KiB by default, which is about twenty five frames of the
evaluation loop, so this build compiles in a 1 MiB thread stack instead
(`THREAD_STACK_SIZE` in `pyconfig.h`). If you build your own, do the same:
without it, anything that recurses in a thread corrupts the thread below it
and the failure surfaces somewhere unrelated.

## What is included

`t-threads.py` in this repo is the threading check, 11 of 11. Of the 285
top level standard library modules this build ships, **284 import**: the
only one that does not is `ctypes`. `tkinter` is not built at all, so it is
not in that count.

Importing is not the same as working, so the table below says which is
which. Everything in the Threads row is exercised by `t-threads.py` or the
smoke tests; everything else is reported as importing, with the ones known
*not* to work listed in the next section.

| Category | Modules and features |
|---|---|
| Threads | `_thread`, `threading`, `queue`, `concurrent.futures`, `asyncio` (running loop), `socketserver`, `selectors` |
| New in 3.7 | `dataclasses`, `contextvars`, `importlib.resources`, `breakpoint()`, `time.*_ns()` |
| Core | `os`, `sys`, `json`, `re`, `math`, `time`, `struct`, `datetime`, `collections`, `itertools`, `functools`, `argparse`, `unittest`, `logging`, `random`, `decimal` (`_decimal`, the C one), `enum`, `pathlib`, `typing` |
| I/O | `io`, `pickle`, `csv`, `tempfile`, `shutil`, `mmap`, `fcntl`, `termios`, `readline` |
| Network | `socket`, `select`, `urllib`, `urllib.request`, `http.client`, `email`, `ssl` (OpenSSL 1.0.2q, verified end to end) |
| Crypto | `hashlib` and `_hashlib`, `hmac`, `secrets` |
| Compression | `zlib`, `gzip`, `bz2`, `lzma` (`_lzma`, so `.tar.xz`), `tarfile`, `zipfile` |
| Database | `sqlite3`, SQLite 3.39.4 statically linked |
| Process | `subprocess`, `os.popen`, `platform`, `pty` |
| Packaging | `pip` 23.0.1 and `setuptools` 47.1.0, bundled by `ensurepip`; `venv` imports |
| Other | `uuid`, `curses` and `_curses_panel`, `pyexpat`, `xml.etree.ElementTree`, `unicodedata`, `crypt`, `nis` |

## What is not included

- **`ctypes`** and `_ctypes`: no libffi on OpenServer. This is the one
  absence likely to matter, since some pure-Python packages reach for it.
- **`multiprocessing` imports but cannot be used.** Creating a `Process`,
  `Pool` or `Queue` raises `ImportError: This platform lacks a functioning
  sem_open implementation`, which is CPython's own check and nothing to do
  with the threads library. Use `threading` and `concurrent.futures`, which
  do work, or `subprocess` for separate processes.
- `spwd`: SCO's `struct spwd` has no `sp_warn`, `sp_inact`, `sp_expire` or
  `sp_flag`.
- `_tkinter`, `_uuid`, `ossaudiodev`, `_posixshmem`: no libraries for them
  on the box. `uuid` itself works; it is only the C accelerator that is out.

Two further notes on behaviour rather than absence:

- **`poll()` is compiled out** (`HAVE_POLL` undefined). The threads library
  leaves libc's `poll` unable to wait, which is reproducible in C and not
  CPython's doing, so everything that waits on descriptors goes through
  `select()` instead. `select.poll` therefore does not exist; `select.select`
  does and is correct.
- **`os.urandom` is not cryptographically strong.** OpenServer has no
  `/dev/urandom`, and the patch falls back to a time and pid seeded
  generator. `secrets` and `random` work and should not be trusted for
  anything that matters. Use the `ssl` module's RNG, or PRNGD, if you need
  real entropy.

## Quick test

```python
$ PYTHONIOENCODING=utf-8 python3
Python 3.7.17 (default, Dec  5 2026) [GCC 3.4.6] on sco_sv3
>>> import threading, queue, time
>>> q = queue.Queue()
>>> def worker(n):
...     time.sleep(0.1 * n)
...     q.put(n * n)
...
>>> ts = [threading.Thread(target=worker, args=(i,)) for i in range(5)]
>>> [t.start() for t in ts] and None
>>> [t.join() for t in ts] and None
>>> sorted(q.queue)
[0, 1, 4, 9, 16]

>>> from dataclasses import dataclass
>>> @dataclass
... class Host:
...     name: str
...     cpus: int = 1
...
>>> Host("openserver", 2)
Host(name='openserver', cpus=2)

>>> import urllib.request
>>> urllib.request.urlopen("https://www.python.org/", timeout=20).status
200

>>> import concurrent.futures as cf
>>> with cf.ThreadPoolExecutor(max_workers=4) as ex:
...     list(ex.map(lambda x: x * 2, range(6)))
[0, 2, 4, 6, 8, 10]
```

## Building from source

This is a **native build**. Run it on the SCO box, not on a cross host.

### Requirements

- **GCC 3.4.6 or later** on the box. The stock 2.95.3 is C89 only.
  `build.sh` refuses it.
- **[FSU pthreads 3.14](https://github.com/tachytelic/FSU-Pthreads-3.14-for-SCO-OpenServer-5)** installed at
  `/usr/local/fsu-pthreads-3.14/{include,lib}`, built with `-DDEF_RR`.
  `build.sh` refuses to continue without it, because a 3.7 interpreter
  without threads cannot be built at all.
- `/usr/gnu/bin/{gmake,gtar}` and `/usr/bin/patch`.
- *Optional but wanted:* a **thread-safe** static OpenSSL 1.0.2 at
  `/usr/local/openssl-1.0.2q-threads`. `_ssl` and `_hashlib` need
  `OPENSSL_THREADS`, so an OpenSSL configured without threads is no use
  here however new it is. Note that SCO's own `sco5-gcc` target leaves
  `thread_cflag` unknown, so `-D_REENTRANT` has to be passed to `Configure`
  by hand.
- *Optional:* static `liblzma` (for `_lzma`) and `libsqlite3` (for
  `sqlite3`). Each is skipped with a note if absent.
- *Optional:* bash 5.2, used for `configure` if present. SCO's `/bin/sh` is
  the original Bourne shell and roughly twenty times slower on autoconf.

### Build

```sh
cd python37-sco
./build.sh
```

It fetches `Python-3.7.17.tgz` if absent, applies
`patches/python-3.7.17-sco.patch`, configures, makes the post-configure
edits described below, builds, installs to `./py_install/`, strips the
binary and the extension modules, and symlinks the CA bundle if curl's copy
is present. Allow around 40 minutes.

### What the patch does

`patches/python-3.7.17-sco.patch`, seven hunks over six files:

1. **`Include/longobject.h`** adds the `SIZEOF_PID_T == SIZEOF_SHORT` case.
   SCO's `pid_t` is a `short`, which CPython does not anticipate.
2. **`Modules/_localemodule.c`** falls back to `ascii` when
   `nl_langinfo(CODESET)` returns empty.
3. **`Python/pylifecycle.c`** does the same in `get_locale_encoding()`.
4. **`Modules/socketmodule.c`** drops the platform guard around the
   `INET_ADDRSTRLEN` fallback.
5. **`Python/bootstrap_hash.c`**, two hunks, falls back to a weak time and
   pid generator where `/dev/urandom` would be read, and clears the
   `FileNotFoundError` that `_Py_open` leaves behind.
6. **`Modules/_decimal/libmpdec/mpdecimal.h`** stops trusting `SIZE_MAX`.
   See below.

### What the build script does after configure

Five edits, each of which is a platform fact rather than a preference:

1. **Undefine `HAVE_KQUEUE`.** SCO has a `<sys/event.h>` from some package
   but not the API behind it, and `selectmodule.c` does not compile with it
   defined.
2. **Undefine `HAVE_POLL`**, so that socket timeouts and `selectors.py` use
   `select()`. See "What is not included" above.
3. **Undefine `HAVE_WCSFTIME`.** See "Three platform bugs found while doing
   this" below.
4. **Rewrite `-std=c99` to `-std=gnu99`.** Strict C99 hides POSIX
   declarations, `struct sigaction` among them, in SCO's headers.
5. **Declare the POSIX clocks and set `THREAD_STACK_SIZE` to 1 MiB** in
   `pyconfig.h`. The clocks come from the threads library, whose
   declarations live in headers the interpreter's timing code does not
   include.

`configure` is also run with `unistd_defines_pthreads=no` exported. That
works around a bug in CPython 3.7's own `configure`: the branch it takes
when pthreads are the platform default never runs the test that sets this,
so `_POSIX_THREADS` is never defined and `Include/pythread.h` stops the
build with "Require native threads". `--without-c-locale-coercion` is also
needed, because PEP 538 calls `setenv`, which SCO's libc has not got.

### Three platform bugs found while doing this

Recorded here because they affect anything else built on this box:

- **`SIZE_MAX` in SCO's `<stdint.h>` is wrong.** It is defined as
  `INT32_MAX`, that is `0x7fffffff`, where the real maximum of a 32-bit
  `size_t` is `0xffffffff`. It is not compiler dependent. `_decimal`
  compares `SIZE_MAX` against its own arithmetic and refuses to build, and
  any code that sizes an allocation from `SIZE_MAX` gets half the answer.
- **SCO's `wcsftime` returns 0 for almost every format string.**
  `configure` finds it in libc and defines `HAVE_WCSFTIME`, after which
  `time_strftime()` calls `wcsftime` rather than `strftime`, and CPython
  turns a 0 return into an empty string with no error. So `time.strftime`
  and `datetime.strftime` silently produce nothing: `"%Y"` gives `"2026"`
  but `"%Y-%m-%d"`, `"%H:%M"` and even `"%%"` all give `""`. libc's
  `strftime` is correct for the same formats against the same `struct tm`,
  measured in C over 22 formats and four `tm` variants, so this is
  `wcsftime` alone. CPython already undefines `HAVE_WCSFTIME` for Windows
  in `Modules/timemodule.c` over a narrower fault of the same kind.
  Anything on this platform that reaches for `wcsftime` gets an empty
  string rather than an error.
- **`times()` runs slow under virtualisation.** On an ESXi guest it
  advances at 0.73 of real time, because it counts clock interrupts and a
  guest loses them. Anything deriving a monotonic clock from `times()` will
  report every interval about 27% short. The threads library's
  `CLOCK_MONOTONIC` was rewritten over `gettimeofday` for this reason.

## Repository layout

```
patches/
  python-3.7.17-sco.patch    7 hunks over 6 files

build.sh                     Native build script, run on the SCO box
t-threads.py                 The threading check, 11 tests
LICENSE                      MIT
README.md                    This file
```

The prebuilt tarball is not committed. It is on the
**[Releases](../../releases)** page.

## License

Python is copyright the Python Software Foundation and distributed under the
[PSF License](https://docs.python.org/3.7/license.html). The prebuilt binary
is unmodified upstream Python 3.7.17 with the patches in this repository
applied.

The patches and build script here are released under the MIT license. See
[LICENSE](LICENSE).

## See also

- [FSU pthreads 3.14 for OpenServer 5.0.7](https://github.com/tachytelic/FSU-Pthreads-3.14-for-SCO-OpenServer-5)
  gives this build its threads, and is where the threading limits are
  documented.
- [Python 3.6.15 for SCO](https://github.com/tachytelic/Python-3.6.15-for-SCO-OpenServer-5)
  is the unthreaded predecessor, and still the right choice on a box with
  no threads library installed.
- [curl 7.88.1 for SCO](https://github.com/tachytelic/curl-7.88.1-for-SCO-OpenServer-5)
  provides the CA bundle this build wants for HTTPS.
- [More SCO OpenServer 5 binaries](https://scoexpert.com/guides/sco-openserver-5-binaries/)
  including bash, rsync, tar and xz, with notes on running these systems
  day to day.
