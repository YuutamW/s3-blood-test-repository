"""Web application (spec section 3.6).

Runs as the user `webapp`, which cannot read any credentials. Serves the upload page and passes
ticket requests to the issuer service over a local Unix socket. The user ID comes from the session;
real authentication is the HMO's existing system (out of scope), so the page only simulates a login.
"""
import http.client
import json
import os
import re
import socket

from flask import Flask, abort, jsonify, request, send_file, session

ISSUER_SOCKET = os.environ.get("ISSUER_SOCKET", "/run/bloodtest-issuer/issuer.sock")
WEB_DIR = os.environ.get("WEB_DIR", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "web"))
DEMO_USERS = ["lab-user-1", "lab-user-2", "lab-user-3"]

app = Flask(__name__)
app.secret_key = os.environ.get("WEBAPP_SECRET") or os.urandom(32)
app.config.update(SESSION_COOKIE_SECURE=True, SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Strict")


class UnixHTTPConnection(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("localhost", timeout=10)
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(self.path)


@app.get("/")
def page():
    return send_file(os.path.join(WEB_DIR, "index.html"), mimetype="text/html")


@app.get("/app.js")
def script():
    return send_file(os.path.join(WEB_DIR, "app.js"), mimetype="text/javascript")


@app.post("/login")
def login():
    user = (request.get_json(silent=True) or {}).get("user_id", "")
    if user not in DEMO_USERS:
        abort(400)
    session["user_id"] = user
    return jsonify(user_id=user)


@app.get("/me")
def me():
    return jsonify(user_id=session.get("user_id"), users=DEMO_USERS)


@app.post("/api/ticket")
def ticket():
    user = session.get("user_id")
    if not user:
        return jsonify(error="not logged in"), 401
    b = request.get_json(silent=True) or {}
    sha = str(b.get("sha256", ""))
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        return jsonify(error="bad checksum"), 400
    payload = json.dumps({"user_id": user, "size": b.get("size"), "content_type": b.get("content_type"),
                          "sha256": sha}).encode()
    conn = UnixHTTPConnection(ISSUER_SOCKET)
    try:
        conn.request("POST", "/ticket", body=payload, headers={"Content-Type": "application/json"})
        resp = conn.getresponse()
        data = resp.read()
    except OSError:
        return jsonify(error="ticket service unavailable"), 503
    finally:
        conn.close()
    return app.response_class(data, status=resp.status, mimetype="application/json")
