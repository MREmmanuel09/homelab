#!/usr/bin/env bash
# Sanitization gate: fails if private data leaks into the tree.
# Usage: scripts/check-sanitization.sh
set -uo pipefail
cd "$(dirname "$0")/.."

# Public hostname allowed on purpose (web demo).
ALLOWED_TS="darkhomelab.tail01138b.ts.net"
TAILNET="${ALLOWED_TS#*.}"; TAILNET="${TAILNET%%.*}"

# Optional allowlist: one extended regex per line (comments start with '#').
# Matching output lines are ignored, e.g. Docker-internal subnets.
ALLOW_FILE=".sanitization-allow"
allow=()
if [ -f "$ALLOW_FILE" ]; then
	mapfile -t allow < <(grep -vE '^[[:space:]]*(#|$)' "$ALLOW_FILE")
fi

fail=0
note() { echo "✗ $1"; fail=1; }

mapfile -d '' files < <(find . -type f -not -path './.git/*' -print0 | sort -z)

filter() { # drop lines matching the optional allowlist
	if [ "${#allow[@]}" -eq 0 ]; then
		cat
		return
	fi
	local line re
	while IFS= read -r line; do
		for re in "${allow[@]}"; do
			if printf '%s\n' "$line" | grep -qE -- "$re"; then
				continue 2
			fi
		done
		printf '%s\n' "$line"
	done
}

check() { # <label> <regex> [post-filter command...]
	local label="$1" re="$2" hits
	shift 2
	hits=$(grep -nEI -- "$re" "${files[@]}" 2>/dev/null | filter || true)
	if [ $# -gt 0 ]; then
		hits=$(printf '%s\n' "$hits" | "$@" || true)
	fi
	if [ -n "$hits" ]; then
		note "$label"
		printf '%s\n' "$hits"
	fi
}

# Private IPs (RFC1918), including wildcard forms (last octets as x).
# Documentation ranges (192.0.2.x, 198.51.100.x, 203.0.113.x) are allowed.
check "private IP 10.x" '(^|[^0-9.])10\.[0-9x]{1,3}\.[0-9x]{1,3}\.[0-9x]{1,3}([^0-9]|$)'
check "private IP 192.168/16" '(^|[^0-9.])192\.168\.[0-9x]{1,3}(\.[0-9x]{1,3})?([^0-9]|$)'
check "private IP 172.16-31.x" '(^|[^0-9.])172\.(1[6-9]|2[0-9]|3[01])\.[0-9x]{1,3}\.[0-9x]{1,3}([^0-9]|$)'
check "Tailscale CGNAT 100.64/10" '(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}([^0-9]|$)'

# Real MACs (documentation placeholders are allowed).
check "real-looking MAC" '(^|[^0-9a-fA-F])([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}([^0-9a-fA-F]|$)' \
	grep -viE 'aa:bb:cc:44:55:66|dd:ee:ff'

# Tailscale hostnames: only the public demo host is allowed.
ts_hits=$(grep -oHIn -- '[A-Za-z0-9][A-Za-z0-9.-]*\.ts\.net' "${files[@]}" 2>/dev/null \
	| awk -F: -v ok="$ALLOWED_TS" '$NF != ok' || true)
if [ -n "$ts_hits" ]; then
	note "ts.net hostname not allowed"
	printf '%s\n' "$ts_hits"
fi

# The tailnet name may only appear inside the allowed hostname.
tailnet_hits=$(grep -nEI -- "$TAILNET" "${files[@]}" 2>/dev/null \
	| sed "s/$ALLOWED_TS//g" | grep "$TAILNET" || true)
if [ -n "$tailnet_hits" ]; then
	note "tailnet name outside the allowed hostname"
	printf '%s\n' "$tailnet_hits"
fi

# Personal emails / PII.
check "personal email" '@(gmail|hotmail|outlook|yahoo|icloud|proton(mail)?)\.'

# Secrets.
check "private key" '-----BEGIN [A-Z ]*PRIVATE KEY'
check "GitHub token" 'ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}'
check "API key (sk-)" 'sk-[A-Za-z0-9]{20,}'
check "Slack token" 'xox[baprs]-[A-Za-z0-9-]{10,}'
check "JWT" 'eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}'

# Forbidden files.
forbidden=$(find . -type f \( -name '.env' -o -name '.env.*' -o -name '*.pem' \
	-o -name '*.key' -o -name '*.p12' -o -name '*.pfx' -o -name '*.db' \
	-o -name '*.sqlite*' -o -name '*wpa_supplicant*' -o -name 'id_*' \
	-o -name '.private-values.json' \) -not -path './.git/*' -not -name '.env.example')
if [ -n "$forbidden" ]; then
	note "forbidden file"
	echo "$forbidden"
fi

if [ "$fail" -eq 0 ]; then
	echo "✓ Saneado OK"
else
	echo "✗ Gate failed: do not publish"
	exit 1
fi
