#!/bin/bash
# User data: runs once, at the first boot of every VM the auto scaling group launches.
set -euo pipefail

dnf install -y nginx

# Ask the instance metadata service (IMDSv2) which VM this is
TOKEN=$(curl -s -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/instance-id)

cat > /usr/share/nginx/html/index.html <<EOF
<!doctype html>
<html>
<head><title>HW4 prod</title></head>
<body>
  <h1>HW4 - PROD</h1>
  <p>Served by instance <b>$INSTANCE_ID</b>, provisioned at $(date -u +"%Y-%m-%d %H:%M UTC").</p>
</body>
</html>
EOF

systemctl enable --now nginx
