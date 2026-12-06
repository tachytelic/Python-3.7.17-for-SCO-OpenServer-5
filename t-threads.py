"""Does Python 3.7 threading actually work on OpenServer 5.0.7?

Run it with the interpreter under test:
    py_install/bin/python3 -u t-threads.py
"""
import socket
import sys
import threading
import queue
import time

print(sys.version.replace("\n", " "))
fails = []


def check(what, ok):
    print("  %-46s %s" % (what, "ok" if ok else "FAIL"))
    if not ok:
        fails.append(what)


# 1. The interpreter believes it has threads
try:
    import _thread
    check("_thread module imports", True)
except ImportError:
    check("_thread module imports", False)

# 2. Four threads, a shared counter under a lock
counter = 0
lock = threading.Lock()
N, PER = 4, 10000


def work():
    global counter
    for _ in range(PER):
        with lock:
            counter += 1


ts = [threading.Thread(target=work) for _ in range(N)]
t0 = time.monotonic()
for t in ts:
    t.start()
for t in ts:
    t.join()
elapsed = time.monotonic() - t0
check("%d threads x %d locked increments = %d" % (N, PER, N * PER),
      counter == N * PER)
print("     (%.1fs)" % elapsed)

# 3. A queue across two threads: condition variables
q = queue.Queue()
got = []


def prod():
    for i in range(200):
        q.put(i)
    q.put(None)


def cons():
    while True:
        v = q.get()
        if v is None:
            break
        got.append(v)


tp, tc = threading.Thread(target=prod), threading.Thread(target=cons)
tp.start()
tc.start()
tp.join()
tc.join()
check("queue.Queue moved 200 items between threads", got == list(range(200)))

# 4. A timed wait that must time out: pthread_cond_timedwait
ev = threading.Event()
t0 = time.monotonic()
r = ev.wait(1.0)
dt = time.monotonic() - t0
check("Event.wait(1.0) timed out", r is False)
check("and took 0.5s to 3s (got %.2fs)" % dt, 0.5 <= dt <= 3.0)

# 5. A timed wait that must be satisfied early
ev2 = threading.Event()
threading.Timer(0.3, ev2.set).start()
t0 = time.monotonic()
r = ev2.wait(10.0)
dt = time.monotonic() - t0
check("Event.wait woken by another thread", r is True)
check("and returned early (%.2fs, not 10s)" % dt, dt < 5.0)

# 6. time.monotonic must not go backwards
a = time.monotonic()
time.sleep(0.2)
b = time.monotonic()
check("time.monotonic advances (%.3f -> %.3f)" % (a, b), b > a)

# 7. Daemon thread plus main-thread sleep: the process must not wedge
done = []


def slow():
    time.sleep(0.5)
    done.append(1)


t = threading.Thread(target=slow)
t.start()
time.sleep(1.0)
check("main thread slept while a thread slept", done == [1])
t.join()

# 8. A thread blocked reading a socket must not stop the others.
#    This is the whole reason for preemptive threads over Pth: a blocking
#    read has to block one thread, not the process.
#
#    Note the timeout on the connecting socket. It is required, and it is
#    the one rule to know about sockets here: a socket with no timeout is
#    left blocking, so connect() goes straight into libsocket and stops
#    every thread, while a socket with a timeout is driven through
#    select(), which the threads library does handle. See README.md.
srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", 0))
srv.listen(1)
port = srv.getsockname()[1]
spun = [0]
reader_got = []


def reader():
    c = socket.create_connection(("127.0.0.1", port), timeout=15.0)
    reader_got.append(c.recv(16))   # blocks: nothing is sent for 1s
    c.close()


def spinner():
    end = time.monotonic() + 1.5
    while time.monotonic() < end:
        spun[0] += 1


tr = threading.Thread(target=reader)
tr.start()
conn, _ = srv.accept()
tsp = threading.Thread(target=spinner)
tsp.start()
time.sleep(1.0)
progressed = spun[0]
conn.sendall(b"woken")
tr.join(10.0)
tsp.join(10.0)
conn.close()
srv.close()
check("a spinning thread ran while another blocked on recv", progressed > 0)
check("the blocked thread then received its data", reader_got == [b"woken"])

print("FAILURES: %d" % len(fails))
for f in fails:
    print("  -", f)
sys.exit(1 if fails else 0)
