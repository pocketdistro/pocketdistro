"""The end of a SOCK_SEQPACKET pair, as Linux has it (Darwin has no such type: core/proc.c seq_end)."""
import os, select, signal, socket, subprocess, sys, time
signal.signal(signal.SIGPIPE, signal.SIG_IGN)
bad = []
def check(name, ok): print(("ok   " if ok else "FAIL ") + name, flush=True); ok or bad.append(name)
def pair(): return socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
signal.alarm(40)
a, b = pair(); b.send(b"one"); b.send(b"two"); b.close()
check("messages kept apart, then the end, each time", [os.read(a.fileno(), 99) for _ in range(4)] == [b"one", b"two", b"", b""])
a, b = pair(); b.close(); check("recv", a.recv(9) == b"" and a.recv(9) == b"")
a, b = pair(); b.close(); check("recvmsg", a.recvmsg(9)[0] == b"" and a.recvmsg(9)[0] == b"")
a, b = pair(); b.close(); check("readv", os.readv(a.fileno(), [bytearray(9)]) == 0)
a, b = pair(); b.close(); check("poll says readable", bool(select.select([a], [], [], 2)[0]))
def fails(f):
    try: f()
    except BrokenPipeError: return True
    except OSError as e: print("  ", e)
    return False
a, b = pair(); b.close(); check("write: EPIPE", fails(lambda: os.write(a.fileno(), b"x")) and fails(lambda: a.send(b"x")))
a, b = pair(); a.setblocking(False)
try: a.recv(9); check("open and empty: EAGAIN", False)
except BlockingIOError: check("open and empty: EAGAIN", True)
a, b = pair()                                                      # as Rust's Command: the child's end closes at its execve
os.set_inheritable(b.fileno(), False)
t = time.time(); pid = os.fork()
if not pid: a.close(); time.sleep(0.3); os.execv("/bin/sleep", ["sleep", "2"])
b.close(); got = a.recv(8); dt = time.time() - t
check(f"closed by a child's execve ({dt:.2f} s)", got == b"" and 0.2 < dt < 1.8); os.waitpid(pid, 0)
print("seqpacket:", "FAILED " + ", ".join(bad) if bad else "all passed"); sys.exit(bool(bad))
