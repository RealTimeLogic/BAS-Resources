"""Check Modbus TCP against an independent loopback peer using disposable keys.

Use Python 3.10+ with cryptography and a Mako build supporting TLS 1.2,
TLS 1.3, P-256 client authentication and certificate date checks. Build
mako.zip with BAS_MINIFY_LUA=no from this checkout, then run
python tools/test-modbus/run.py mako build/mako.zip

Add --manual ../BAS/doc/en/lua/Modbus.html to run the published examples
with softTPM, a separate enrollment process and a fresh peer trust store.

The peer requires the exact client certificate, checks Modbus frames, and
waits for closure without a request when server verification should fail.
Both the peer checks and all Lua completion markers must pass.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from ipaddress import ip_address
from html import unescape
import json
import os
from pathlib import Path
import re
import shutil
import socket
import ssl
import subprocess
import tempfile
import zipfile

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID


HERE = Path(__file__).resolve().parent
HOST = "127.0.0.1"
CASES = [
    dict(mode="plain"),
    dict(mode="plain", supplied=True),
    dict(mode="sync"),
    dict(mode="async"),
    dict(mode="owner"),
    dict(mode="sync", supplied=True),
    dict(mode="write"),
    dict(mode="badEcho", replyError="invalidresponse"),
    dict(mode="exception", replyError=1),
    dict(mode="badException", replyError="invalidresponse"),
    dict(mode="badUnit", replyError="invalidresponse"),
    dict(mode="badFunction", replyError="invalidresponse"),
    dict(mode="badCount", replyError="invalidresponse"),
    dict(mode="wrong", error="cert"),
    dict(mode="wrong", supplied=True, error="cert"),
    dict(mode="expired", error="certcn"),
    dict(mode="untrusted", error="cn"),
    dict(mode="missing", error="handshake"),
    dict(mode="sync"),  # A new connection still works after rejection.
]


def credentials(root):
    """Issue disposable identities. The CA signing key never leaves memory."""
    now = datetime.now(timezone.utc)
    day = timedelta(days=1)
    ca_key = ec.generate_private_key(ec.SECP256R1())
    issuer = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Modbus test CA")])
    for name in ("ca", "client", "server", "wrong", "expired"):
        ca = name == "ca"
        key = ca_key if ca else ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
        builder = (x509.CertificateBuilder().serial_number(x509.random_serial_number())
                   .issuer_name(issuer).subject_name(issuer if ca else subject)
                   .public_key(key.public_key()).not_valid_before(now - 3*day)
                   .not_valid_after(now - day if name == "expired" else now + day)
                   .add_extension(x509.BasicConstraints(ca, None), critical=True))
        if not ca:
            usage = ExtendedKeyUsageOID.CLIENT_AUTH
            if name != "client":
                usage = ExtendedKeyUsageOID.SERVER_AUTH
                ip = "127.0.0.2" if name == "wrong" else HOST
                san = x509.SubjectAlternativeName([x509.IPAddress(ip_address(ip))])
                builder = builder.add_extension(san, critical=False)
            builder = builder.add_extension(x509.ExtendedKeyUsage([usage]), critical=False)
            (root / (name+".key")).write_bytes(key.private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.TraditionalOpenSSL,
                serialization.NoEncryption()))
        cert = builder.sign(ca_key, hashes.SHA256())
        (root / (name+".pem")).write_bytes(cert.public_bytes(serialization.Encoding.PEM))


def exchange(peer, mode):
    """Independently check the complete request and split the response header."""
    request = b""
    while len(request) < 12:
        data = peer.recv(12-len(request))
        assert data, "closed during request"
        request += data
    if mode in ("write", "badEcho"):
        assert request == bytes.fromhex("0000 0000 0006 07 06 000a 1234"), request.hex()
    else:
        assert request == bytes.fromhex("0000 0000 0006 07 03 000a 0001"), request.hex()
    reply = {
        "write": "0006 07 06 000a 1234",
        "badEcho": "0006 07 06 000b 1234",
        "exception": "0003 07 83 01",
        "badException": "0004 07 83 01 00",
        "badUnit": "0005 08 03 02 1234",
        "badFunction": "0005 07 04 02 1234",
        "badCount": "0005 07 03 01 1234",
    }.get(mode, "0005 07 03 02 1234")
    peer.sendall(bytes.fromhex("0000 0000"))
    peer.sendall(bytes.fromhex(reply))
    assert peer.recv(1) == b"", "unexpected additional request"


def serve(root, listener):
    client = ssl.PEM_cert_to_DER_cert((root/"client.pem").read_text())
    for case in CASES:
        mode = case["mode"]
        raw, _ = listener.accept()
        with raw:
            raw.settimeout(6)
            if mode == "plain":
                exchange(raw, mode)
                continue
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            version = ssl.TLSVersion.TLSv1_3 if mode == "async" else ssl.TLSVersion.TLSv1_2
            ctx.minimum_version = ctx.maximum_version = version
            ctx.verify_mode = ssl.CERT_REQUIRED
            ctx.load_verify_locations(root/"ca.pem")
            name = mode if mode in ("wrong", "expired") else "server"
            ctx.load_cert_chain(root/(name+".pem"), root/(name+".key"))
            try:
                peer = ctx.wrap_socket(raw, server_side=True)
            except ssl.SSLError as exc:
                if mode != "missing" or exc.reason != "PEER_DID_NOT_RETURN_A_CERTIFICATE":
                    raise
                continue
            with peer:
                assert mode != "missing" and peer.getpeercert(binary_form=True) == client
                print(mode, peer.version(), peer.cipher()[0])
                if "error" in case:
                    assert peer.recv(1) == b"", "data sent to rejected server"
                else:
                    exchange(peer, mode)


def manual_examples(path, root, exe, env, listener, pool):
    """Run the manual's enrollment once, then reconnect after process restarts."""
    html = path.read_text(encoding="utf-8")
    port = listener.getsockname()[1]

    def example(name):
        snippets = re.findall(r'<pre [^>]*id="'+name+r'"[^>]*>(.*?)</pre>', html, re.S)
        assert len(snippets) == 1, name
        return unescape(snippets[0])

    def launch(lua):
        (root/"client.lua").write_text(lua, encoding="utf-8", newline="\n")
        run = subprocess.run([exe, "-l::app"], cwd=root, env=env, timeout=15,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        assert run.returncode == 0, run.stdout
        return run.stdout

    output = launch(example("tls-tpm-request")+'\ntrace("ENROLLED")\n')
    assert "ENROLLED" in output, output
    pem = (root/"modbus-client.pem").read_bytes()
    assert pem.count(b"-----BEGIN") == 1 and b"PRIVATE KEY" not in pem
    cert = x509.load_pem_x509_certificate(pem)
    assert cert.subject == cert.issuer
    cert.public_key().verify(cert.signature, cert.tbs_certificate_bytes, ec.ECDSA(cert.signature_hash_algorithm))
    extensions = cert.extensions
    assert not extensions.get_extension_for_class(x509.BasicConstraints).value.ca
    assert list(extensions.get_extension_for_class(x509.ExtendedKeyUsage).value) == [ExtendedKeyUsageOID.CLIENT_AUTH]
    ku = extensions.get_extension_for_class(x509.KeyUsage).value
    assert ku.digital_signature and not ku.key_cert_sign and not ku.crl_sign
    assert extensions.get_extension_for_class(x509.SubjectAlternativeName).value.get_values_for_type(
        x509.DNSName) == ["client07.example.com"]

    def peer(version, trust, identity):
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ctx.maximum_version = version
        ctx.verify_mode = ssl.CERT_REQUIRED
        ctx.load_verify_locations(root/trust)
        ctx.load_cert_chain(root/"server.pem", root/"server.key")
        raw, _ = listener.accept()
        with raw:
            raw.settimeout(6)
            try:
                channel = ctx.wrap_socket(raw, server_side=True)
            except ssl.SSLCertVerificationError as exc:
                if identity is not None or exc.verify_code != 18:  # Untrusted self-signed leaf
                    raise
                return
            with channel:
                assert identity is not None, "unregistered client accepted"
                assert channel.getpeercert(binary_form=True) == ssl.PEM_cert_to_DER_cert(
                    (root/identity).read_text())
                exchange(channel, "sync")

    # Change only the endpoint and turn the example's trace into a test marker.
    for name, version, trust, identity in (
        ("tls-example", ssl.TLSVersion.TLSv1_2, "ca.pem", "client.pem"),
        ("tls-tpm-connect", ssl.TLSVersion.TLSv1_2, "ca.pem", None),
        ("tls-tpm-connect", ssl.TLSVersion.TLSv1_2, "modbus-client.pem", "modbus-client.pem"),
        ("tls-tpm-connect", ssl.TLSVersion.TLSv1_3, "modbus-client.pem", "modbus-client.pem"),
    ):
        lua = example(name).replace('"plc.example.com", {', f'"{HOST}", {{port={port},')
        assert f"port={port}" in lua
        task = pool.submit(peer, version, trust, identity)
        output = launch('local function trace(v) print("MANUAL_RESULT="..tostring(v)) end\n'+lua)
        task.result()
        expected = "4660" if identity else "Connect failed"
        assert "MANUAL_RESULT="+expected in output, output
        assert (root/"modbus-client.pem").read_bytes() == pem
        print("MODBUS_MANUAL_PASS", name, version.name, expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mako")
    parser.add_argument("resources", type=Path)
    parser.add_argument("--manual", type=Path, help="Run examples from the BAS Modbus.html reference")
    args = parser.parse_args()
    if not __debug__:
        parser.error("Assertions require Python without -O")
    with zipfile.ZipFile(args.resources) as archive:
        module = ".lua/modbus/client.lua"
        assert archive.read(module) == (HERE.parents[1]/"src/core"/module).read_bytes(), \
            "Rebuild mako.zip with BAS_MINIFY_LUA=no to test the current source"
    with tempfile.TemporaryDirectory() as tmp, socket.socket() as listener:
        root = Path(tmp)
        exe = shutil.copy2(shutil.which(args.mako) or args.mako, root/"mako.exe")
        shutil.copy2(args.resources, root/"mako.zip")
        shutil.copy2(HERE/"client.lua", root)
        (root/"app").mkdir()
        (root/"app/.preload").write_text("""
-- Complete startup so the socket dispatcher can process replies.
ba.thread.run(function()
   local ok,err=xpcall(function() ba.openio"home":dofile"client.lua" end,debug.traceback)
   if not ok then trace(err) end
   mako.exit(ok and 0 or 1)
end)
""", newline="\n")
        (root/"mako.conf").write_text('host="127.0.0.1"\nport=0\nsslport=0\n', newline="\n")
        credentials(root)
        listener.bind((HOST, 0))
        listener.listen()
        listener.settimeout(8)
        cases = [dict(c, port=listener.getsockname()[1]) for c in CASES]
        (root/"cases.lua").write_text("return ba.json.decode[=["+json.dumps(cases)+"]=]")
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("MAKO_ZIP", "LUA_PATH", "LUA_CPATH", "LUA_INIT"))}
        env.update(HOME=tmp, USERPROFILE=tmp, LOCALAPPDATA=tmp)
        with ThreadPoolExecutor(max_workers=1) as pool:
            peer = pool.submit(serve, root, listener)
            run = subprocess.run([exe, "-l::app"], cwd=root, env=env, timeout=30,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            print(run.stdout)
            if run.returncode and not peer.done():
                listener.close()
            peer.result()
            run.check_returncode()
            assert "MODBUS_TLS_PASS" in run.stdout and run.stdout.count("MODBUS_PASS") == len(cases)
            if args.manual:
                manual_examples(args.manual, root, exe, env, listener, pool)


if __name__ == "__main__":
    main()
