"""Ticket issuer service (spec section 3.6).

Runs as the back-end user (s3backend), the only user that can read the AWS credentials.
Listens only on a local Unix socket that only the web application's user can reach.
Checks the request (type, size, checksum, rate limit) and returns a signed presigned POST ticket.
"""
import os
import threading
import time
from collections import defaultdict, deque

from flask import Flask, jsonify, request

from issuer import TicketError, make_ticket

TICKETS_PER_MINUTE = int(os.environ.get("TICKETS_PER_MINUTE", "5"))

app = Flask(__name__)
_recent = defaultdict(deque)          # user id -> times of recent tickets
_lock = threading.Lock()


def rate_limited(user_id):
    now = time.time()
    with _lock:
        q = _recent[user_id]
        while q and now - q[0] > 60:
            q.popleft()
        if len(q) >= TICKETS_PER_MINUTE:
            return True
        q.append(now)
        return False


@app.post("/ticket")
def ticket():
    body = request.get_json(silent=True) or {}
    user_id = str(body.get("user_id", ""))
    try:
        size = int(body.get("size", -1))
    except (TypeError, ValueError):
        size = -1
    if rate_limited(user_id):
        return jsonify(error=f"too many tickets: at most {TICKETS_PER_MINUTE} per minute"), 429
    try:
        t = make_ticket(user_id, size, str(body.get("content_type", "")), str(body.get("sha256", "")))
    except TicketError as e:
        return jsonify(error=str(e)), 400
    return jsonify(t)
