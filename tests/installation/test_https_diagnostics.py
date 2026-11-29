"""Certificate checks and real loopback TLS/HTTP; no robot or trust changes."""
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import json
from pathlib import Path
import ssl
import tempfile
import threading
import unittest
from unittest import mock

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

ROOT = Path(__file__).resolve().parents[2]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools" / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


diag = load("https_diagnostics")
prepare = load("prepare_https_develop")


class HTTPSDiagnosticsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.header = prepare._generate()
        path = self.root / diag.HEADER
        path.parent.mkdir(parents=True)
        path.write_text(self.header)
        self.now = datetime.now(timezone.utc)

    def start_server(self, *, tls13_only=False, status=200):
        cert = self.root / "cert.pem"
        key = self.root / "key.pem"
        cert.write_bytes(diag.pem_from_header(self.header, "JR_HTTPS_CERT_PEM"))
        key.write_bytes(diag.pem_from_header(self.header, "JR_HTTPS_KEY_PEM"))
        requests = self.requests = []
        sni = self.sni = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append((self.path, self.headers.get("Host")))
                body = b"JR_STATUS version=JrBot_V2.2 git=test123 hardware=JRBOT-HW-04 ssid=PRIVATE"
                self.send_response(status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        context.set_servername_callback(lambda sock, name, ctx: sni.append(name))
        if tls13_only:
            context.minimum_version = ssl.TLSVersion.TLSv1_3
        server.socket = context.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()

        def stop():
            server.shutdown()
            server.server_close()
            thread.join()
        self.addCleanup(stop)
        return server.server_port

    def test_real_tls_ip_override_preserves_sni_host_and_reports_public_identity(self):
        port = self.start_server()
        local = diag.local_material(self.root, self.now)
        self.assertTrue(local["key_matches_certificate"])
        self.assertEqual([], local["problems"])
        for tls12 in (False, True):
            result = diag.probe("127.0.0.1", self.now, port=port, tls12=tls12)
            self.assertTrue(result["tls_ok"], result)
            self.assertTrue(result["http_ok"], result)
            self.assertTrue(result["jrbot_status"])
            self.assertEqual(result["certificate"]["sha256"], local["sha256"])
            self.assertEqual(result["version"], "JrBot_V2.2")
            self.assertNotIn("PRIVATE", json.dumps(result))
            self.assertNotIn("PRIVATE KEY", json.dumps(result))
        self.assertEqual(self.requests, [("/status", "jrbot.local")] * 2)
        self.assertEqual(self.sni, ["jrbot.local"] * 2)

    def test_certificate_key_mismatch_is_detected_without_replacing_header(self):
        other = prepare._generate()
        old_pem = diag.pem_from_header(self.header, "JR_HTTPS_KEY_PEM")
        new_pem = diag.pem_from_header(other, "JR_HTTPS_KEY_PEM")
        changed = self.header.replace(prepare._c_pem("JR_HTTPS_KEY_PEM", old_pem),
                                      prepare._c_pem("JR_HTTPS_KEY_PEM", new_pem))
        path = self.root / diag.HEADER
        path.write_text(changed)
        result = diag.local_material(self.root, self.now)
        self.assertFalse(result["key_matches_certificate"])
        self.assertIn("key_mismatch", result["problems"])
        self.assertEqual(path.read_text(), changed)

    def test_expiry_future_date_and_missing_san_are_distinct(self):
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "jrbot.local")])
        cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                .public_key(key.public_key()).serial_number(1)
                .not_valid_before(self.now - timedelta(days=3))
                .not_valid_after(self.now - timedelta(days=1)).sign(key, hashes.SHA256()))
        result = diag.certificate_info(cert, self.now)
        self.assertEqual(set(result["problems"]), {"expired", "hostname_missing_from_san"})
        result = diag.certificate_info(cert, self.now - timedelta(days=4))
        self.assertIn("not_yet_valid", result["problems"])

    def test_bad_material_does_not_echo_private_input_or_modify_it(self):
        path = self.root / diag.HEADER
        path.write_text("SECRET PRIVATE INPUT")
        result = diag.local_material(self.root, self.now)
        self.assertIn("invalid_local_material", result["problems"])
        self.assertNotIn("SECRET", json.dumps(result))
        self.assertEqual(path.read_text(), "SECRET PRIVATE INPUT")

    def test_tls_protocol_failure_is_distinguished_from_http_failure(self):
        if not ssl.HAS_TLSv1_3:
            self.skipTest("TLS 1.3 unavailable")
        port = self.start_server(tls13_only=True, status=503)
        failed_tls = diag.probe("127.0.0.1", self.now, port=port, tls12=True)
        self.assertFalse(failed_tls["tls_ok"])
        self.assertEqual(failed_tls["failed_phase"], "tls")
        result = diag.probe("127.0.0.1", self.now, port=port)
        self.assertTrue(result["tls_ok"])
        self.assertFalse(result["http_ok"])
        self.assertEqual(result["http_status"], 503)

    def test_dns_failure_and_remote_certificate_mismatch_remain_visible(self):
        remote = diag.local_material(self.root, self.now)
        remote["sha256"] = "other-certificate"
        with mock.patch.object(diag, "resolve", return_value={"addresses": [], "error": "dns failed"}), \
             mock.patch.object(diag, "probe", return_value={"certificate": remote}) as probe:
            report = diag.diagnose(self.root)
            self.assertEqual(report["probes"], [])
            probe.assert_not_called()
            report = diag.diagnose(self.root, "127.0.0.1")
            self.assertTrue(all(not p["matches_local_certificate"] for p in report["probes"]))
            self.assertEqual(report["dns"]["error"], "dns failed")


if __name__ == "__main__":
    unittest.main()
