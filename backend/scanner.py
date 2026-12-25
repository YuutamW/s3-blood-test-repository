#!/usr/bin/env python3
"""Scanner and sorter (spec section 3.4).

Runs every minute from cron. For each file in the waiting room it:
  1. updates the tags scan-attempts and last-checked,
  2. reads the file's bytes (never opens or renders it) and checks it,
  3. copies the exact object it checked to the clean or the dirty bucket, with the verdict,
  4. for a dirty file, writes an alert record alerts/pending/<key>.json in the dirty bucket,
  5. only then deletes the file from the waiting room.
Every step is safe to repeat: if the scanner stops in the middle, the next run completes the move.
"""
import datetime
import fcntl
import hashlib
import json
import os
import sys
import time

import boto3
from botocore.exceptions import ClientError

PREFIX = os.environ.get("BUCKET_PREFIX", "a2g13")
WAITING_ROOM = os.environ.get("WAITING_ROOM", f"{PREFIX}-bloodtest-waiting-room")
CLEAN = os.environ.get("CLEAN_BUCKET", f"{PREFIX}-bloodtest-clean")
DIRTY = os.environ.get("DIRTY_BUCKET", f"{PREFIX}-bloodtest-dirty")
REGION = os.environ.get("AWS_REGION", os.environ.get("AWS_DEFAULT_REGION", "il-central-1"))
LOCK_FILE = os.environ.get("SCANNER_LOCK", "/tmp/bloodtest-scanner.lock")

MAX_FILES_PER_RUN = 50
MAX_SECONDS_PER_RUN = 45
MAX_ATTEMPTS = 3
MIN_SIZE, MAX_SIZE = 1024, 5 * 1024 * 1024
# Illustrative signature list. In the demonstration, the number 26 marks a file as malicious.
SIGNATURES = [b"26"]

s3 = boto3.client("s3", region_name=REGION)


class Unprocessable(Exception):
    """The file cannot be evaluated (for example a truncated PDF). Counts as a failed attempt."""


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def error_code(e):
    return e.response.get("Error", {}).get("Code", "")


def exists(bucket, key):
    # Listing, not head-object: the server is not allowed to read the clean bucket.
    resp = s3.list_objects_v2(Bucket=bucket, Prefix=key, MaxKeys=1)
    return any(o["Key"] == key for o in resp.get("Contents", []))


def bump_attempts(key):
    try:
        tags = {t["Key"]: t["Value"] for t in s3.get_object_tagging(Bucket=WAITING_ROOM, Key=key)["TagSet"]}
    except ClientError:
        tags = {}
    attempts = int(tags.get("scan-attempts", "0")) + 1
    tags["scan-attempts"] = str(attempts)
    tags["last-checked"] = now()
    s3.put_object_tagging(Bucket=WAITING_ROOM, Key=key,
                          Tagging={"TagSet": [{"Key": k, "Value": v} for k, v in tags.items()]})
    return attempts


def version_count(key):
    """Number of versions of the key, or None if the account does not allow listing versions."""
    try:
        resp = s3.list_object_versions(Bucket=WAITING_ROOM, Prefix=key)
    except ClientError as e:
        if error_code(e) == "AccessDenied":
            return None
        raise
    return sum(1 for v in resp.get("Versions", []) if v["Key"] == key)


def evaluate(key, head, data):
    """Return a list of reasons. An empty list means the file is clean."""
    reasons = []
    versions = version_count(key)
    if versions is not None and versions > 1:
        reasons.append("overwritten")          # the same ticket was used more than once
    if not data.startswith(b"%PDF-"):
        reasons.append("not-pdf")
    if not MIN_SIZE <= len(data) <= MAX_SIZE:
        reasons.append("size")
    declared = head.get("Metadata", {}).get("sha256", "")
    if hashlib.sha256(data).hexdigest() != declared:
        reasons.append("checksum-mismatch")
    if any(sig in data for sig in SIGNATURES):
        reasons.append("signature")
    if not reasons and b"%%EOF" not in data[-1024:]:
        raise Unprocessable("PDF has no %%EOF trailer")
    return reasons


def move(key, head, verdict, reasons):
    dest = CLEAN if verdict == "clean" else DIRTY
    meta = dict(head.get("Metadata", {}))
    meta.update({
        "verdict": verdict,
        "reason": ",".join(reasons) or "none",
        "scanned-at": now(),
        "source-version-id": head.get("VersionId") or "null",
    })
    # 1. Copy exactly the object that was checked (same version, same ETag), unless already copied.
    if not exists(dest, key):
        source = {"Bucket": WAITING_ROOM, "Key": key}
        if head.get("VersionId"):
            source["VersionId"] = head["VersionId"]
        s3.copy_object(Bucket=dest, Key=key, CopySource=source, CopySourceIfMatch=head["ETag"],
                       MetadataDirective="REPLACE", Metadata=meta,
                       ContentType=head.get("ContentType", "application/pdf"))
        if os.environ.get("SCANNER_CRASH_AFTER_COPY"):
            print(f"  simulated crash after copying {key}")
            sys.exit(1)
    # 2. For a dirty file, write the alert record, unless it already exists.
    if verdict == "dirty":
        alert_key = f"alerts/pending/{key}.json"
        if not exists(DIRTY, alert_key) and not exists(DIRTY, f"alerts/sent/{key}.json"):
            record = {"key": key, "uploaded_by": meta.get("uploaded-by", "unknown"),
                      "reason": meta["reason"], "time": meta["scanned-at"]}
            s3.put_object(Bucket=DIRTY, Key=alert_key, Body=json.dumps(record).encode(),
                          ContentType="application/json", ChecksumAlgorithm="SHA256")
    # 3. Only after S3 confirmed the steps above, delete the file from the waiting room.
    s3.delete_object(Bucket=WAITING_ROOM, Key=key)
    return dest


def handle(key):
    attempts = bump_attempts(key)
    head = s3.head_object(Bucket=WAITING_ROOM, Key=key)
    try:
        get_args = {"Bucket": WAITING_ROOM, "Key": key, "IfMatch": head["ETag"]}
        if head.get("VersionId"):
            get_args["VersionId"] = head["VersionId"]
        data = s3.get_object(**get_args)["Body"].read()
        reasons = evaluate(key, head, data)
    except (Unprocessable, ClientError) as e:
        if attempts >= MAX_ATTEMPTS:
            dest = move(key, head, "dirty", ["unprocessable"])
            return f"dirty (unprocessable after {attempts} attempts) -> {dest}"
        return f"cannot evaluate yet, attempt {attempts}/{MAX_ATTEMPTS}: {e}"
    verdict = "dirty" if reasons else "clean"
    dest = move(key, head, verdict, reasons)
    return f"{verdict}" + (f" ({','.join(reasons)})" if reasons else "") + f" -> {dest}"


def run():
    start = time.time()
    keys = [o["Key"] for o in s3.list_objects_v2(Bucket=WAITING_ROOM).get("Contents", [])]
    print(f"{now()} scanner: {len(keys)} file(s) in the waiting room")
    if version_count("") is None:
        print("  note: listing versions is not allowed for this account; the overwrite check is skipped")
    for i, key in enumerate(keys):
        if i >= MAX_FILES_PER_RUN or time.time() - start > MAX_SECONDS_PER_RUN:
            print("  run limit reached, the rest will be handled in the next run")
            break
        try:
            print(f"  {key}: {handle(key)}")
        except ClientError as e:
            print(f"  {key}: error {error_code(e)}, will retry next run")


def main():
    lock = open(LOCK_FILE, "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)   # same as flock -n
    except BlockingIOError:
        print("another scanner run is in progress, exiting")
        return 0
    run()
    try:
        import notifier                                      # added in phase 4
        notifier.run()
    except ImportError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
