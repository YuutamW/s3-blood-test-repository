#!/bin/bash
# Checks which S3 actions the course user may perform. Uses two temporary buckets and deletes them at the end.
R=il-central-1
B=a2g13-probe
L=a2g13-probe-lock
t() { local name=$1; shift
  if out=$("$@" 2>&1); then echo "OK      $name"
  else echo "FAILED  $name: $(echo "$out" | grep -o '([A-Za-z]*)' | head -1)"; fi; }

echo "== regular bucket =="
t create-bucket          aws s3 mb s3://$B
t versioning             aws s3api put-bucket-versioning --bucket $B --versioning-configuration Status=Enabled
t public-access-block    aws s3api put-public-access-block --bucket $B --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
t encryption             aws s3api put-bucket-encryption --bucket $B --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
t lifecycle              aws s3api put-bucket-lifecycle-configuration --bucket $B --lifecycle-configuration '{"Rules":[{"ID":"abort","Status":"Enabled","Filter":{},"AbortIncompleteMultipartUpload":{"DaysAfterInitiation":1}}]}'
t cors                   aws s3api put-bucket-cors --bucket $B --cors-configuration '{"CORSRules":[{"AllowedOrigins":["https://example.com"],"AllowedMethods":["POST"],"AllowedHeaders":["*"]}]}'
t put-policy             aws s3api put-bucket-policy --bucket $B --policy "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Sid\":\"HttpsOnly\",\"Effect\":\"Deny\",\"Principal\":\"*\",\"Action\":\"s3:*\",\"Resource\":[\"arn:aws:s3:::$B\",\"arn:aws:s3:::$B/*\"],\"Condition\":{\"Bool\":{\"aws:SecureTransport\":\"false\"}}}]}"
t get-policy             aws s3api get-bucket-policy --bucket $B
t delete-policy          aws s3api delete-bucket-policy --bucket $B
t logging                aws s3api put-bucket-logging --bucket $B --bucket-logging-status "{\"LoggingEnabled\":{\"TargetBucket\":\"$B\",\"TargetPrefix\":\"logs/\"}}"
echo hello > /tmp/probe.txt
t put-object             aws s3api put-object --bucket $B --key t.txt --body /tmp/probe.txt
t object-tagging         aws s3api put-object-tagging --bucket $B --key t.txt --tagging 'TagSet=[{Key=scan-attempts,Value=1}]'
t get-object             aws s3api get-object --bucket $B --key t.txt /tmp/probe-out.txt
t copy-object            aws s3api copy-object --bucket $B --key t2.txt --copy-source $B/t.txt
t list-versions          aws s3api list-object-versions --bucket $B
t delete-object          aws s3api delete-object --bucket $B --key t2.txt

echo "== Object Lock bucket =="
t create-lock-bucket     aws s3api create-bucket --bucket $L --object-lock-enabled-for-bucket --create-bucket-configuration LocationConstraint=$R
VID=$(aws s3api put-object --bucket $L --key t.txt --body /tmp/probe.txt --query VersionId --output text 2>/dev/null)
echo "        (object in lock bucket: ${VID:-upload failed})"
t legal-hold-on          aws s3api put-object-legal-hold --bucket $L --key t.txt --legal-hold Status=ON
t legal-hold-off         aws s3api put-object-legal-hold --bucket $L --key t.txt --legal-hold Status=OFF
t delete-version         aws s3api delete-object --bucket $L --key t.txt --version-id "$VID"
t lock-config            aws s3api put-object-lock-configuration --bucket $L --object-lock-configuration '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"GOVERNANCE","Days":1}}}'

echo "== cleanup =="
for b in $B $L; do
  aws s3api list-object-versions --bucket $b --query '[Versions,DeleteMarkers][][Key,VersionId]' --output text 2>/dev/null |
  while read -r k v; do [ -n "$v" ] && aws s3api delete-object --bucket $b --key "$k" --version-id "$v" >/dev/null; done
  t "remove $b" aws s3 rb s3://$b
done
rm -f /tmp/probe.txt /tmp/probe-out.txt
