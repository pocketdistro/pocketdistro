# A viewer that asks the display for other sizes, as noVNC does (SetDesktopSize): size.py PORT SECONDS WxH...
import socket, struct, sys, threading, time
s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 10)
def get(n):
    b = b""
    while len(b) < n:
        c = s.recv(n - len(b))
        if not c: raise SystemExit("closed")
        b += c
    return b
get(12); s.sendall(b"RFB 003.008\n"); k = get(get(1)[0]); s.sendall(b"\x01"); get(4); s.sendall(b"\x01")
w, h = struct.unpack(">HH", get(4)); get(16); get(struct.unpack(">I", get(4))[0]); print("display", w, h, flush=True)
s.sendall(struct.pack(">BBHiii", 2, 0, 3, 0, -308, -223)); s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))
def drain():
    while True:
        try:
            if not s.recv(1 << 20): break
        except OSError: break
threading.Thread(target=drain, daemon=True).start(); time.sleep(0.5)
for a in sys.argv[3:]:
    w, h = map(int, a.split("x"))
    s.sendall(struct.pack(">BBHHBB", 251, 0, w, h, 1, 0) + struct.pack(">IHHHHI", 0, 0, 0, w, h, 0))
    s.sendall(struct.pack(">BBHHHH", 3, 1, 0, 0, w, h)); time.sleep(float(sys.argv[2]))
