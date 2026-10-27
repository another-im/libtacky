#!/bin/sh
# `make audit` (the user, 2026-10-27): every Cargo.lock named on the command
# line against the RustSec advisory database, with cargo-audit, pinned and
# checksummed in the build image (docker/linux.Dockerfile, CARGO_AUDIT_*).
#
#   tools/cargo-audit.sh LOCKFILE...
#
# The database is fetched afresh at every run, a shallow git clone kept in
# AUDIT_DB (default _build/advisory-db). When it cannot be fetched the audit
# fails saying so, never passes on whatever was there; AUDIT_OFFLINE=1 audits
# against that cached copy without fetching (cargo-audit still refuses one
# older than 90 days).
#
# A vulnerability advisory fails; an unmaintained, unsound or yanked one is a
# warning, printed. audit.toml at the root is the allow-list: every entry an
# id with a reason and the date it was let through (the file says how); an
# entry without both fails the audit.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
db=${AUDIT_DB:-$root/_build/advisory-db}
url=${AUDIT_DB_URL:-https://github.com/rustsec/advisory-db.git}
allow=${AUDIT_ALLOW:-$root/audit.toml}
tool=${CARGO_AUDIT:-cargo-audit}

die() { echo "audit: $*" >&2; exit 1; }

[ "$#" -gt 0 ] || die "no Cargo.lock named"
command -v "$tool" >/dev/null 2>&1 || \
    die "no $tool on PATH: it is the build image's (docker/linux.Dockerfile); run 'make audit' on the host, which runs it there"

# The allow-list, as --ignore flags; an entry without an id, a reason or a
# YYYY-MM-DD date fails here.
ignores=$(python3 - "$allow" <<'EOF'
import re, sys, tomllib
path = sys.argv[1]
try:
    with open(path, "rb") as f:
        doc = tomllib.load(f)
except FileNotFoundError:
    sys.exit(f"audit: no allow-list at {path}")
except tomllib.TOMLDecodeError as e:
    sys.exit(f"audit: {path}: {e}")
bad = []
for i, e in enumerate(doc.get("ignore", [])):
    ok = (isinstance(e, dict)
          and re.fullmatch(r"RUSTSEC-\d{4}-\d{4}", str(e.get("id", "")))
          and str(e.get("reason", "")).strip()
          and re.fullmatch(r"\d{4}-\d{2}-\d{2}", str(e.get("date", ""))))
    if not ok:
        bad.append(f"  entry {i + 1}: {e!r}")
        continue
    print(e["id"])
if bad:
    sys.exit(f"audit: {path}: every entry needs id = \"RUSTSEC-YYYY-NNNN\", reason and date = \"YYYY-MM-DD\":\n" + "\n".join(bad))
EOF
) || exit 1

if [ "${AUDIT_OFFLINE:-0}" = 1 ]; then
    [ -d "$db/.git" ] || die "AUDIT_OFFLINE=1 but no cached advisory database at $db: run 'make audit' once with the network"
    echo "audit: offline, the cached advisory database of $(git -C "$db" log -1 --format=%cs 2>/dev/null || echo '?')"
else
    tmp=$db.fetch
    rm -rf "$tmp"
    mkdir -p "$(dirname "$db")" || die "cannot create $(dirname "$db")"
    if git clone --quiet --depth 1 "$url" "$tmp" 2>"$tmp.err"; then
        rm -rf "$db" "$tmp.err" && mv "$tmp" "$db"
    else
        cat "$tmp.err" >&2; rm -rf "$tmp" "$tmp.err"
        if [ -d "$db/.git" ]; then
            have="a copy of $(git -C "$db" log -1 --format=%cs 2>/dev/null || echo '?') is cached at $db; AUDIT_OFFLINE=1 audits against it"
        else
            have="none is cached at $db"
        fi
        die "could not fetch the RustSec advisory database from $url, so nothing was audited ($have)"
    fi
    echo "audit: advisory database of $(git -C "$db" log -1 --format=%cs) ($(git -C "$db" rev-parse --short HEAD))"
fi

# Online, cargo-audit is let fetch too: the database it then finds current,
# and the crates.io index entries of each lock's crates, which the yanked
# check reads (with --no-fetch it reads only what the cargo home's cache
# holds, and says "couldn't check if the package is yanked" for the rest).
flags=
[ "${AUDIT_OFFLINE:-0}" = 1 ] && flags=--no-fetch
for id in $ignores; do flags="$flags --ignore $id"; done
[ -z "$ignores" ] || echo "audit: allowed by $(basename "$allow"): $(echo $ignores)"

failed=
for lock in "$@"; do
    [ -f "$lock" ] || die "no $lock"
    echo ""
    echo "=== $lock"
    # shellcheck disable=SC2086
    if ! "$tool" audit --db "$db" --file "$lock" $flags; then
        failed="$failed $lock"
    fi
done
echo ""
if [ -n "$failed" ]; then
    echo "audit: FAILED:$failed (vulnerability advisories above; audit.toml says how to let one through)" >&2
    exit 1
fi
echo "audit: $# lock files, no vulnerability advisory"
