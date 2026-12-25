# Securing an S3 Repository for Blood Test Results

Cloud Computing, Assignment 3. Alex and Yotam, group `a2g13`.

External laboratories upload blood test results (PDF) to Amazon S3. Every file first lands in a waiting room, is scanned, and is then moved to a clean bucket or isolated in a dirty bucket with an email alert to management. Amazon S3 is the only AWS service used.

- **Specification:** [docs/Assignment3-Specification.pdf](docs/Assignment3-Specification.pdf)
- **Schema:** [PNG](docs/Assignment3-Schema-v2.png), [diagrams.net source](docs/Assignment3-Schema-v2.drawio)

![Schema](docs/Assignment3-Schema-v2.png)

The schema shows the design as submitted in the specification. See [Differences from the specification](#differences-from-the-specification).

## How it works

1. The browser computes the file's SHA-256 and asks the server for an upload ticket.
2. The server signs a presigned POST: one random key, 10 minutes, PDF only, 1 KB to 5 MB, with the uploader's ID and the checksum fixed in it.
3. The browser uploads the file directly to the waiting-room bucket. S3 enforces the ticket; the file never passes through the server.
4. Every minute the scanner checks the PDF header, size, checksum and a demo signature (the number 26 marks a file as malicious), then copies the file to clean or dirty and only then deletes it from the waiting room. A file that cannot be evaluated after 3 attempts goes to dirty.
5. For dirty files, alert records are kept in S3 and sent as one digest email per run. If sending fails, they stay pending for the next run.

## Contents and mapping to the specification

| Path | Role | Spec section |
|---|---|---|
| `web/` | Upload page: checksum, ticket request, direct upload to S3 | 3.3 |
| `backend/webapp.py` | Web application; runs as a user with no access to credentials | 3.6 |
| `backend/issuer.py`, `backend/issuer_service.py` | Signs upload tickets; per-user rate limit; local Unix socket only | 3.3, 3.6 |
| `backend/scanner.py` | Scans and sorts the waiting room | 3.4 |
| `backend/notifier.py` | Alert digest and daily status email | 3.5 |
| `backend/notifier.example.ini` | Template for the email settings (no real values) | 3.5 |
| `deploy/` | nginx, systemd services, cron schedule and the server setup script | 3.3, 3.4, 3.6 |
| `tests/` | Test file generator, command-line upload client, demo scenes used in the video | Appendix C |
| `test_files/` | Two made-up PDFs: `valid.pdf` (clean) and `sig26.pdf` (dirty) | |
| `probe_permissions.sh` | Checks which S3 actions the course account allows | |

## Running it

Requires Ubuntu 24.04, AWS CLI v2 with a profile named `s3course`, and the three buckets `<prefix>-bloodtest-waiting-room`, `-clean` and `-dirty` with Block Public Access on.

```bash
# Email settings: copy the template, then fill in the real values on the server only
sudo mkdir -p /etc/bloodtest
sudo cp backend/notifier.example.ini /etc/bloodtest/notifier.ini
sudo nano /etc/bloodtest/notifier.ini

# Install the server
sudo bash deploy/setup_server.sh

# Create the remaining test files, then upload one from the command line
sudo apt install -y python3-boto3 python3-requests
python3 tests/make_test_pdfs.py
AWS_PROFILE=s3course python3 tests/upload_with_ticket.py test_files/valid.pdf
```

`BUCKET_PREFIX`, `AWS_REGION` and `PUBLIC_ORIGIN` can be set as environment variables for the setup script. A different prefix or region must also be set for the services and the cron file, whose code defaults are `a2g13` and `il-central-1`. The page is served at `https://localhost:8443` through VirtualBox port forwarding (8443 to 443, 8080 to 80).

SSH was used only during setup and was then disabled. The setup script adds a firewall rule for port 22 from the VirtualBox host; remove it with `sudo ufw delete allow from 10.0.2.2 to any port 22 proto tcp`.

## Differences from the specification

- **Versioning, S3 access logs:** blocked for the course account, so there is no logs bucket, and reusing a ticket overwrites the file instead of creating a second version. The scanner compares ETags instead of version IDs.
- **Object Lock:** needs a permission the course account did not have when the system was built.
- **SSH:** disabled completely, instead of key-only access from the security team's workstation.
- **TLS certificate:** temporary and self-signed; replaced by swapping two files.
- **Login:** simulated by choosing a user from a list. Real authentication is out of scope in the specification.
- **Credentials file:** owned by the back-end user (mode 0600), not by root, so that the back end can read it.

The submitted PDF and video give the full list and the reasons.

## Secrets

This repository contains no credentials. AWS keys and email settings exist only on the server, under `/etc/bloodtest`, and `.gitignore` blocks the usual secret files.

## Use of AI

The code, tests and deployment files were written with the help of Claude (Anthropic): Claude Opus 5.5, and Claude Opus 5.6 for `tests/demo.sh` and this README. The team made the decisions, ran the system and checked the results.
