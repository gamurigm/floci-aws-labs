"""Obtener un access token local de Keycloak mediante Authorization Code + PKCE."""
import argparse
import base64
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import secrets
import sys
from time import monotonic
from urllib.parse import parse_qs, urlencode, urlsplit
from urllib.request import Request, urlopen

ISSUER = "http://localhost:18080/realms/floci-lab"
CALLBACK = "http://127.0.0.1:18765/callback"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.parse_args()
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    state = secrets.token_urlsafe(32)
    result = {}

    class Callback(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            return

        def do_GET(self):
            path = urlsplit(self.path)
            params = parse_qs(path.query)
            code = params.get("code", [""])[0]
            received_state = params.get("state", [""])[0]
            if path.path != "/callback" or not secrets.compare_digest(received_state, state) or not code:
                self.send_error(400, "Callback de autenticacion invalido")
                return
            result["code"] = code
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"Autenticacion completa. Cierra esta pestana.")

    params = {
        "client_id": "orders-cli",
        "response_type": "code",
        "scope": "openid",
        "redirect_uri": CALLBACK,
        "state": state,
        "code_challenge_method": "S256",
        "code_challenge": challenge,
        "prompt": "login",
    }
    with HTTPServer(("127.0.0.1", 18765), Callback) as server:
        server.timeout = 1
        print(f"Abre esta URL: {ISSUER}/protocol/openid-connect/auth?{urlencode(params)}", file=sys.stderr)
        deadline = monotonic() + 180
        while "code" not in result and monotonic() < deadline:
            server.handle_request()
    if "code" not in result:
        raise SystemExit("No se recibió el callback de Keycloak")

    body = urlencode({
        "grant_type": "authorization_code",
        "client_id": "orders-cli",
        "code": result["code"],
        "redirect_uri": CALLBACK,
        "code_verifier": verifier,
    }).encode()
    request = Request(f"{ISSUER}/protocol/openid-connect/token", body)
    with urlopen(request, timeout=15) as response:
        print(json.load(response)["access_token"])


if __name__ == "__main__":
    main()
