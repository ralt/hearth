#!/usr/bin/env python3
"""Exercise the saved executable, Git transport, HTTP, and live Swank editing."""
import json
import os
from pathlib import Path
import shlex
import signal
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / "build/hearth"


def command(*args, **kwargs):
    return subprocess.run([str(x) for x in args], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, **kwargs).stdout


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def send(sock, packet):
    body = packet.encode("utf-8")
    sock.sendall(f"{len(body):06x}".encode() + body)


def read_exact(sock, count):
    result = b""
    while len(result) < count:
        part = sock.recv(count - len(result))
        if not part: raise RuntimeError("Swank closed the connection")
        result += part
    return result


def reply(sock):
    for _ in range(100):
        packet = read_exact(sock, int(read_exact(sock, 6), 16)).decode()
        if packet.startswith("(:return"):
            assert ":ok" in packet.lower(), packet
            return packet
        if packet.startswith("(:debug "):
            raise RuntimeError(f"Swank entered the debugger: {packet}")
    raise RuntimeError("No Swank reply")


def main():
    with tempfile.TemporaryDirectory(prefix="hearth-smoke-") as temporary:
        directory = Path(temporary)
        assert command(BINARY, "--version").strip() == "0.1.0"
        plan = command(BINARY, "plan", ROOT / "examples/hearth.lisp", "--observed", ROOT / "examples/observed.sexp")
        assert ":UPGRADE-RELEASE" in plan and ":BUILD" in plan
        source, bare, clone = directory / "source", directory / "vm.git", directory / "clone"
        source.mkdir()
        command(BINARY, "init-repo", bare)
        command("git", "init", "-b", "main", source)
        (source / "hello.txt").write_text("hello from Hearth\n")
        command("git", "-C", source, "add", ".")
        command("git", "-C", source, "-c", "user.name=Hearth", "-c", "user.email=test@example.invalid",
                "commit", "-m", "An application finds its home")
        wrappers = {}
        for operation in ("receive", "upload"):
            wrapper = directory / f"{operation}.sh"
            original = f"git-{operation}-pack 'vm.git'"
            wrapper.write_text(f"#!/bin/sh\nSSH_ORIGINAL_COMMAND={shlex.quote(original)} exec {shlex.quote(str(BINARY))} git-shell {shlex.quote(str(bare))}\n")
            wrapper.chmod(0o700)
            wrappers[operation] = wrapper
        command("git", "-C", source, "push", f"--receive-pack={wrappers['receive']}", bare, "main")
        command("git", "clone", "--no-local", f"--upload-pack={wrappers['upload']}", bare, clone)
        assert (clone / "hello.txt").read_text() == "hello from Hearth\n"
        print("PASS: binary, plan, Git push and clone through the Lisp command dispatcher.", flush=True)
        http, swank = free_port(), free_port()
        with (directory / "server.log").open("w") as output:
            environment = dict(os.environ, HOME=str(directory))
            process = subprocess.Popen([str(BINARY), "serve", str(ROOT / "examples/hearth.lisp"),
                                        "--observed", str(ROOT / "examples/observed.sexp"),
                                        "--port", str(http), "--swank-port", str(swank)],
                                       cwd=directory, env=environment, stdout=output, stderr=output)
            try:
                for _ in range(100):
                    try:
                        if urllib.request.urlopen(f"http://127.0.0.1:{http}/health", timeout=1).read() == b"ok": break
                    except (OSError, urllib.error.URLError): time.sleep(.1)
                else: raise RuntimeError((directory / "server.log").read_text())
                assert b":HOST-MUTATION-ENABLED NIL" in urllib.request.urlopen(f"http://127.0.0.1:{http}/status").read()
                for path, method, code in (("/missing", "GET", 404), ("/plan", "POST", 405)):
                    try: urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{http}{path}", method=method))
                    except urllib.error.HTTPError as error: assert error.code == code
                    else: raise AssertionError(f"Expected HTTP {code}")
                listeners = Path("/proc/net/tcp").read_text().splitlines()[1:]
                for port in (http, swank):
                    matching = [line.split()[1] for line in listeners if line.split()[1].endswith(f":{port:04X}") and line.split()[3] == "0A"]
                    assert matching and all(value.startswith("0100007F:") for value in matching), matching
                with socket.create_connection(("127.0.0.1", swank), timeout=5) as connection:
                    send(connection, '(:emacs-rex (swank:connection-info) "CL-USER" t 1)')
                    assert ":lisp-implementation" in reply(connection)
                    form = '(progn (defun hearth::status-handler () "live-hearth") :updated)'
                    send(connection, f'(:emacs-rex (swank:eval-and-grab-output {json.dumps(form)}) "CL-USER" t 2)')
                    reply(connection)
                    assert urllib.request.urlopen(f"http://127.0.0.1:{http}/status").read() == b"live-hearth"
                print("PASS: HTTP errors, loopback-only listeners, real Swank handshake, live HTTP redefinition.", flush=True)
            finally:
                process.send_signal(signal.SIGINT)
                try: process.wait(timeout=10)
                except subprocess.TimeoutExpired: process.kill(); process.wait()


if __name__ == "__main__": main()
