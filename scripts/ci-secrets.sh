#!/bin/zsh
# Store the Cloudflare credentials the Website and Release workflows need as
# GitHub Actions secrets: CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID, read
# from the environment or ~/.env (same names SyncBackend uses). Nothing is
# printed and nothing is left on disk. Re-run any time to rotate.
#
# Signing secrets are set by scripts/developer-id-setup.sh secrets (Developer ID
# + notary key). The self-signed development key cannot be exported: it was
# created non-extractable, so until Developer ID is set up releases are built
# on this Mac by scripts/tag-release.sh.
set -euo pipefail
umask 077

repo=${0:A:h:h}
die() { print -u2 -- "ci-secrets: $*"; exit 1; }
step() { print -P -- "%B==> $*%b"; }

command -v gh >/dev/null || die "install the GitHub CLI (brew install gh) and run gh auth login"
gh auth status >/dev/null 2>&1 || die "run gh auth login first"
cd "$repo"
tmp=$(mktemp -d -t rota-ci-secrets)
trap 'rm -rf "$tmp"' EXIT

step "Setting Cloudflare secrets from ~/.env"
# Parse ~/.env without sourcing it; accept the same fallback names as website/scripts/cloudflare.mjs.
python3 -I - "$HOME/.env" "$tmp/cf" <<'PY'
import os, sys
path, out = sys.argv[1], sys.argv[2]
values = {}
if os.path.exists(path):
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip().removeprefix("export ").strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key] = value
token = os.environ.get("CLOUDFLARE_API_TOKEN") or values.get("CLOUDFLARE_API_TOKEN") or values.get("CF_API_TOKEN_ACCOUNT") or values.get("CF_API_TOKEN_USER")
account = os.environ.get("CLOUDFLARE_ACCOUNT_ID") or values.get("CLOUDFLARE_ACCOUNT_ID") or values.get("CF_ACCOUNT_ID")
if not token or not account:
    sys.exit("ci-secrets: CLOUDFLARE_API_TOKEN / CLOUDFLARE_ACCOUNT_ID (or CF_* equivalents) not found in ~/.env")
os.makedirs(out, mode=0o700)
with open(os.path.join(out, "token"), "w") as f: f.write(token)
with open(os.path.join(out, "account"), "w") as f: f.write(account)
PY
gh secret set CLOUDFLARE_API_TOKEN < "$tmp/cf/token"
gh secret set CLOUDFLARE_ACCOUNT_ID < "$tmp/cf/account"

step "Secrets now set on $(gh repo view --json nameWithOwner -q .nameWithOwner)"
gh secret list
