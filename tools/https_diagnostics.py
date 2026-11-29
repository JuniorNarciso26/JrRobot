#!/usr/bin/env python3
"""Read-only local HTTPS diagnosis. Never replace material or change PC trust.

The network probe deliberately ignores trust to inspect the public certificate
even when a browser rejects it. Success here does not establish browser trust.
No private key, PEM or full /status response is included in the report.
"""
from __future__ import annotations

import argparse
import ast
from datetime import datetime, timezone
import http.client
import ipaddress
import json
from pathlib import Path
import re
import socket
import ssl
import time

from cryptography import x509
from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives import hashes, serialization

ROOT = Path(__file__).resolve().parents[1]
HOST = "jrbot.local"
HEADER = Path("firmware/main/jr_https_material_local.h")
REPORT = ROOT / "JrBot-https-diagnostico.json"


def pem_from_header(text: str, name: str) -> bytes:
    match = re.search(
        r"\b" + re.escape(name) + r'\s*\[\s*\]\s*=\s*((?:"(?:\\.|[^"\\])*"\s*)+);',
        text,
    )
    if not match:
        raise ValueError("missing C string")
    return "".join(ast.literal_eval(s) for s in re.findall(
        r'"(?:\\.|[^"\\])*"', match.group(1)
    )).encode("ascii")


def certificate_info(cert: x509.Certificate, now: datetime) -> dict:
    # Older ESP-IDF cryptography versions do not expose the UTC properties.
    before = (cert.not_valid_before_utc if hasattr(cert, "not_valid_before_utc")
              else cert.not_valid_before.replace(tzinfo=timezone.utc))
    after = (cert.not_valid_after_utc if hasattr(cert, "not_valid_after_utc")
             else cert.not_valid_after.replace(tzinfo=timezone.utc))
    try:
        san = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
        names = san.get_values_for_type(x509.DNSName)
    except x509.ExtensionNotFound:
        names = []
    problems = []
    if HOST not in [name.lower() for name in names]:
        problems.append("hostname_missing_from_san")
    if now < before:
        problems.append("not_yet_valid")
    if now > after:
        problems.append("expired")
    return {
        "sha256": cert.fingerprint(hashes.SHA256()).hex(),
        "subject": cert.subject.rfc4514_string(),
        "issuer": cert.issuer.rfc4514_string(),
        "dns_names": names,
        "not_before_utc": before.isoformat(),
        "not_after_utc": after.isoformat(),
        "problems": problems,
    }


def local_material(root: Path, now: datetime) -> dict:
    path = root / HEADER
    if not path.exists():
        return {"available": False, "problems": ["local_header_missing"]}
    try:
        if path.is_symlink() or path.stat().st_size > 100_000:
            raise ValueError("unsupported header")
        text = path.read_text(encoding="utf-8")
        cert = x509.load_pem_x509_certificate(pem_from_header(text, "JR_HTTPS_CERT_PEM"))
        result = certificate_info(cert, now)
        key = serialization.load_pem_private_key(
            pem_from_header(text, "JR_HTTPS_KEY_PEM"), password=None
        )
        def public_bytes(public):
            return public.public_bytes(serialization.Encoding.DER,
                                       serialization.PublicFormat.SubjectPublicKeyInfo)
        result["key_matches_certificate"] = (
            public_bytes(key.public_key()) == public_bytes(cert.public_key())
        )
        if not result["key_matches_certificate"]:
            result["problems"].append("key_mismatch")
        return {"available": True, **result}
    except (OSError, ValueError, TypeError, UnicodeError, UnsupportedAlgorithm,
            x509.DuplicateExtension) as error:
        # Exception text can contain parser input. Record only its type.
        return {"available": True, "problems": ["invalid_local_material"],
                "error_type": type(error).__name__}


def resolve() -> dict:
    start = time.monotonic()
    try:
        addresses = list(dict.fromkeys(item[4][0] for item in socket.getaddrinfo(
            HOST, 443, type=socket.SOCK_STREAM
        )))
        return {"addresses": addresses,
                "ms": round((time.monotonic() - start) * 1000, 1)}
    except OSError as error:
        return {"addresses": [], "error": str(error)}


def probe(address: str, now: datetime, *, port: int = 443,
          tls12: bool = False, timeout: float = 5) -> dict:
    result = {"address": address, "sni": HOST, "host_header": HOST,
              "mode": "TLS1.2" if tls12 else "default",
              "trust_verification": False, "tls_ok": False, "http_ok": False}
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    if tls12:
        context.minimum_version = context.maximum_version = ssl.TLSVersion.TLSv1_2
    phase = "tcp"
    start = time.monotonic()
    try:
        with socket.create_connection((address, port), timeout=timeout) as raw:
            result["tcp_ms"] = round((time.monotonic() - start) * 1000, 1)
            phase = "tls"
            start_tls = time.monotonic()
            # IP override bypasses DNS only. SNI and HTTP Host stay jrbot.local.
            with context.wrap_socket(raw, server_hostname=HOST) as secure:
                result.update(tls_ok=True, protocol=secure.version(),
                              cipher=secure.cipher()[0],
                              tls_ms=round((time.monotonic() - start_tls) * 1000, 1))
                result["certificate"] = certificate_info(
                    x509.load_der_x509_certificate(secure.getpeercert(binary_form=True)), now
                )
                phase = "http"
                secure.sendall((f"GET /status HTTP/1.1\r\nHost: {HOST}\r\n"
                                "Connection: close\r\n\r\n").encode("ascii"))
                response = http.client.HTTPResponse(secure)
                response.begin()
                result["http_status"] = response.status
                body = response.read(65537).decode("utf-8", errors="replace")
                result["http_ok"] = response.status == 200
                result["jrbot_status"] = body.startswith("JR_STATUS ")
                # Keep only firmware identity, never other status fields.
                for field in ("version", "git", "hardware"):
                    match = re.search(r"\b" + field + r"=([^\s]+)", body)
                    if match:
                        result[field] = match.group(1)[:100]
    except (OSError, ValueError, http.client.HTTPException) as error:
        result.update(failed_phase=phase, error_type=type(error).__name__, error=str(error))
    result["total_ms"] = round((time.monotonic() - start) * 1000, 1)
    return result


def diagnose(root: Path = ROOT, ip: str | None = None) -> dict:
    now = datetime.now(timezone.utc)
    local = local_material(root, now)
    dns = resolve()
    addresses = [ip] if ip else dns["addresses"][:3]
    probes = []
    for address in addresses:
        # Check default TLS and TLS 1.2 separately to expose negotiation differences.
        for tls12 in (False, True):
            attempt = probe(address, now, tls12=tls12)
            remote = attempt.get("certificate", {})
            if remote and local.get("sha256"):
                attempt["matches_local_certificate"] = remote["sha256"] == local["sha256"]
            probes.append(attempt)
    return {"generated_utc": now.isoformat(), "host": HOST, "ip_override": ip,
            "local_material": local, "dns": dns, "probes": probes,
            "notes": [
                "Sonda sem validacao de confianca, apenas para diagnostico; nao altera o navegador.",
                "Sucesso da sonda nao comprova confianca do certificado no navegador.",
                "Datas sao comparadas com o relogio deste PC.",
                "Certificado remoto diferente pode indicar outro firmware/robo ou material local alterado.",
                "Relatorio sem chave privada, PEM ou resposta completa de status.",
            ]}


def local_ip(value: str) -> str:
    try:
        parsed = ipaddress.ip_address(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("Use um endereco IP local.") from error
    if parsed.is_global or parsed.is_multicast or parsed.is_unspecified:
        raise argparse.ArgumentTypeError("Use somente o IP local do JrBot.")
    return str(parsed)


def main() -> int:
    parser = argparse.ArgumentParser(description="Diagnostico HTTPS local, sem compilar/gravar")
    parser.add_argument("--ip", type=local_ip, help="IP da placa para testar sem depender do mDNS")
    args = parser.parse_args()
    report = diagnose(ip=args.ip)
    REPORT.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("[HTTPS] DNS:", ", ".join(report["dns"]["addresses"]) or "nao resolveu jrbot.local")
    print("[HTTPS] Material local:", report["local_material"].get("problems") or "datas/nome/chave OK")
    for attempt in report["probes"]:
        print("[HTTPS]", attempt["address"], attempt["mode"],
              "TLS=", attempt["tls_ok"], "HTTP=", attempt.get("http_status"),
              "fase_falha=", attempt.get("failed_phase", "nenhuma"))
        if attempt.get("certificate", {}).get("problems"):
            print("[HTTPS] Certificado servido:", attempt["certificate"]["problems"])
        if attempt.get("matches_local_certificate") is False:
            print("[HTTPS] ATENCAO: certificado servido difere do arquivo local.")
    print("[OK] Relatorio salvo:", REPORT)
    print("[INFO] Sonda sem validacao de confianca; nenhuma configuracao/certificado alterado.")
    # Failure is a diagnostic result, not an installation failure.
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
