"""A local stand-in for Hex, for tests/differential/hexcli (see run.py).

An HTTP proxy on 127.0.0.1: a compiler started with HTTPS_PROXY pointing
here sends its CONNECT for hex.pm (or any host) to it, and the proxy answers
the TLS itself, with a certificate for that host signed by a certificate
authority made for the run (trusted through SSL_CERT_FILE and
GLEAM_CACERTS_PATH). Nothing leaves the machine.

Each request is logged and answered by the scenario's `answer` function.
"""
import json
import os
import socket
import socketserver
import ssl
import subprocess
import threading

HOSTS = ["hex.pm", "repo.hex.pm", "github.com", "example.com"]


def make_certificates(directory):
    """A CA and one leaf certificate for HOSTS, with openssl."""
    def run(*args):
        subprocess.run(["openssl", *args], check=True, cwd=directory,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    run("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem",
        "-days", "2", "-subj", "/CN=hexcli test CA",
        "-addext", "basicConstraints=critical,CA:TRUE",
        "-addext", "keyUsage=critical,keyCertSign,cRLSign")
    run("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "leaf.key", "-out", "leaf.csr",
        "-subj", "/CN=hex.pm")
    with open(os.path.join(directory, "leaf.ext"), "w") as f:
        f.write("subjectAltName=" + ",".join("DNS:" + h for h in HOSTS) + "\n")
        f.write("basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\n")
        f.write("extendedKeyUsage=serverAuth\n")
    run("x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
        "-CAcreateserial", "-out", "leaf.pem", "-days", "2", "-extfile", "leaf.ext")
    return os.path.join(directory, "ca.pem")


class State:
    answer = None      # (method, host, path, headers, body) -> (status, headers, body)
    log = []
    lock = threading.Lock()


def read_request(stream):
    line = stream.readline()
    if not line:
        return None
    method, target, _ = line.decode("latin-1").rstrip("\r\n").split(" ", 2)
    headers = []
    while True:
        h = stream.readline().decode("latin-1").rstrip("\r\n")
        if not h:
            break
        name, value = h.split(":", 1)
        headers.append((name.strip().lower(), value.strip()))
    lookup = dict(headers)
    body = b""
    if "content-length" in lookup:
        body = stream.read(int(lookup["content-length"]))
    elif lookup.get("transfer-encoding", "").lower() == "chunked":
        while True:
            size = int(stream.readline().strip().split(b";")[0], 16)
            if size == 0:
                stream.readline()
                break
            body += stream.read(size)
            stream.readline()
    return method, target, headers, body


def respond(stream, status, headers, body):
    reason = {200: "OK", 201: "Created", 204: "No Content", 400: "Bad Request",
              401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
              422: "Unprocessable Entity", 429: "Too Many Requests",
              500: "Internal Server Error"}.get(status, "Unknown")
    out = f"HTTP/1.1 {status} {reason}\r\n"
    for k, v in headers:
        out += f"{k}: {v}\r\n"
    out += f"content-length: {len(body)}\r\n\r\n"
    stream.write(out.encode("latin-1") + body)
    stream.flush()


class Proxy(socketserver.StreamRequestHandler):
    def handle(self):
        first = read_request(self.rfile)
        if first is None:
            return
        method, target, _, _ = first
        if method != "CONNECT":
            respond(self.wfile, 400, [], b"only CONNECT")
            return
        host = target.rsplit(":", 1)[0]
        self.wfile.write(b"HTTP/1.1 200 Connection established\r\n\r\n")
        self.wfile.flush()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(self.server.leaf_pem, self.server.leaf_key)
        context.set_alpn_protocols(["http/1.1"])
        try:
            tls = context.wrap_socket(self.connection, server_side=True)
        except (ssl.SSLError, OSError):
            return
        stream = tls.makefile("rwb")
        while True:
            try:
                request = read_request(stream)
            except (ssl.SSLError, OSError, ValueError):
                return
            if request is None:
                return
            method, path, headers, body = request
            with State.lock:
                State.log.append({"host": host, "method": method, "path": path,
                                  "headers": headers, "body": body})
                status, out_headers, out_body = State.answer(method, host, path,
                                                             dict(headers), body)
            respond(stream, status, out_headers, out_body)
            if dict(headers).get("connection", "").lower() == "close":
                return


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


def start(directory):
    """Starts the proxy; returns (url, ca_pem)."""
    ca = make_certificates(directory)
    server = Server(("127.0.0.1", 0), Proxy)
    server.leaf_pem = os.path.join(directory, "leaf.pem")
    server.leaf_key = os.path.join(directory, "leaf.key")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{server.server_address[1]}", ca


def json_answer(status, value):
    return status, [("content-type", "application/json")], json.dumps(value).encode()
