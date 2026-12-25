#!/usr/bin/env python3
"""POC for phase 2: get a ticket and upload a file with it, the way the browser will.

Examples (run from the project folder):
  python3 tests/upload_with_ticket.py test_files/valid.pdf                 # valid upload -> 201
  python3 tests/upload_with_ticket.py test_files/valid.pdf --expires 5 --wait 10   # expired -> 403
  python3 tests/upload_with_ticket.py test_files/valid.pdf --tamper key    # changed key -> 403
  python3 tests/upload_with_ticket.py test_files/valid.pdf --tamper type   # other content type -> 403
  python3 tests/upload_with_ticket.py test_files/big.pdf --declared-size 2000000   # oversized -> 400
  python3 tests/upload_with_ticket.py test_files/valid.pdf --twice         # same ticket twice
  python3 tests/upload_with_ticket.py test_files/valid.pdf --wrong-sha     # checksum differs (for the scanner)
"""
import argparse
import hashlib
import os
import re
import sys
import time

import requests

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "backend"))
from issuer import TicketError, make_ticket  # noqa: E402


def upload(ticket, path, content_type_override=None, key_override=None):
    fields = dict(ticket["fields"])
    if content_type_override:
        fields["Content-Type"] = content_type_override
    if key_override:
        fields["key"] = key_override
    with open(path, "rb") as f:
        # requests sends the data fields first and the file last, as S3 requires.
        r = requests.post(ticket["url"], data=fields,
                          files={"file": (os.path.basename(path), f, "application/pdf")}, timeout=60)
    code = re.search(r"<Code>(.*?)</Code>", r.text)
    print(f"  HTTP {r.status_code}" + (f"  {code.group(1)}" if code else ""))
    if r.status_code >= 400:
        msg = re.search(r"<Message>(.*?)</Message>", r.text)
        if msg:
            print(f"  {msg.group(1)}")
    return r.status_code


def main():
    p = argparse.ArgumentParser()
    p.add_argument("file")
    p.add_argument("--user", default="lab-user-1")
    p.add_argument("--expires", type=int, default=600, help="ticket lifetime in seconds")
    p.add_argument("--wait", type=int, default=0, help="seconds to wait before uploading")
    p.add_argument("--tamper", choices=["key", "type"], help="change the key or the content type after signing")
    p.add_argument("--declared-size", type=int, help="size to declare instead of the real one")
    p.add_argument("--wrong-sha", action="store_true", help="declare the SHA-256 of different content")
    p.add_argument("--twice", action="store_true", help="upload twice with the same ticket")
    a = p.parse_args()

    data = open(a.file, "rb").read()
    sha = hashlib.sha256(b"different content" if a.wrong_sha else data).hexdigest()
    size = a.declared_size if a.declared_size is not None else len(data)

    try:
        ticket = make_ticket(a.user, size, "application/pdf", sha, expires=a.expires)
    except TicketError as e:
        print(f"Ticket refused by the issuer: {e}")
        return 1
    print(f"Ticket for key {ticket['key']} (valid {ticket['expires_in']} s)")

    if a.wait:
        print(f"Waiting {a.wait} s...")
        time.sleep(a.wait)

    print("Upload:")
    upload(ticket, a.file,
           content_type_override="text/plain" if a.tamper == "type" else None,
           key_override=ticket["key"].replace(".pdf", "-changed.pdf") if a.tamper == "key" else None)
    if a.twice:
        print("Second upload with the same ticket:")
        upload(ticket, a.file)
    print(f"\nCheck it with:\n  aws s3api head-object --bucket {ticket['url'].split('//')[1].split('.')[0]} --key {ticket['key']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
