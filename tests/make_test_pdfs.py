#!/usr/bin/env python3
"""Creates the demo files in test_files/ (no real medical data).

valid.pdf    a minimal valid PDF, above 1 KB, without the demo signature
sig26.pdf    the same, but contains the demo signature "26" (marks it as malicious)
corrupt.pdf  starts with %PDF but has no %%EOF trailer ("cannot be evaluated")
notpdf.pdf   a text file with no PDF header
big.pdf      a valid-looking PDF of 6 MB (above the 5 MB limit)
tiny.pdf     a valid-looking PDF below 1 KB
"""
import os

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "test_files")


def pdf(body_text, size):
    head = b"%PDF-1.4\n% demo blood test result\n" + body_text.encode() + b"\n"
    tail = b"\n%%EOF\n"
    pad = max(0, size - len(head) - len(tail))
    return head + b"%" + b" " * max(0, pad - 1) + tail


def main():
    os.makedirs(OUT, exist_ok=True)
    files = {
        "valid.pdf": pdf("patient: demo, result: normal", 4000),
        "sig26.pdf": pdf("patient: demo, result: 26", 4000),
        "corrupt.pdf": b"%PDF-1.4\n% truncated file\n" + b"x" * 3000,
        "notpdf.pdf": b"this is not a pdf file\n" * 100,
        "big.pdf": pdf("patient: demo, result: normal", 6 * 1024 * 1024),
        "tiny.pdf": pdf("patient: demo", 300),
    }
    assert b"26" not in files["valid.pdf"] and b"26" not in files["big.pdf"]
    for name, data in files.items():
        with open(os.path.join(OUT, name), "wb") as f:
            f.write(data)
        print(f"{name:12} {len(data):>9} bytes")


if __name__ == "__main__":
    main()
