"""Ticket issuer (spec section 3.3, step 2).

Creates a presigned POST "ticket" for one upload to the waiting-room bucket.
Signing is a local computation with the account credentials; it calls no AWS service.
S3 then enforces every condition in the signed policy.
"""
import datetime
import os
import re
import uuid

import boto3
from botocore.config import Config

PREFIX = os.environ.get("BUCKET_PREFIX", "a2g13")
WAITING_ROOM = os.environ.get("WAITING_ROOM", f"{PREFIX}-bloodtest-waiting-room")
REGION = os.environ.get("AWS_REGION", os.environ.get("AWS_DEFAULT_REGION", "il-central-1"))

MIN_SIZE = 1024                 # 1 KB
MAX_SIZE = 5 * 1024 * 1024      # 5 MB
TICKET_TTL = 600                # 10 minutes
CONTENT_TYPE = "application/pdf"

_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_USER_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")

_s3 = boto3.client(
    "s3",
    region_name=REGION,
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)


class TicketError(ValueError):
    """The request does not meet the upload rules (type, size, checksum or user ID)."""


def make_ticket(user_id, size, content_type, sha256, expires=TICKET_TTL, bucket=WAITING_ROOM):
    """Return {"url", "fields", "key", "expires_in"} for one upload, or raise TicketError."""
    if not _USER_RE.match(str(user_id)):
        raise TicketError("invalid user id")
    if content_type != CONTENT_TYPE:
        raise TicketError("only application/pdf is accepted")
    if not isinstance(size, int) or not MIN_SIZE <= size <= MAX_SIZE:
        raise TicketError(f"size must be between {MIN_SIZE} and {MAX_SIZE} bytes")
    sha256 = str(sha256).lower()
    if not _SHA256_RE.match(sha256):
        raise TicketError("sha256 must be 64 hex characters")

    # Exact random key chosen by the server: 2026/12/19/<uuid>.pdf
    key = f"{datetime.datetime.now(datetime.timezone.utc):%Y/%m/%d}/{uuid.uuid4()}.pdf"

    fields = {
        "Content-Type": CONTENT_TYPE,
        "x-amz-meta-uploaded-by": user_id,
        "x-amz-meta-sha256": sha256,
        "success_action_status": "201",
    }
    # Every form field must be covered by a condition, otherwise S3 rejects the upload.
    # boto3 adds the bucket and the exact key as conditions by itself.
    conditions = [
        {"Content-Type": CONTENT_TYPE},
        ["content-length-range", MIN_SIZE, MAX_SIZE],
        {"x-amz-meta-uploaded-by": user_id},
        {"x-amz-meta-sha256": sha256},
        {"success_action_status": "201"},
    ]
    post = _s3.generate_presigned_post(
        Bucket=bucket, Key=key, Fields=fields, Conditions=conditions, ExpiresIn=expires
    )
    return {"url": post["url"], "fields": post["fields"], "key": key, "expires_in": expires}
