#!/usr/bin/env bash
# bootstrap-ca.sh - stand up the homelab private step-ca on the Pi-hole host.
#
#   sudo bash bootstrap-ca.sh [--force]
#
# Idempotent ceremony behind `just ca`:
#   1. clock/NTP sanity plus arm64/apt checks
#   2. install step-cli and step-ca from pinned GitHub release tarballs
#   3. create the step-ca system user and the STEPPATH tree
#   4. generate the key password (never printed) and initialise root+intermediate
#   5. add an ACME provisioner with a 90-day leaf lifetime
#   6. install a systemd unit and start the CA
#   7. publish ca.home.arpa through Pi-hole, open 9000/tcp if a firewall is active
#   8. export the public root to ~/homelab-ca-root.crt, which `just ca` scp's
#      into ca/root.crt
#
# Re-running re-checks the unit, DNS record and root export. An existing CA,
# password file or a unit this script did not write is never overwritten.
# Version-specific step-cli/step-ca flags are probed with --help at runtime;
# see the FALLBACK comments for the older-release path.

set -euo pipefail

# --- configuration (override from the environment if needed) -----------------
CA_HOST="${CA_HOST:-ca.home.arpa}"
CA_NAME="${CA_NAME:-${CA_HOST}}"
CA_PORT="${CA_PORT:-9000}"
STEPPATH_DIR="${STEPPATH_DIR:-/etc/step-ca}"
PASSWORD_FILE="${PASSWORD_FILE:-${STEPPATH_DIR}/secrets/password}"
PI_IP="${PI_IP:-192.168.1.223}"
LEAF_DURATION="${LEAF_DURATION:-2160h}"    # 90 days
CA_USER="${CA_USER:-step-ca}"
CA_GROUP="${CA_GROUP:-step-ca}"
CA_HOME="${CA_HOME:-/var/lib/step-ca}"
STEP_CLI_VERSION="${STEP_CLI_VERSION:-}"  # empty: latest GitHub release
STEP_CA_VERSION="${STEP_CA_VERSION:-}"    # empty: latest GitHub release
UNIT_FILE="${UNIT_FILE:-/etc/systemd/system/step-ca.service}"
EXPORT_USER="${EXPORT_USER:-manoj}"
EXPORT_PATH="${EXPORT_PATH:-/home/${EXPORT_USER}/homelab-ca-root.crt}"

STEP_BIN="/usr/local/bin/step"
STEP_CA_BIN="/usr/local/bin/step-ca"
CONFIG_FILE="${STEPPATH_DIR}/config/ca.json"
ROOT_CERT="${STEPPATH_DIR}/certs/root_ca.crt"
CA_URL="https://${CA_HOST}:${CA_PORT}"
CA_ENTRY="${PI_IP} ${CA_HOST}"
UNIT_MARKER="# Managed by bootstrap-ca.sh (homelab-ca)"
RESOLVER="127.0.0.1:53"

FORCE=0
CA_STOPPED=0
PIHOLE_FTL_BIN=""

# --- helpers -----------------------------------------------------------------
log() { printf '[ca] %s\n' "$*"; }
warn() { printf '[ca] warning: %s\n' "$*" >&2; }
die() {
	printf '[ca] error: %s\n' "$*" >&2
	exit 1
}

usage() {
	cat <<EOF
usage: sudo bash $0 [--force]

  --force   re-download the step-cli and step-ca binaries even if present

Environment overrides: CA_HOST ($CA_HOST), CA_NAME ($CA_NAME),
CA_PORT ($CA_PORT), PI_IP ($PI_IP), STEPPATH_DIR ($STEPPATH_DIR),
PASSWORD_FILE ($PASSWORD_FILE), LEAF_DURATION ($LEAF_DURATION),
STEP_CLI_VERSION (${STEP_CLI_VERSION:-latest}), STEP_CA_VERSION
(${STEP_CA_VERSION:-latest}), EXPORT_USER ($EXPORT_USER),
EXPORT_PATH ($EXPORT_PATH)
EOF
}

step_supports() {
	# step_supports <flag> <step subcommand...>
	local flag="$1"
	shift
	"$STEP_BIN" "$@" --help 2>&1 | grep -q -- "$flag"
}

as_ca_user() {
	runuser -u "$CA_USER" -- env HOME="$CA_HOME" STEPPATH="$STEPPATH_DIR" "$@"
}

# --- pre-flight --------------------------------------------------------------
check_clock() {
	log "checking the clock (a Pi has no RTC; bad time breaks ACME)"
	if command -v timedatectl >/dev/null 2>&1; then
		timedatectl set-ntp true 2>/dev/null ||
			warn "could not enable NTP via timedatectl; set the clock manually"
		local synced
		synced="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)"
		if [ "$synced" != "yes" ]; then
			warn "clock is not NTP-synchronised (NTPSynchronized=$synced); step-ca will issue not-yet-valid certs while it is wrong"
		else
			log "clock is NTP-synchronised"
		fi
	else
		warn "timedatectl not available; make sure NTP keeps the clock correct"
	fi
	local year
	year="$(date -u +%Y)"
	if [[ "$year" =~ ^[0-9]+$ ]] && [ "$year" -lt 2025 ]; then
		warn "system clock reads $year; fix NTP before relying on issuance"
	fi
}

check_platform() {
	local arch
	arch="$(uname -m)"
	case "$arch" in
		aarch64 | arm64) : ;;
		*) die "this script targets arm64 (the Pi); detected ${arch}" ;;
	esac
	command -v apt-get >/dev/null 2>&1 || die "apt-get not found; this script expects a Debian-based host"
	command -v runuser >/dev/null 2>&1 || die "runuser not found (util-linux); required to run step as ${CA_USER}"
	command -v systemctl >/dev/null 2>&1 || die "systemctl not found; this script expects systemd"
	PIHOLE_FTL_BIN="$(command -v pihole-FTL)" ||
		die "pihole-FTL not found; run this on the Pi-hole host"
}

ensure_deps() {
	local missing=() pkg
	for pkg in curl tar python3 openssl; do
		command -v "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
	done
	if ! dpkg-query -W -f='${Status}' ca-certificates 2>/dev/null | grep -q 'install ok installed'; then
		missing+=(ca-certificates)
	fi
	if [ "${#missing[@]}" -gt 0 ]; then
		log "installing missing dependencies: ${missing[*]}"
		apt-get update
		DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
	else
		log "build dependencies already present"
	fi
}

# --- binaries ----------------------------------------------------------------
github_latest_tag() {
	# github_latest_tag <owner/repo>
	local repo="$1" json="" tag="" pattern
	json="$(curl -fsSL --max-time 30 "https://api.github.com/repos/${repo}/releases/latest")" ||
		die "could not reach the GitHub API for ${repo}; pin STEP_CLI_VERSION/STEP_CA_VERSION and rerun"
	pattern='"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)"'
	if [[ "$json" =~ $pattern ]]; then
		tag="${BASH_REMATCH[1]}"
	fi
	[ -n "$tag" ] || die "no release tag for ${repo} (rate limited?); pin STEP_CLI_VERSION/STEP_CA_VERSION and rerun"
	printf '%s\n' "${tag#v}"
}

install_release_binary() {
	# install_release_binary <owner/repo> <asset-prefix> <version> <binary> <dest>
	local repo="$1" prefix="$2" version="$3" binary="$4" dest="$5"
	local asset url tmp found expected actual
	asset="${prefix}_linux_${version}_arm64.tar.gz"
	url="https://github.com/${repo}/releases/download/v${version}/${asset}"
	tmp="$(mktemp -d)"

	log "downloading ${asset}"
	if ! curl -fsSL --retry 3 --max-time 300 -o "${tmp}/${asset}" "$url"; then
		rm -rf "$tmp"
		die "download failed: $url"
	fi

	# Best-effort integrity check against the release's checksums.txt.
	if curl -fsSL --retry 3 --max-time 60 -o "${tmp}/checksums.txt" \
		"https://github.com/${repo}/releases/download/v${version}/checksums.txt" 2>/dev/null; then
		expected="$(awk -v f="$asset" '{ n = $2; sub(/^\*/, "", n); if (n == f) { print $1; exit } }' "${tmp}/checksums.txt")"
		if [ -n "$expected" ]; then
			actual="$(sha256sum "${tmp}/${asset}" | awk '{ print $1 }')"
			if [ "$actual" != "$expected" ]; then
				rm -rf "$tmp"
				die "checksum mismatch for ${asset}"
			fi
			log "checksum verified for ${asset}"
		else
			warn "no checksum entry for ${asset}; skipping verification"
		fi
	else
		warn "checksums.txt unavailable for ${repo} v${version}; skipping verification"
	fi

	tar -xzf "${tmp}/${asset}" -C "$tmp"
	found="$(find "$tmp" -type f -name "$binary" -perm -u+x -print -quit)"
	if [ -z "$found" ]; then
		rm -rf "$tmp"
		die "no ${binary} binary inside ${asset}"
	fi
	install -m 0755 "$found" "$dest"
	rm -rf "$tmp"
	log "installed ${dest} (${version})"
}

install_binaries() {
	local cli_version ca_version
	if [ "$FORCE" -eq 0 ] && [ -x "$STEP_BIN" ] && [ -x "$STEP_CA_BIN" ]; then
		log "step and step-ca already installed (use --force to reinstall)"
		return
	fi
	cli_version="${STEP_CLI_VERSION}"
	if [ -z "$cli_version" ]; then
		cli_version="$(github_latest_tag smallstep/cli)"
	fi
	ca_version="${STEP_CA_VERSION}"
	if [ -z "$ca_version" ]; then
		ca_version="$(github_latest_tag smallstep/certificates)"
	fi
	log "installing step-cli ${cli_version} and step-ca ${ca_version} for linux/arm64"
	if [ "$FORCE" -eq 1 ] || [ ! -x "$STEP_BIN" ]; then
		install_release_binary smallstep/cli step "$cli_version" step "$STEP_BIN"
	fi
	if [ "$FORCE" -eq 1 ] || [ ! -x "$STEP_CA_BIN" ]; then
		install_release_binary smallstep/certificates step-ca "$ca_version" step-ca "$STEP_CA_BIN"
	fi
}

# --- user, directories, password --------------------------------------------
ensure_user() {
	if ! getent group "$CA_GROUP" >/dev/null 2>&1; then
		log "creating system group ${CA_GROUP}"
		groupadd --system "$CA_GROUP"
	fi
	if id -u "$CA_USER" >/dev/null 2>&1; then
		log "user ${CA_USER} already exists"
	else
		log "creating system user ${CA_USER}"
		useradd --system --gid "$CA_GROUP" --home-dir "$CA_HOME" \
			--shell /usr/sbin/nologin --no-create-home "$CA_USER"
	fi
	install -d -m 0700 -o "$CA_USER" -g "$CA_GROUP" "$CA_HOME"
}

ensure_dirs() {
	install -d -m 0755 -o "$CA_USER" -g "$CA_GROUP" "$STEPPATH_DIR"
	install -d -m 0700 -o "$CA_USER" -g "$CA_GROUP" "${STEPPATH_DIR}/secrets"
}

ensure_password() {
	if [ -f "$PASSWORD_FILE" ]; then
		log "reusing the existing CA password file (contents never printed)"
	else
		log "generating the CA key password"
		(
			umask 077
			openssl rand -base64 32 >"$PASSWORD_FILE"
		)
	fi
	chown "$CA_USER:$CA_GROUP" "$PASSWORD_FILE"
	chmod 0400 "$PASSWORD_FILE"
}

# --- CA initialisation -------------------------------------------------------
init_ca() {
	if [ -f "$CONFIG_FILE" ]; then
		log "CA already initialised (${CONFIG_FILE}); skipping init"
		[ -f "$PASSWORD_FILE" ] ||
			die "the CA exists but ${PASSWORD_FILE} does not; refusing to invent a new password for an existing key. Restore the password used at init, or move ${STEPPATH_DIR} aside and rerun."
		return
	fi

	local -a args=(ca init --name "$CA_NAME" --dns "$CA_HOST" --dns "$PI_IP"
		--address ":${CA_PORT}" --provisioner admin)
	if step_supports --deployment-type ca init; then
		args+=(--deployment-type standalone)
	else
		warn "this step-cli has no ca init --deployment-type; using its default deployment type"
	fi
	if step_supports --with-ca-url ca init; then
		# --address :9000 leaves defaults.json without a usable host otherwise.
		args+=(--with-ca-url "$CA_URL")
	fi
	if step_supports --password-file ca init; then
		args+=(--password-file "$PASSWORD_FILE")
	else
		# FALLBACK: older step-cli prompts for the key password on the TTY.
		warn "this step-cli has no ca init --password-file; it will prompt. Enter the contents of ${PASSWORD_FILE} (readable as root only)."
	fi

	log "initialising the CA ${CA_NAME} for ${CA_HOST}:${CA_PORT} (listening on :${CA_PORT})"
	as_ca_user "$STEP_BIN" "${args[@]}"
}

# --- ca.json inspection and ACME provisioner --------------------------------
ca_state() {
	CONFIG_FILE="$CONFIG_FILE" LEAF_DURATION="$LEAF_DURATION" python3 -I - <<'PY'
import json
import os
import re
import sys

path = os.environ["CONFIG_FILE"]
want = os.environ.get("LEAF_DURATION", "2160h")

def parse_dur(value):
    if not value:
        return None
    units = {"h": 3600.0, "m": 60.0, "s": 1.0, "ms": 1e-3, "us": 1e-6, "µs": 1e-6, "ns": 1e-9}
    total = 0.0
    found = False
    for num, unit in re.findall(r"(\d+(?:\.\d+)?)(ms|us|µs|ns|h|m|s)", value):
        found = True
        total += float(num) * units[unit]
    return total if found else None

try:
    with open(path) as fh:
        cfg = json.load(fh)
except FileNotFoundError:
    print("exists=no")
    print("acme=no")
    print("dur=no")
    sys.exit(0)

authority = cfg.get("authority") or {}
provisioners = authority.get("provisioners") or []
acme = [p for p in provisioners if str(p.get("type", "")).upper() == "ACME"]

x509 = {}
if acme:
    claims = acme[0].get("claims") or {}
    # step-ca saves the legacy flat claims (defaultTLSCertDuration), while the
    # linkedca API uses x509.durations; accept both.
    x509 = ((claims.get("x509") or {}).get("durations") or {})
    if not x509:
        x509 = {"default": claims.get("defaultTLSCertDuration", ""),
                "max": claims.get("maxTLSCertDuration", "")}
    if not x509.get("default") and not x509.get("max"):
        options = acme[0].get("options") or {}
        x509 = {"default": options.get("defaultDuration", ""),
                "max": options.get("maxDuration", "")}

authority_claims = authority.get("claims") or {}
default = x509.get("default") or authority_claims.get("defaultTLSCertDuration") or ""
maximum = x509.get("max") or authority_claims.get("maxTLSCertDuration") or ""
want_s = parse_dur(want)

print("exists=yes")
print("acme=%s" % ("yes" if acme else "no"))
print("dur=%s" % ("yes" if want_s is not None and parse_dur(default) == want_s and parse_dur(maximum) == want_s else "no"))
print("default=%s" % default)
print("max=%s" % maximum)
PY
}

state_has() {
	# state_has "acme=yes"
	printf '%s\n' "$1" | grep -qx "$2"
}

stop_ca_if_running() {
	if [ "$CA_STOPPED" -eq 1 ]; then
		return
	fi
	# step-cli edits the local ca.json only when the CA is unreachable, so stop
	# the service to keep provisioner edits off the admin API (which would ask
	# for credentials) and to avoid a stale in-memory config.
	if systemctl is-active --quiet step-ca 2>/dev/null; then
		log "stopping step-ca while its configuration is edited"
		systemctl stop step-ca
		CA_STOPPED=1
	fi
}

ensure_acme_provisioner() {
	local state
	state="$(ca_state)"
	if state_has "$state" "acme=yes"; then
		log "ACME provisioner already configured"
		return
	fi

	stop_ca_if_running
	local -a args=(ca provisioner add acme --type ACME)
	local -a duration_flags=()
	local have_durations=1 flag
	for flag in --x509-min-dur --x509-default-dur --x509-max-dur; do
		if ! step_supports "$flag" ca provisioner add; then
			have_durations=0
		fi
	done
	if [ "$have_durations" -eq 1 ]; then
		duration_flags+=(--x509-min-dur 5m
			--x509-default-dur "$LEAF_DURATION"
			--x509-max-dur "$LEAF_DURATION")
	else
		# FALLBACK: older step-cli lacks the duration flags on add; the
		# durations are applied afterwards by ensure_leaf_duration.
		warn "this step-cli has no x509 duration flags on provisioner add"
	fi
	if step_supports --allow-renewal-after-expiry ca provisioner add; then
		duration_flags+=(--allow-renewal-after-expiry)
	else
		warn "this step-cli has no --allow-renewal-after-expiry"
	fi
	if step_supports --ca-config ca provisioner add; then
		args+=(--ca-config "$CONFIG_FILE")
	else
		# FALLBACK: STEPPATH is exported for as_ca_user, so step finds ca.json.
		warn "this step-cli has no provisioner --ca-config; relying on STEPPATH"
	fi

	log "adding the ACME provisioner"
	if ! as_ca_user "$STEP_BIN" "${args[@]}" "${duration_flags[@]}"; then
		warn "adding the ACME provisioner with duration flags failed; retrying without them"
		as_ca_user "$STEP_BIN" "${args[@]}"
	fi
	fix_permissions

	state="$(ca_state)"
	state_has "$state" "acme=yes" || die "the ACME provisioner is still missing from ${CONFIG_FILE}"
	log "ACME provisioner added"
}

patch_claims() {
	log "patching authority.claims in ${CONFIG_FILE}"
	CONFIG_FILE="$CONFIG_FILE" LEAF_DURATION="$LEAF_DURATION" python3 -I - <<'PY'
import json
import os
import tempfile

path = os.environ["CONFIG_FILE"]
duration = os.environ["LEAF_DURATION"]

with open(path) as fh:
    cfg = json.load(fh)

authority = cfg.setdefault("authority", {})
claims = authority.setdefault("claims", {})
claims["defaultTLSCertDuration"] = duration
claims["maxTLSCertDuration"] = duration
claims.setdefault("minTLSCertDuration", "5m")

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".ca.json.")
try:
    with os.fdopen(fd, "w") as fh:
        json.dump(cfg, fh, indent=2)
        fh.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
except BaseException:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    raise
PY
}

ensure_leaf_duration() {
	local state
	state="$(ca_state)"
	if state_has "$state" "dur=yes"; then
		log "leaf lifetime already ${LEAF_DURATION}"
		return
	fi

	stop_ca_if_running
	if step_supports --x509-default-dur ca provisioner update &&
		step_supports --x509-max-dur ca provisioner update; then
		local -a args=(ca provisioner update acme
			--x509-min-dur 5m
			--x509-default-dur "$LEAF_DURATION"
			--x509-max-dur "$LEAF_DURATION")
		if step_supports --allow-renewal-after-expiry ca provisioner update; then
			args+=(--allow-renewal-after-expiry)
		fi
		if step_supports --ca-config ca provisioner update; then
			args+=(--ca-config "$CONFIG_FILE")
		fi
		if as_ca_user "$STEP_BIN" "${args[@]}"; then
			fix_permissions
			state="$(ca_state)"
			if state_has "$state" "dur=yes"; then
				log "leaf lifetime set to ${LEAF_DURATION} on the ACME provisioner"
				return
			fi
			warn "provisioner update did not change the effective durations; patching ca.json"
		else
			warn "provisioner update failed; patching ca.json"
		fi
	else
		# FALLBACK: no duration flags on provisioner update in this version.
		warn "this step-cli has no x509 duration flags on provisioner update"
	fi

	patch_claims
	fix_permissions
	state="$(ca_state)"
	printf '[ca] %s\n' "$state"
	state_has "$state" "dur=yes" || die "could not set the leaf lifetime to ${LEAF_DURATION}"
	log "leaf lifetime set to ${LEAF_DURATION} in the authority claims"
}

fix_permissions() {
	chown -R "$CA_USER:$CA_GROUP" "$STEPPATH_DIR"
	chmod 0755 "$STEPPATH_DIR"
	# certs/ and the root+intermediate certificates are public; the key
	# material in secrets/ and db/ is not.
	if [ -d "${STEPPATH_DIR}/certs" ]; then
		chmod 0755 "${STEPPATH_DIR}/certs"
		find "${STEPPATH_DIR}/certs" -type f -name '*.crt' -exec chmod 0644 {} +
	fi
	if [ -d "${STEPPATH_DIR}/secrets" ]; then
		chmod 0700 "${STEPPATH_DIR}/secrets"
	fi
	if [ -d "${STEPPATH_DIR}/db" ]; then
		chmod 0700 "${STEPPATH_DIR}/db"
	fi
	if [ -f "$PASSWORD_FILE" ]; then
		chown "$CA_USER:$CA_GROUP" "$PASSWORD_FILE"
		chmod 0400 "$PASSWORD_FILE"
	fi
}

# --- systemd -----------------------------------------------------------------
install_unit() {
	if [ -f "$UNIT_FILE" ] && ! grep -qF "$UNIT_MARKER" "$UNIT_FILE"; then
		die "${UNIT_FILE} exists but was not written by this script; move it aside and rerun so it is not clobbered"
	fi
	log "installing ${UNIT_FILE}"
	cat >"$UNIT_FILE" <<UNIT
${UNIT_MARKER}
[Unit]
Description=step-ca private certificate authority (${CA_HOST})
Documentation=https://smallstep.com/docs/step-ca/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${CA_USER}
Group=${CA_GROUP}
Environment=STEPPATH=${STEPPATH_DIR}
ExecStart=${STEP_CA_BIN} ${CONFIG_FILE} --password-file ${PASSWORD_FILE} --resolver=${RESOLVER}
Restart=on-failure
RestartSec=5s
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
UNIT
	chmod 0644 "$UNIT_FILE"
	systemctl daemon-reload
}

start_service() {
	log "enabling and starting step-ca"
	systemctl enable step-ca >/dev/null
	# restart, not `enable --now`: a rerun must pick up an edited ca.json.
	if ! systemctl restart step-ca; then
		journalctl -u step-ca -n 30 --no-pager >&2 || true
		die "step-ca failed to start"
	fi
}

wait_for_health() {
	local output="" attempt ok=0
	for attempt in $(seq 1 20); do
		if output="$(curl -ksf --max-time 3 "https://127.0.0.1:${CA_PORT}/health" 2>/dev/null)"; then
			ok=1
			break
		fi
		if output="$(curl -ksf --max-time 3 "https://${PI_IP}:${CA_PORT}/health" 2>/dev/null)"; then
			ok=1
			break
		fi
		sleep 1
	done
	if [ "$ok" -ne 1 ]; then
		journalctl -u step-ca -n 30 --no-pager >&2 || true
		die "step-ca did not answer /health after 20 seconds"
	fi
	log "health endpoint: ${output}"

	if "$STEP_BIN" ca health --ca-url "$CA_URL" --root "$ROOT_CERT" >/dev/null 2>&1; then
		log "step ca health: $("$STEP_BIN" ca health --ca-url "$CA_URL" --root "$ROOT_CERT" 2>&1)"
	else
		warn "step ca health via ${CA_URL} failed (does ${CA_HOST} resolve here?); the CA itself is answering"
	fi

	local directory_code
	directory_code="$(curl -ks -o /dev/null -w '%{http_code}' "${CA_URL}/acme/acme/directory" || true)"
	if [ "$directory_code" = "200" ]; then
		log "ACME directory reachable at ${CA_URL}/acme/acme/directory"
	else
		warn "ACME directory returned HTTP ${directory_code} at ${CA_URL}/acme/acme/directory"
	fi
}

# --- DNS and firewall --------------------------------------------------------
ensure_dns_record() {
	local current updated readback host_re
	current="$("$PIHOLE_FTL_BIN" --config dns.hosts 2>/dev/null)" ||
		die "could not read dns.hosts with pihole-FTL --config"

	host_re="${CA_HOST//./\\.}"
	if printf '%s' "$current" | grep -Eq "(^|[^[:alnum:].-])${host_re}([^[:alnum:].-]|$)"; then
		log "dns.hosts already contains ${CA_HOST}; leaving it untouched"
		return
	fi

	if command -v python3 >/dev/null 2>&1; then
		# Parse the getter defensively: quoted entries when present, otherwise a
		# single bracketed or bare line. Preserve every existing entry verbatim.
		updated="$(CURRENT="$current" CA_ENTRY="$CA_ENTRY" CA_HOST="$CA_HOST" python3 -I - <<'PY'
import json
import os
import re

raw = os.environ.get("CURRENT", "")
entry = os.environ["CA_ENTRY"]
host = os.environ["CA_HOST"]
text = raw.strip()

if not text or text in ("[]", "[ ]", "''", '""'):
    entries = []
elif '"' in text:
    entries = re.findall(r'"([^"]*)"', text)
elif "'" in text:
    entries = re.findall(r"'([^']*)'", text)
else:
    # The getter prints `[ line, line ]` (one comma-separated line) while a
    # hosts file is one entry per line. Both separators are safe: a hosts-file
    # line never contains a comma.
    body = text
    if body.startswith("[") and body.endswith("]"):
        body = body[1:-1]
    entries = [part.strip() for part in re.split(r",|\n", body) if part.strip()]

entries = [e.strip() for e in entries if e.strip()]

def has_host(candidate):
    return any(token.rstrip(".") == host for token in candidate.split())

if not any(has_host(e) for e in entries):
    entries.append(entry)

print(json.dumps(entries))
PY
)"
	else
		# FALLBACK: without python3 only an empty hosts list is written safely;
		# never drop an existing entry to add ours.
		if [ -n "$(printf '%s' "$current" | tr -d "[] \t\n")" ]; then
			die "python3 is missing and dns.hosts is not empty; add '${CA_ENTRY}' manually with pihole-FTL --config dns.hosts"
		fi
		updated="[\"${CA_ENTRY}\"]"
	fi

	log "writing dns.hosts = ${updated}"
	"$PIHOLE_FTL_BIN" --config dns.hosts "$updated" ||
		die "pihole-FTL rejected the new dns.hosts value: ${updated}"

	# dnsmasq may still answer from the wildcard cache, so reload before the
	# probe below; otherwise a fresh record looks absent and HTTP-01 fails later.
	if command -v pihole >/dev/null 2>&1; then
		pihole reloaddns >/dev/null 2>&1 ||
			warn "could not reload Pi-hole's resolver; restart dnsmasq if ${CA_HOST} still resolves to the wildcard host"
	fi

	readback="$("$PIHOLE_FTL_BIN" --config dns.hosts 2>/dev/null)" ||
		die "could not read dns.hosts back after writing it"
	printf '%s' "$readback" | grep -Eq "(^|[^[:alnum:].-])${host_re}([^[:alnum:].-]|$)" ||
		die "dns.hosts does not contain ${CA_HOST} after writing: ${readback}"
	log "dns.hosts now reads: ${readback}"

	if command -v getent >/dev/null 2>&1; then
		if getent hosts "$CA_HOST" >/dev/null 2>&1; then
			log "${CA_HOST} resolves locally"
		else
			warn "${CA_HOST} does not resolve on this host yet; HTTP-01 issuance and step ca health will fail until the Pi uses Pi-hole as its resolver"
		fi
	fi
}

configure_firewall() {
	if command -v ufw >/dev/null 2>&1; then
		if ufw status 2>/dev/null | grep -qi '^Status: active'; then
			ufw allow "${CA_PORT}/tcp"
			log "ufw: allowed ${CA_PORT}/tcp"
			return
		fi
	fi
	if command -v nft >/dev/null 2>&1; then
		if [ -n "$(nft list ruleset 2>/dev/null)" ]; then
			warn "nftables rules are present; allow ${CA_PORT}/tcp from the LAN yourself (this script does not edit nftables)"
			return
		fi
	fi
	if command -v iptables >/dev/null 2>&1; then
		if [ -n "$(iptables -S 2>/dev/null | grep -v '^-P')" ]; then
			warn "iptables rules are present; allow ${CA_PORT}/tcp from the LAN yourself (this script does not edit iptables)"
			return
		fi
	fi
	log "no active firewall detected; nothing to open"
}

# --- root export -------------------------------------------------------------
export_root() {
	if [ ! -f "$ROOT_CERT" ]; then
		log "root certificate not in certs/; exporting it with step ca root"
		as_ca_user "$STEP_BIN" ca root "$ROOT_CERT"
	fi
	[ -f "$ROOT_CERT" ] || die "root certificate not found at ${ROOT_CERT}"

	local dir
	dir="$(dirname "$EXPORT_PATH")"
	[ -d "$dir" ] || die "${dir} does not exist; set EXPORT_USER or EXPORT_PATH to a writable home"

	install -m 0644 "$ROOT_CERT" "$EXPORT_PATH"
	if id -u "$EXPORT_USER" >/dev/null 2>&1; then
		chown "$EXPORT_USER:$(id -gn "$EXPORT_USER")" "$EXPORT_PATH"
	else
		warn "user ${EXPORT_USER} does not exist; ${EXPORT_PATH} stays owned by root"
	fi
	log "public root exported to ${EXPORT_PATH}"
	log "root fingerprint: $("$STEP_BIN" certificate fingerprint "$ROOT_CERT" 2>/dev/null || echo unavailable)"
}

next_steps() {
	cat <<EOF

[ca] done: ${CA_NAME} is serving ${CA_URL}
[ca]   ACME directory: ${CA_URL}/acme/acme/directory
[ca]   root for clients: ${EXPORT_PATH}
[ca]
[ca] next steps, from the repo root on your workstation:
[ca]   scp manoj@pihole.local:~/homelab-ca-root.crt ca/root.crt
[ca]   git add ca/root.crt   # the flake copies the git index, not untracked files
[ca]   # set homelab.tls.enable = true for both hosts, then deploy nuc122 first
[ca]   just deploy nuc122
[ca]   just deploy nuc121
[ca]
[ca] back up the CA (losing it means a new root and re-trusting every device):
[ca]   sudo tar czf /root/step-ca-\$(date +%F).tgz -C /etc step-ca
EOF
}

# --- main --------------------------------------------------------------------
main() {
	while [ $# -gt 0 ]; do
		case "$1" in
			--force | -f)
				FORCE=1
				;;
			-h | --help)
				usage
				exit 0
				;;
			*)
				die "unknown argument: $1 (try --help)"
				;;
		esac
		shift
	done

	[ "$(id -u)" -eq 0 ] || die "run as root: sudo bash $0"
	log "bootstrapping ${CA_NAME} on ${CA_HOST}:${CA_PORT}"

	check_platform
	check_clock
	ensure_deps
	install_binaries
	ensure_user
	ensure_dirs
	ensure_password
	init_ca
	ensure_acme_provisioner
	ensure_leaf_duration
	fix_permissions
	install_unit
	ensure_dns_record
	start_service
	wait_for_health
	configure_firewall
	export_root
	next_steps
}

main "$@"
