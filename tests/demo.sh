#!/usr/bin/env bash
# Blood test repository - demo helper for the recorded video.
# The VM has no SSH, so commands cannot be pasted. Each scene prints the real command, then runs it.
#
#   bash ~/implementation/tests/demo.sh check     before recording: is everything ready?
#   bash ~/implementation/tests/demo.sh 1 .. 12   run one scene
#
# It never prints credentials. Run as the normal user (not root); it asks for sudo when needed.
set -u
cd "$(dirname "$0")/.." || exit 1

export AWS_PROFILE="${AWS_PROFILE:-s3course}"
export AWS_PAGER=""
P="${BUCKET_PREFIX:-a2g13}-bloodtest"
WAITING="$P-waiting-room"; CLEAN="$P-clean"; DIRTY="$P-dirty"
REGION="${AWS_REGION:-il-central-1}"
LOG=/var/log/bloodtest/scanner.log
STATE="$HOME/.demo"; mkdir -p "$STATE"
UP="python3 tests/upload_with_ticket.py"
# The scanner by hand, as the back-end user, with the same settings as deploy/bloodtest.cron.
SCAN="sudo -u s3backend env AWS_SHARED_CREDENTIALS_FILE=/etc/bloodtest/aws/credentials AWS_CONFIG_FILE=/etc/bloodtest/aws/config AWS_PROFILE=s3course SCANNER_LOCK=/var/lib/bloodtest/scanner.lock"
SCANNER="python3 /opt/bloodtest/backend/scanner.py"

title() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
note()  { printf '\033[33m# %s\033[0m\n' "$*"; }
run()   { printf '\n\033[1;32m$ %s\033[0m\n' "$*"; eval "$*"; }

# Upload like the browser does (tests/upload_with_ticket.py), print the result, remember the key in $KEY.
upload() {
  printf '\n\033[1;32m$ %s\033[0m\n' "$UP $*"
  $UP "$@" > "$STATE/out" 2>&1
  sed -e '/^$/d' -e '/^Check it/d' -e '/head-object/d' "$STATE/out"
  KEY="$(sed -n 's/^Ticket for key \([^ ]*\).*/\1/p' "$STATE/out")"
}

# Newest uploaded file in a bucket (keys start with the year; alerts/ is skipped). "None" if empty.
latest() {
  aws s3api list-objects-v2 --bucket "$1" --prefix 20 \
    --query 'sort_by(Contents || `[]`, &LastModified)[-1].Key' --output text 2>/dev/null
}
count() { aws s3 ls "s3://$1" --recursive 2>/dev/null | wc -l; }

# Wait until the clock is between second 8 and second $1, so the cron scanner does not interfere.
quiet_moment() {
  local s; s=$((10#$(date +%S)))
  if [ "$s" -lt 8 ]; then sleep $((8 - s)); elif [ "$s" -gt "$1" ]; then
    note "waiting for the next minute, so the automatic scanner does not interfere"; sleep $((68 - s)); fi
}

# Follow one browser upload: waiting room, then the destination bucket.
follow() {
  local dest="$1" before key="" now i
  before="$(latest "$dest")"
  note "waiting for an upload from the browser..."
  for i in $(seq 180); do
    key="$(latest "$WAITING")"; [ "$key" != None ] && [ -n "$key" ] && break
    now="$(latest "$dest")"; [ "$now" != "$before" ] && break
    key=""; sleep 1
  done
  if [ -n "$key" ] && [ "$key" != None ]; then
    note "the file is in the waiting room"
    run "aws s3 ls s3://$WAITING --recursive"
    run "aws s3api head-object --bucket $WAITING --key $key --query Metadata"
  else
    note "the scanner was faster than this window; the file has already been moved"
  fi
  note "waiting for the scanner (cron, once a minute)..."
  for i in $(seq 120); do
    now="$(latest "$dest")"; [ "$now" != "$before" ] && break; sleep 1
  done
  [ "$now" = "$before" ] && { note "nothing new arrived in $dest. Was the right file uploaded?"; exit 1; }
  KEY="$now"
  run "aws s3 ls s3://$dest/$KEY --recursive"
  sleep 2
  run "aws s3 ls s3://$WAITING --recursive"
  note "empty: the file is no longer in the waiting room"
  run "aws s3api head-object --bucket $dest --key $KEY --query Metadata"
}

wait_pending_empty() {
  local i
  for i in $(seq 200); do
    [ "$(count "$DIRTY/alerts/pending/")" = 0 ] && [ "$(count "$WAITING")" = 0 ] && return 0; sleep 1
  done
  note "alerts are still pending; check: sudo tail $LOG"; return 1
}

ok()  { printf '  \033[32mOK\033[0m    %s\n' "$*"; }
bad() { printf '  \033[31mFIX\033[0m   %s\n' "$*"; BAD=1; }
is()  { local text="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$text"; else bad "$text"; fi; }
ssh_closed() { ! systemctl is-active -q ssh.service && ! systemctl is-active -q ssh.socket && ! ss -Htln | awk '{print $4}' | grep -q ':22$'; }
no_ufw_22()  { sudo ufw status | grep -q 'Status: active' && ! sudo ufw status | grep -qE '^22(/tcp)? '; }
webapp_blocked() { ! sudo -u webapp test -r /etc/bloodtest/aws/credentials && ! sudo -u webapp test -r /etc/bloodtest/notifier.ini; }
cron_alive() { [ -n "$(sudo find "$LOG" -mmin -2 2>/dev/null)" ]; }
has_policy() { aws s3api get-bucket-policy --bucket "$1" >/dev/null 2>&1; }

check() {
  BAD=0
  title "CHECK (not for the video)"
  is "SSH is closed (service, socket, port 22)" ssh_closed
  is "firewall is on, no rule for port 22" no_ufw_22
  is "services are active" systemctl is-active -q bloodtest-issuer bloodtest-webapp nginx
  is "scanner ran in the last 2 minutes (cron)" cron_alive
  is "AWS keys work (nothing is printed)" aws sts get-caller-identity
  is "email settings file exists" sudo test -f /etc/bloodtest/notifier.ini
  is "webapp user cannot read the secrets" webapp_blocked
  [ -f test_files/corrupt.pdf ] || python3 tests/make_test_pdfs.py >/dev/null
  is "test files exist" test -f test_files/corrupt.pdf
  is "waiting room is empty" test "$(count "$WAITING")" = 0
  is "no alerts are pending" test "$(count "$DIRTY/alerts/pending/")" = 0
  if has_policy "$CLEAN" && has_policy "$WAITING"; then echo "  NOTE  bucket policies exist: record scene 12"
  else echo "  NOTE  no bucket policies: skip scene 12, and say so in part 3 of the video"; fi
  if [ "$BAD" = 0 ]; then echo; echo "Ready to record."; else echo; echo "Fix the lines marked FIX first."; return 1; fi
}

scene1() { title "SCENE 1: a valid file reaches the clean bucket"; follow "$CLEAN"; }

scene2() {
  title "SCENE 2: a suspicious file goes to dirty, with an alert"
  follow "$DIRTY"
  note "waiting for the alert email..."
  wait_pending_empty
  run "aws s3 cp s3://$DIRTY/alerts/sent/$KEY.json -"; echo
  note "now show the email"
}

scene3() {
  title "SCENE 3: uploads that break the rules are rejected by S3"
  note "no ticket at all"
  run "curl -s -o /dev/null -w 'HTTP %{http_code}\n' -T test_files/valid.pdf https://$WAITING.s3.$REGION.amazonaws.com/no-ticket.pdf"
  note "expired ticket"
  upload test_files/valid.pdf --expires 5 --wait 10
  note "changed file name (key)"
  upload test_files/valid.pdf --tamper key
  note "changed content type"
  upload test_files/valid.pdf --tamper type
  note "6 MB file with a ticket that allows up to 5 MB"
  upload test_files/big.pdf --declared-size 2000000
}

scene4() {
  title "SCENE 4: three bad files with a valid ticket"
  : > "$STATE/keys"
  local args
  for args in "test_files/notpdf.pdf" "test_files/valid.pdf --wrong-sha" "test_files/corrupt.pdf"; do
    upload $args
    echo "$KEY" >> "$STATE/keys"
  done
  note "all three were accepted by S3 (201). The scanner decides now; results in scene 7."
}

scene5() {
  title "SCENE 5: HTTPS only, and a limit on ticket requests"
  local jar="$STATE/cookies"; rm -f "$jar"
  run "curl -sI http://localhost/ | grep -iE '^(HTTP|Location)'"
  run "curl -skI https://localhost/ | grep -iE '^(HTTP|Strict)'"
  note "8 ticket requests in a row from one user (limit: 5 per minute)"
  curl -sk -c "$jar" -o /dev/null -H 'Content-Type: application/json' -d '{"user_id":"lab-user-3"}' https://localhost/login
  local body; body="{\"size\":4000,\"content_type\":\"application/pdf\",\"sha256\":\"$(printf 'a%.0s' $(seq 64))\"}"
  printf '\n\033[1;32m$ for i in 1..8: POST https://localhost/api/ticket\033[0m\n'
  local i
  for i in 1 2 3 4 5 6 7 8; do
    curl -sk -b "$jar" -o /dev/null -w "request $i: HTTP %{http_code}\n" -H 'Content-Type: application/json' -d "$body" https://localhost/api/ticket
  done
  rm -f "$jar"
}

scene6() {
  title "SCENE 6: the server itself - no SSH, separate users"
  run "systemctl is-enabled ssh.service ssh.socket"
  run "sudo ss -tln"
  run "sudo ufw status"
  run "ps -eo user:12,args | grep '[g]unicorn'"
  run "sudo ls -l /run/bloodtest-issuer/"
  if webapp_blocked; then
    run "sudo -u webapp cat /etc/bloodtest/aws/credentials"
    run "sudo -u webapp cat /etc/bloodtest/notifier.ini"
  else
    note "STOP RECORDING: the webapp user can read the secrets. Re-run deploy/setup_server.sh"; exit 1
  fi
}

scene7() {
  title "SCENE 7: what the scanner decided about the files of scene 4"
  [ -s "$STATE/keys" ] || { note "run scene 4 first"; exit 1; }
  local last i; last="$(tail -1 "$STATE/keys")"
  note "the damaged file gets 3 attempts, one per minute..."
  for i in $(seq 100); do sudo grep -qF "$last: dirty" "$LOG" && break; sleep 3; done
  run "sudo grep -F -f $STATE/keys $LOG"
}

scene8() {
  title "SCENE 8: two scanners at once, and a crash in the middle"
  quiet_moment 40
  run "$SCAN $SCANNER & $SCAN $SCANNER; wait"
  quiet_moment 25
  note "the scanner is stopped right after copying a file"
  upload test_files/valid.pdf
  local key="$KEY" i
  run "$SCAN SCANNER_CRASH_AFTER_COPY=1 $SCANNER"
  note "the file is now in both buckets"
  run "aws s3 ls s3://$WAITING/$key; aws s3 ls s3://$CLEAN/$key"
  note "waiting for the next automatic run to finish the job..."
  for i in $(seq 120); do [ "$(count "$WAITING")" = 0 ] && break; sleep 1; done
  run "aws s3 ls s3://$WAITING --recursive; aws s3 ls s3://$CLEAN/$key"
  note "one copy in clean, nothing left in the waiting room"
}

scene9() {
  title "SCENE 9: the email service is down, and no alert is lost"
  local ini=/var/lib/bloodtest/broken.ini
  # Made-up settings with a server that does not exist. The real file is not read or changed.
  printf '[smtp]\nhost = smtp.invalid.example\nport = 465\nusername = x\npassword = x\nfrom = x@invalid.example\n[mail]\nrecipients = x@invalid.example\n' \
    | sudo -u s3backend tee "$ini" >/dev/null
  quiet_moment 25
  upload test_files/sig26.pdf
  run "$SCAN NOTIFIER_CONFIG=$ini $SCANNER"
  run "aws s3 ls s3://$DIRTY/alerts/pending/ --recursive"
  note "the alert is kept in S3. Waiting for the next run, with the real settings..."
  wait_pending_empty
  sudo rm -f "$ini"
  run "aws s3 ls s3://$DIRTY/alerts/pending/ --recursive"
  sleep 2
  run "sudo grep 'digest sent' $LOG | tail -1"
}

scene10() {
  title "SCENE 10: 50 suspicious files, one email"
  quiet_moment 15
  printf '\n\033[1;32m$ upload sig26.pdf 50 times, each with its own ticket\033[0m\n'
  python3 - <<'PY' || exit 1
import hashlib, sys
sys.path[:0] = ["backend"]
import requests
from issuer import make_ticket
data = open("test_files/sig26.pdf", "rb").read()
sha, s, done = hashlib.sha256(data).hexdigest(), requests.Session(), 0
for i in range(50):
    t = make_ticket("lab-user-2", len(data), "application/pdf", sha)
    r = s.post(t["url"], data=t["fields"], files={"file": ("sig26.pdf", data, "application/pdf")}, timeout=60)
    done += r.status_code == 201
print(f"{done} of 50 uploads accepted")
PY
  note "waiting for the scanner and the email..."
  sleep 5; wait_pending_empty; sleep 2
  run "sudo grep 'digest sent' $LOG | tail -1"
}

scene11() {
  title "SCENE 11: a bucket cannot be made public by mistake"
  # Block Public Access rejects this policy. It names an empty prefix, so no real file is involved.
  cat > "$STATE/public.json" <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":"*","Action":"s3:GetObject","Resource":"arn:aws:s3:::$CLEAN/public-demo/*"}]}
JSON
  run "cat $STATE/public.json"
  rm -f "$STATE/before.json"
  has_policy "$CLEAN" && aws s3api get-bucket-policy --bucket "$CLEAN" --query Policy --output text > "$STATE/before.json"
  if run "aws s3api put-bucket-policy --bucket $CLEAN --policy file://$STATE/public.json"; then
    # Must not happen. Put things back at once.
    if [ -s "$STATE/before.json" ]; then aws s3api put-bucket-policy --bucket "$CLEAN" --policy "file://$STATE/before.json"
    else aws s3api delete-bucket-policy --bucket "$CLEAN"; fi
    note "STOP: the policy was accepted, so Block Public Access is off on $CLEAN. It was undone; turn Block Public Access on"
  fi
}

scene12() {
  title "SCENE 12: the server cannot read clean files, and S3 refuses plain HTTP"
  has_policy "$CLEAN" && has_policy "$WAITING" || { note "bucket policies are not applied yet; skip this scene"; exit 1; }
  local key; key="$(latest "$CLEAN")"
  run "aws s3 cp s3://$CLEAN/$key /tmp/clean-copy.pdf"
  rm -f /tmp/clean-copy.pdf
  run "aws s3 ls s3://$WAITING --endpoint-url http://s3.$REGION.amazonaws.com"
}

[ "$(id -u)" -ne 0 ] || { echo "run as your normal user, without sudo"; exit 1; }
case "${1:-}" in
  check) sudo -v && check ;;
  [1-9]|1[0-2]) clear 2>/dev/null; sudo -v && "scene$1" ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
