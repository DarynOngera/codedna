#!/usr/bin/env bash
set -euo pipefail

# Certbot calls deploy hooks only after a certificate was renewed.
nginx -t
systemctl reload nginx
