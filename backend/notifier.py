#!/usr/bin/env python3
"""Notifier (spec section 3.5).

Runs at the end of every scanner run. Reads alerts/pending/ in the dirty bucket and, if there are
new alerts, sends ONE plain-text digest email to a fixed recipient list. Only after the email service
accepts the message are the records moved to alerts/sent/. If sending fails, they stay pending and
are sent with the next run, so an alert is never lost.

  python3 notifier.py            send a digest if there are pending alerts
  python3 notifier.py --status   send the daily status email (even with no alerts)

Settings (SMTP account and recipients) come from a config file readable only by the back end,
never from user input: NOTIFIER_CONFIG, default /etc/bloodtest/notifier.ini
"""
import configparser
import datetime
import json
import os
import smtplib
import ssl
import sys
from email.message import EmailMessage

import boto3

PREFIX = os.environ.get("BUCKET_PREFIX", "a2g13")
WAITING_ROOM = os.environ.get("WAITING_ROOM", f"{PREFIX}-bloodtest-waiting-room")
DIRTY = os.environ.get("DIRTY_BUCKET", f"{PREFIX}-bloodtest-dirty")
REGION = os.environ.get("AWS_REGION", os.environ.get("AWS_DEFAULT_REGION", "il-central-1"))
CONFIG_PATH = os.environ.get("NOTIFIER_CONFIG", "/etc/bloodtest/notifier.ini")

MAX_ENTRIES = 100          # flood control: at most 100 files listed in one digest
STUCK_MINUTES = 10

s3 = boto3.client("s3", region_name=REGION)


def load_config():
    cfg = configparser.ConfigParser()
    if not cfg.read(CONFIG_PATH):
        raise RuntimeError(f"config file {CONFIG_PATH} not found")
    smtp = cfg["smtp"]
    recipients = [r.strip() for r in cfg["mail"]["recipients"].split(",") if r.strip()]
    return smtp, recipients


def list_keys(bucket, prefix):
    keys, token = [], None
    while True:
        args = {"Bucket": bucket, "Prefix": prefix}
        if token:
            args["ContinuationToken"] = token
        resp = s3.list_objects_v2(**args)
        keys += resp.get("Contents", [])
        if not resp.get("IsTruncated"):
            return keys
        token = resp["NextContinuationToken"]


def stuck_files():
    limit = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=STUCK_MINUTES)
    return [o for o in list_keys(WAITING_ROOM, "") if o["LastModified"] < limit]


def send(subject, body):
    smtp, recipients = load_config()
    msg = EmailMessage()
    msg["Subject"] = subject                      # fixed text, never user input
    msg["From"] = smtp["from"]
    msg["To"] = ", ".join(recipients)
    msg.set_content(body)                         # plain text only, no attachments
    context = ssl.create_default_context()        # verifies the mail server's certificate
    port = int(smtp.get("port", "465"))
    if port == 465:
        with smtplib.SMTP_SSL(smtp["host"], port, context=context, timeout=30) as server:
            server.login(smtp["username"], smtp["password"])
            server.send_message(msg)
    else:
        with smtplib.SMTP(smtp["host"], port, timeout=30) as server:
            server.starttls(context=context)      # STARTTLS required, no plain-text fallback
            server.login(smtp["username"], smtp["password"])
            server.send_message(msg)


def run():
    pending = list_keys(DIRTY, "alerts/pending/")
    stuck = stuck_files()
    if not pending and not stuck:
        return
    records = []
    for obj in pending[:MAX_ENTRIES]:
        rec = json.loads(s3.get_object(Bucket=DIRTY, Key=obj["Key"])["Body"].read())
        records.append((obj["Key"], rec))

    lines = [f"Suspicious files detected: {len(pending)}", ""]
    for _, r in records:
        lines.append(f"- key: {r['key']} | uploader: {r['uploaded_by']} | reason: {r['reason']} | time: {r['time']}")
    if len(pending) > MAX_ENTRIES:
        lines.append(f"... and {len(pending) - MAX_ENTRIES} more. Full list: s3://{DIRTY}/alerts/pending/")
    if stuck:
        lines += ["", f"Files waiting more than {STUCK_MINUTES} minutes in the waiting room: {len(stuck)}"]
        lines += [f"- key: {o['Key']} | uploaded: {o['LastModified']:%Y-%m-%dT%H:%M:%SZ}" for o in stuck[:MAX_ENTRIES]]
    lines += ["", f"The alert records in s3://{DIRTY}/alerts/ are the authoritative list."]

    try:
        send("[Blood test repository] Security alert digest", "\n".join(lines))
    except Exception as e:                        # alerts stay pending and are sent with the next run
        print(f"notifier: sending failed ({type(e).__name__}: {e}); {len(records)} alert(s) stay pending")
        return
    for key, _ in records:
        sent_key = key.replace("alerts/pending/", "alerts/sent/", 1)
        s3.copy_object(Bucket=DIRTY, Key=sent_key, CopySource={"Bucket": DIRTY, "Key": key})
        s3.delete_object(Bucket=DIRTY, Key=key)
    print(f"notifier: digest sent with {len(records)} alert(s), {len(stuck)} stuck file(s)")


def status():
    pending = list_keys(DIRTY, "alerts/pending/")
    waiting = list_keys(WAITING_ROOM, "")
    body = "\n".join([
        "Daily status: the server and the scanner are running.",
        f"Files in the waiting room: {len(waiting)}",
        f"Alerts not yet sent: {len(pending)}",
        "If this email stops arriving, the server or the scanner has stopped.",
    ])
    send("[Blood test repository] Daily status", body)
    print("notifier: status email sent")


if __name__ == "__main__":
    if "--status" in sys.argv:
        status()
    else:
        run()
