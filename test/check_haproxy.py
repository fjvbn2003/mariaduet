"""Run the documented HAProxy example on loopback without a database.

One probe is slow at startup. Neither server may receive a connection
until its check succeeds. A byte from a backend identifies the destination.
"""
import contextlib
import socket
import socketserver
import subprocess
import tempfile
import threading
import time
from pathlib import Path


LOOPBACK = ("127.0.0.1", 0)


def example():
    docs = Path(__file__).resolve().parents[1] / "docs"
    examples = []
    for name in ("routing.md", "routing.ko.md"):
        guide = (docs / name).read_text(encoding="utf-8")
        examples.append(guide.split("## HAProxy\n", 1)[1].split("```text\n", 1)[1].split("```", 1)[0])
    if examples[0] != examples[1]:
        raise ValueError("the two HAProxy examples differ")
    return examples[0]


class Target(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.sendall(self.server.node)


class Probe(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(3)
        request = self.request.recv(1024)
        if not request:
            return
        if self.server.node == b"B":
            self.server.startup.wait(2.5)
        status = b"200 OK" if self.server.healthy.is_set() else b"503 Unavailable"
        # HAProxy may time out before the delayed probe answers.
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            self.request.sendall(b"HTTP/1.0 " + status + b"\r\nContent-Length: 0\r\n\r\n")


def listen(stack, handler, node, startup):
    server = stack.enter_context(socketserver.ThreadingTCPServer(LOOPBACK, handler))
    server.node, server.startup, server.healthy = node, startup, threading.Event()
    threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True).start()
    stack.callback(server.shutdown)
    return server


def destination(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1) as client:
            return client.recv(1)
    except ConnectionResetError:
        return b""  # connection rejected
    except ConnectionRefusedError:
        return None  # frontend has not started


def exercise(proxy, ports, probes, startup):
    # Require a live frontend and a positive control. An absent proxy must fail.
    for active, expected in ((b"", b""), (b"A", b"A"), (b"", b""), (b"B", b"B"), (b"AB", b"")):
        for probe in probes:
            if probe.node in active:
                probe.healthy.set()
            else:
                probe.healthy.clear()
        start = time.monotonic()
        stable = 0
        while time.monotonic() - start < 12:
            if proxy.poll() is not None:
                raise RuntimeError("HAProxy exited early")
            write, read = map(destination, ports)
            if not startup.is_set() and (write or read):
                raise RuntimeError("a client reached a backend before the first successful check")
            read_matches = bool(read and read in active) if active else read == b""
            if write == expected and read_matches:
                stable += 1
            else:
                stable = 0
            if stable >= 10 and time.monotonic() - start >= 5:
                print("healthy:", active.decode() or "none", "writer:", write.decode() or "none")
                break
            time.sleep(0.05)
        else:
            raise RuntimeError("unexpected destinations with %r healthy" % active)
        startup.set()


def main():
    config = example()
    with contextlib.ExitStack() as stack:
        directory = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        cfg = directory / "haproxy.cfg"
        cfg.write_text(config, encoding="utf-8")
        subprocess.run(["haproxy", "-c", "-f", cfg], check=True)
        startup = threading.Event()
        probes = []
        frontends = []
        for i, node in enumerate((b"A", b"B")):
            db = listen(stack, Target, node, startup)
            check = listen(stack, Probe, node, startup)
            probes.append(check)
            config = config.replace("192.0.2.1%d:3306" % (i + 1),
                                    "127.0.0.1:%d port %d" % (db.server_address[1], check.server_address[1]))
            listener = stack.enter_context(socket.socket())
            listener.bind(LOOPBACK)
            frontends.append(listener)
            config = config.replace("127.0.0.1:%d" % (3307 + i), "127.0.0.1:%d" % listener.getsockname()[1])
        cfg.write_text(config, encoding="utf-8")
        ports = [s.getsockname()[1] for s in frontends]
        for s in frontends:
            s.close()
        with subprocess.Popen(["haproxy", "-db", "-f", cfg]) as process:
            try:
                exercise(process, ports, probes, startup)
            finally:
                startup.set()
                process.terminate()


if __name__ == "__main__":
    main()
