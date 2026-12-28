"""Udawane Transmission do testów: /usr/bin/python3 test/mock.py [port, domyślnie 9599]. Loguje każde połączenie."""
import base64, json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
T = [("ubuntu-26.04-desktop-arm64.iso", .423, 754, 4, 0), ("debian-13-netinst.iso", 1, -1, 6, 0),
     ("Bardzo długa nazwa torrenta która na pewno nie zmieści się w wierszu.mkv", .07, 97200, 4, 0),
     ("fedora-43.iso", .999, -2, 4, 0), ("arch.iso", .5, -1, 0, 0), ("uszkodzony.iso", .3, -1, 0, 3)]
# Drugi argument, np. test:test, włącza wymaganie hasła.
AUTH = "Basic " + base64.b64encode(sys.argv[2].encode()).decode() if len(sys.argv) > 2 else None
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        if AUTH and self.headers.get("Authorization") != AUTH:
            self.send_response(401); self.end_headers(); return
        ok = self.headers.get("X-Transmission-Session-Id") == "abc"
        body = json.dumps({"result": "success", "arguments": {"torrents": [
            dict(id=i, name=n, percentDone=p, eta=e, status=s, error=x) for i, (n, p, e, s, x) in enumerate(T)]}}).encode()
        self.send_response(200 if ok else 409)
        self.send_header("X-Transmission-Session-Id", "abc")
        self.end_headers()
        if ok: self.wfile.write(body)
HTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 9599), H).serve_forever()
