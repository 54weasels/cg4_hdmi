#!/usr/bin/env python3
"""Talk to the Sun 3/60 root console over a USB serial adapter (9600 7E1 by default).

  sunterm.py read  [--quiet S] [--max S]          show whatever arrives
  sunterm.py send  TEXT [--quiet S] [--max S] [--until REGEX]
  sunterm.py ctrl  LETTER                         send ^LETTER
  sunterm.py upload LOCAL REMOTE                  cat > REMOTE, one echoed line at a time
  sunterm.py fetch REMOTE LOCAL                   uuencode in checked chunks, verified with sum

The port is opened without hanging up on close (HUPCL cleared) so the login survives.
Every line is sent only after the previous line's echo came back, so the Sun's input
queue can never overflow.
"""
import argparse, os, re, select, sys, termios, time

PORT = "/dev/cu.usbserial-A90879B7"     # override with --port


def open_port(port, bits, parity):
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    a = termios.tcgetattr(fd)
    iflag, oflag, cflag, lflag = 0, 0, termios.CREAD | termios.CLOCAL, 0
    cflag |= termios.CS7 if bits == 7 else termios.CS8
    if parity in "eo":
        cflag |= termios.PARENB
        if parity == "o":
            cflag |= termios.PARODD
    a[0], a[1], a[2], a[3] = iflag, oflag, cflag, lflag      # raw; no HUPCL, no flow control
    a[4] = a[5] = termios.B9600
    a[6][termios.VMIN] = 0
    a[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, a)
    return fd


def show(data):
    out = []
    for b in data:
        b &= 0x7F
        if b in (10, 9) or 32 <= b < 127:
            out.append(chr(b))
        elif b == 13:
            continue
        else:
            out.append("^" + chr(b + 64) if b < 32 else "^?")
    sys.stdout.write("".join(out))
    sys.stdout.flush()


def read_until(fd, quiet, mx, until=None, echo=True):
    """Read until `quiet` s of silence (after `until` matched, if given) or `mx` s in all."""
    buf = bytearray()
    t0 = last = time.time()
    matched = until is None
    while True:
        now = time.time()
        if now - t0 > mx:
            break
        if matched and now - last > quiet:
            break
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            d = os.read(fd, 4096)
            if d:
                buf += d
                last = time.time()
                if echo:
                    show(d)
                if not matched and re.search(until, bytes(b & 0x7F for b in buf).decode("ascii", "replace")):
                    matched = True
    return bytes(buf)


def send(fd, data):
    for i in range(0, len(data), 16):
        os.write(fd, data[i:i + 16])
        termios.tcdrain(fd)


def upload(fd, local, remote):
    lines = open(local, "rb").read().split(b"\n")
    if lines and lines[-1] == b"":
        lines.pop()
    for ln in lines:
        if len(ln) > 200 or any(b < 32 and b != 9 or b > 126 for b in ln):
            sys.exit("refusing: line too long or not plain ASCII: %r" % ln[:60])
    read_until(fd, 0.3, 2, echo=False)                     # drain
    send(fd, b"cat > " + remote.encode() + b"\r")
    read_until(fd, 0.5, 5)
    t0 = time.time()
    for n, ln in enumerate(lines, 1):
        send(fd, ln + b"\r")
        got = bytearray()
        t = time.time()
        while b"\n" not in got:                             # echo of the line end
            if time.time() - t > 15:
                send(fd, b"\x04")
                sys.exit("\nno echo for line %d, stopped (sent ^D)" % n)
            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
                got += os.read(fd, 4096)
        time.sleep(0.02)
        if n % 20 == 0:
            sys.stderr.write("  %d/%d lines, %.0f s\n" % (n, len(lines), time.time() - t0))
    send(fd, b"\x04")
    read_until(fd, 0.8, 5, echo=False)
    sys.stderr.write("  sent %d lines in %.0f s\n" % (len(lines), time.time() - t0))


PROMPT = r"\n[^\n]*# ?$"


def run(fd, command, mx=120):
    """Send a shell command, return its output lines (echo and prompt removed)."""
    read_until(fd, 0.2, 1, echo=False)
    send(fd, command.encode() + b"\r")
    raw = read_until(fd, 0.6, mx, PROMPT, echo=False)
    text = bytes(b & 0x7F for b in raw).decode("ascii", "replace").replace("\r", "")
    lines = text.split("\n")
    return lines[1:-1]


def bsd_sum(data):
    s = 0
    for b in data:
        s = ((s >> 1) | ((s & 1) << 15)) + b & 0xFFFF
    return "%05d %5d" % (s, (len(data) + 1023) // 1024)


def uu_len(line):
    """characters a uuencoded line needs for the byte count in its first character"""
    return 1 + (((ord(line[0]) - 32) & 0x3F) + 2) // 3 * 4


def uu_decode(line):
    """decode one line; SunOS fills the padding of the last group with leftovers, so ignore it"""
    n = (ord(line[0]) - 32) & 0x3F
    out = bytearray()
    for i in range(1, uu_len(line), 4):
        v = 0
        for c in line[i:i + 4]:
            v = v << 6 | ((ord(c) - 32) & 0x3F)
        out += v.to_bytes(3, "big")
    return bytes(out[:n])


def uu_ok(line):
    if not line or any(not 32 <= ord(c) <= 96 for c in line):
        return False
    return uu_len(line) <= len(line) <= uu_len(line) + 2


def fetch(fd, remote, local, chunk=30):
    """Copy a file from the Sun: uuencode in chunks of lines, each line validated."""
    total = int(run(fd, "uuencode %s x | wc -l" % remote)[-1].split()[0])
    want = run(fd, "sum %s" % remote)[-1].split()
    got = []
    t0 = time.time()
    a = 1
    while a <= total:
        b = min(a + chunk - 1, total)
        for attempt in range(5):
            lines = run(fd, "uuencode %s x | sed -n '%d,%dp'" % (remote, a, b))
            body = [l for l in lines if not l.startswith(("begin ", "end"))]
            heads = len(lines) - len(body)
            if len(lines) == b - a + 1 and all(uu_ok(l) for l in body):
                break
            sys.stderr.write("  lines %d-%d damaged, again\n" % (a, b))
        else:
            sys.exit("could not get lines %d-%d" % (a, b))
        got += lines
        sys.stderr.write("  %d/%d lines, %.0f s\n" % (b, total, time.time() - t0))
        a = b + 1
    open(local + ".uu", "w").write("\n".join(got) + "\n")
    body = [l for l in got if not l.startswith(("begin ", "end"))]
    # SunOS uuencode pads lines past the encoded length; cut to what the count needs
    data = b"".join(uu_decode(l) for l in body)
    open(local, "wb").write(data)
    mine = bsd_sum(data).split()
    print("%s: %d bytes, sum %s, Sun says %s -> %s" % (local, len(data), " ".join(mine), " ".join(want),
          "OK" if [int(x) for x in mine] == [int(x) for x in want[:2]] else "MISMATCH"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd")
    ap.add_argument("args", nargs="*")
    ap.add_argument("--quiet", type=float, default=1.5)
    ap.add_argument("--max", type=float, default=20)
    ap.add_argument("--until")
    ap.add_argument("--bits", type=int, default=7)
    ap.add_argument("--parity", default="e")
    ap.add_argument("--port", default=PORT)
    o = ap.parse_args()
    fd = open_port(o.port, o.bits, o.parity)
    try:
        if o.cmd == "read":
            read_until(fd, o.quiet, o.max, o.until)
        elif o.cmd == "send":
            send(fd, " ".join(o.args).encode() + b"\r")
            read_until(fd, o.quiet, o.max, o.until)
        elif o.cmd == "ctrl":
            send(fd, bytes([ord(o.args[0].upper()) - 64]))
            read_until(fd, o.quiet, o.max, o.until)
        elif o.cmd == "upload":
            upload(fd, o.args[0], o.args[1])
        elif o.cmd == "fetch":
            fetch(fd, o.args[0], o.args[1])
        else:
            sys.exit("unknown command")
    finally:
        os.close(fd)
    print()


if __name__ == "__main__":
    main()
