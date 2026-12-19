"""Exercise the shipping TLS delegate against a loopback-only fake device."""

import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import ssl
import subprocess
import threading


SOURCES = Path(__file__).resolve().parents[3] / "companion/Sources"


def build_probe(tmp_path):
    # Use the real client and a test configuration pointing only at loopback.
    # Production config validation continues to require an RFC1918 or .local host.
    for target in ("ProductContracts", "ProductPet"):
        subprocess.run([
            "swiftc", "-I", ".", "-emit-library", "-static", "-emit-module",
            "-module-name", target, *sorted((SOURCES / target).glob("*.swift")),
        ], cwd=tmp_path, check=True)
    probe = tmp_path / "TLSProbe.swift"
    probe.write_text("""
import Foundation
@main struct Probe {
    static func main() async throws {
        let args = CommandLine.arguments
        let config = Configuration(
            command: .verifyDevice, deviceURL: URL(string: args[1]),
            pairingCode: String(repeating: "1", count: 8), configURL: nil,
            pinRevision: 0, certificateSHA256: args.count == 3 ? args[2] : nil
        )
        do {
            print(try await LANBridge.verifyDevice(config))
        } catch LANBridgeError.certificateMismatch { exit(77) }
        catch LANBridgeError.rejected(let code) { print(code); exit(1) }
    }
}
""")
    executable = tmp_path / "probe"
    subprocess.run([
        "swiftc", "-I", ".", probe,
        SOURCES / "cardputer-companion/Configuration.swift",
        SOURCES / "cardputer-companion/LANBridge.swift",
        "libProductPet.a", "libProductContracts.a", "-o", executable,
    ], cwd=tmp_path, check=True)
    return executable


def test_device_identity_change_blocks_request_before_pin(tmp_path):
    executable = build_probe(tmp_path)
    requests = []
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)

    def replace_identity():
        key, cert = tmp_path / "key.pem", tmp_path / "cert.pem"
        subprocess.run([
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", key, "-out", cert, "-days", "1", "-subj", "/CN=Test",
        ], capture_output=True, check=True)
        context.load_cert_chain(cert, key)
        return hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()

    class Device(BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append((self.path, "X-Cardputer-Pairing" in self.headers))
            self.send_response(self.server.status)
            if self.server.status == 302:
                self.send_header("Location", "/other")
            self.end_headers()
            self.wfile.write(b'{"product":"Cardputer Codex Companion"}')

        def log_message(self, *args):
            pass

    digest = replace_identity()
    with HTTPServer(("127.0.0.1", 0), Device) as device:
        url = f"https://127.0.0.1:{device.server_port}"
        device.socket = context.wrap_socket(device.socket, server_side=True)
        device.status = 200
        worker = threading.Thread(target=device.serve_forever, daemon=True)
        worker.start()

        def run(expected_exit, *fingerprint):
            result = subprocess.run(
                [executable, url, *fingerprint], capture_output=True, text=True, timeout=20,
            )
            assert result.returncode == expected_exit
            return result.stdout.strip()

        try:
            assert run(0) == digest
            assert run(0, digest) == digest
            for status in (401, 302):
                device.status = status
                assert run(1, digest) == str(status)
            assert requests == [("/api/v1/status", True)] * 4
            replacement = replace_identity()
            device.status = 200
            run(77, digest)
            assert len(requests) == 4
            assert run(0) == replacement
        finally:
            device.shutdown()
            worker.join(timeout=2)
