#!/usr/bin/env bash
# Create a one-way push mirror from a GitLab project to its GitHub counterpart.
#
#   GitLab  (canonical)  ──push──▶  GitHub  (mirror, same path)
#
# Usage:
#   scripts/setup-mirror.sh <gitlab-namespace/project> [--force]
#
# Example:
#   scripts/setup-mirror.sh llaa33219/miniouto
#
# Requirements: `glab` and `gh`, both logged in, with permission on both repositories.
#
# What it does, in order:
#   1. refuses to run twice (an existing mirror, or a GitHub deploy key titled
#      gitlab-push-mirror, is left alone unless --force is given);
#   2. reads GitHub's host keys from https://api.github.com/meta and verifies the
#      keys it fetches with ssh-keyscan against the published fingerprints;
#   3. creates the GitLab push mirror (ssh:// URL, auth_method ssh_public_key,
#      the verified host keys);
#   4. reads the mirror's generated public key and registers it on GitHub as a
#      deploy key with write access;
#   5. triggers a sync and waits for it to finish;
#   6. compares branches and tags on both sides and prints the result.
#
# The private half of the key never leaves GitLab. If the mirror never succeeds
# the script removes both the GitHub deploy key and the GitLab mirror again.
#
# The GitHub repository must already exist. If it is empty, give it one commit
# first (for example GitHub's "add a README" option): a push mirror cannot push
# into a repository with no default branch.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/setup-mirror.sh <gitlab-namespace/project> [--force]

  <gitlab-namespace/project>  GitLab path, for example llaa33219/miniouto.
                              The GitHub repository is github.com/<same path>.
  --force                     Remove an existing mirror and deploy key first.

Requires glab and gh, both logged in.
USAGE
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

FORCE=0
PROJECT=""
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $arg (try --help)" ;;
    *) [ -z "$PROJECT" ] || die "more than one project given (try --help)"; PROJECT="$arg" ;;
  esac
done
[ -n "$PROJECT" ] || { usage >&2; exit 1; }
case "$PROJECT" in */*) ;; *) die "expected <namespace>/<project>, got '$PROJECT'" ;; esac

command -v glab >/dev/null 2>&1 || die "glab is not installed or not on PATH"
command -v gh   >/dev/null 2>&1 || die "gh is not installed or not on PATH"
command -v ssh-keyscan >/dev/null 2>&1 || die "ssh-keyscan is not installed or not on PATH"

KEY_TITLE="gitlab-push-mirror"
OWNER_REPO="$PROJECT"
MIRROR_URL="ssh://git@github.com/${OWNER_REPO}.git"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/setup-mirror.XXXXXX")"
PID=""; MID=""; KEYID=""

json_get() { python3 -c '
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(1)
value = data.get(sys.argv[2], "") if isinstance(data, dict) else ""
print(value if not isinstance(value, (dict, list)) else json.dumps(value))
' "$1" "$2"; }

cleanup() { rm -rf "$WORK"; }
rollback() {
  printf 'rollback: removing what was created\n' >&2
  if [ -n "$KEYID" ]; then
    gh api -X DELETE "repos/${OWNER_REPO}/keys/${KEYID}" >/dev/null 2>&1 \
      && printf '  removed GitHub deploy key %s\n' "$KEYID" >&2
  fi
  if [ -n "$MID" ]; then
    glab api -X DELETE "projects/${PID}/remote_mirrors/${MID}" >/dev/null 2>&1 \
      && printf '  removed GitLab mirror %s\n' "$MID" >&2
  fi
}
trap cleanup EXIT

printf '==> %s (GitLab) -> github.com/%s (GitHub)\n' "$PROJECT" "$OWNER_REPO"

printf '==> resolving the GitLab project\n'
glab api "projects/${PROJECT//\//%2F}" >"$WORK/project.json" 2>"$WORK/project.err" \
  || die "GitLab project '$PROJECT' not found or not accessible: $(head -c 200 "$WORK/project.err")"
PID="$(json_get "$WORK/project.json" id)"
[ -n "$PID" ] || die "could not read the GitLab project id"
printf '    project id %s, default branch %s\n' "$PID" "$(json_get "$WORK/project.json" default_branch)"

printf '==> resolving the GitHub repository\n'
gh api "repos/${OWNER_REPO}" >"$WORK/repo.json" 2>"$WORK/repo.err" \
  || die "GitHub repository '$OWNER_REPO' not found or not accessible: $(head -c 200 "$WORK/repo.err")"
printf '    default branch %s, private %s\n' "$(json_get "$WORK/repo.json" default_branch)" "$(json_get "$WORK/repo.json" private)"

EXISTING="$(glab api "projects/${PID}/remote_mirrors" 2>/dev/null | python3 -c '
import json, sys
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print("?")
')"
DUP="$(gh api "repos/${OWNER_REPO}/keys" --jq "[.[] | select(.title==\"${KEY_TITLE}\")] | length" 2>/dev/null || echo "?")"
if [ "$EXISTING" != "0" ] || [ "$DUP" != "0" ]; then
  if [ "$FORCE" != "1" ]; then
    die "a mirror (${EXISTING}) or a '${KEY_TITLE}' deploy key (${DUP}) already exists; re-run with --force to replace it"
  fi
  printf '==> --force: removing the existing mirror and deploy key\n'
  for mid in $(glab api "projects/${PID}/remote_mirrors" 2>/dev/null | python3 -c '
import json, sys
try:
    for m in json.load(sys.stdin):
        print(m.get("id"))
except Exception:
    pass
'); do
    glab api -X DELETE "projects/${PID}/remote_mirrors/${mid}" >/dev/null 2>&1 || true
  done
  for kid in $(gh api "repos/${OWNER_REPO}/keys" --jq ".[] | select(.title==\"${KEY_TITLE}\") | .id" 2>/dev/null || true); do
    gh api -X DELETE "repos/${OWNER_REPO}/keys/${kid}" >/dev/null 2>&1 || true
  done
fi

printf '==> verifying github.com host keys against https://api.github.com/meta\n'
curl -fsS --max-time 20 https://api.github.com/meta -o "$WORK/meta.json" \
  || die "could not fetch https://api.github.com/meta"
ssh-keyscan -t ed25519,rsa,ecdsa github.com >"$WORK/scan" 2>/dev/null || true
python3 - "$WORK/meta.json" "$WORK/scan" "$WORK/hostkeys.json" <<'PY' || die "no github.com host key matched the published fingerprints"
import json, os, subprocess, sys, tempfile

meta, scan, out = sys.argv[1:4]
with open(meta, encoding="utf-8") as fh:
    fingerprints = set(json.load(fh).get("ssh_key_fingerprints", {}).values())

rank = {"ssh-ed25519": 0, "ecdsa-sha2-nistp256": 1, "ssh-rsa": 2}
kept = []
with open(scan, encoding="utf-8") as fh:
    for line in fh:
        parts = line.split()
        if line.startswith("#") or len(parts) < 3:
            continue
        host, kind, key = parts[0], parts[1], parts[2]
        handle, path = tempfile.mkstemp(suffix=".pub")
        with os.fdopen(handle, "w", encoding="utf-8") as pub:
            pub.write(f"{host} {kind} {key}\n")
        fields = subprocess.run(
            ["ssh-keygen", "-lf", path, "-E", "sha256"],
            capture_output=True, text=True,
        ).stdout.split()
        os.unlink(path)
        if len(fields) < 2:
            continue
        fingerprint = fields[1]
        bare = fingerprint.split(":", 1)[1] if ":" in fingerprint else fingerprint
        if bare in fingerprints:
            print(f"    verified {kind:18s} {fingerprint}")
            kept.append((rank.get(kind, 9), f"{kind} {key}"))
        else:
            print(f"    REJECTED {kind:18s} {fingerprint}")

kept.sort()
with open(out, "w", encoding="utf-8") as fh:
    json.dump([entry for _, entry in kept], fh)
sys.exit(0 if len(kept) == 3 else 2)
PY

printf '==> creating the GitLab push mirror\n'
python3 - "$WORK/body.json" "$MIRROR_URL" "$WORK/hostkeys.json" <<'PY'
import json, sys
out, url, keys = sys.argv[1:4]
with open(keys, encoding="utf-8") as fh:
    host_keys = json.load(fh)
with open(out, "w", encoding="utf-8") as fh:
    json.dump({"url": url, "auth_method": "ssh_public_key", "enabled": True,
               "host_keys": host_keys}, fh)
PY
glab api -X POST "projects/${PID}/remote_mirrors" --input "$WORK/body.json" >"$WORK/mirror.json" 2>"$WORK/mirror.err" \
  || die "GitLab refused to create the mirror: $(head -c 300 "$WORK/mirror.err")"
MID="$(json_get "$WORK/mirror.json" id)"
[ -n "$MID" ] || die "the mirror was not created: $(head -c 300 "$WORK/mirror.json")"
printf '    mirror id %s\n' "$MID"

printf '==> registering the mirror key on GitHub as a deploy key (write)\n'
glab api "projects/${PID}/remote_mirrors/${MID}/public_key" >"$WORK/key.json" 2>/dev/null || true
PUBLIC_KEY="$(json_get "$WORK/key.json" public_key)"
[ -n "$PUBLIC_KEY" ] || { rollback; die "could not read the mirror's public key"; }
gh api -X POST "repos/${OWNER_REPO}/keys" -f "title=${KEY_TITLE}" -f "key=${PUBLIC_KEY}" -F read_only=false >"$WORK/dk.json" 2>"$WORK/dk.err" \
  || { rollback; die "GitHub refused the deploy key: $(head -c 300 "$WORK/dk.err")"; }
KEYID="$(json_get "$WORK/dk.json" id)"
[ -n "$KEYID" ] || { rollback; die "the deploy key was not created: $(head -c 300 "$WORK/dk.json")"; }
printf '    deploy key id %s (read_only %s)\n' "$KEYID" "$(json_get "$WORK/dk.json" read_only)"

printf '==> syncing now\n'
glab api -X POST "projects/${PID}/remote_mirrors/${MID}/sync" >/dev/null 2>&1 || true
STATUS=""; ERROR=""; LAST_OK=""
for _ in $(seq 1 24); do
  sleep 5
  glab api "projects/${PID}/remote_mirrors/${MID}" >"$WORK/state.json" 2>/dev/null || continue
  STATUS="$(json_get "$WORK/state.json" update_status)"
  ERROR="$(json_get "$WORK/state.json" last_error)"
  LAST_OK="$(json_get "$WORK/state.json" last_successful_update_at)"
  [ "$STATUS" = "finished" ] && break
done
printf '    status %s, last_error %s, last successful update %s\n' "${STATUS:-unknown}" "${ERROR:-none}" "${LAST_OK:-never}"
if [ -z "$LAST_OK" ] || { [ -n "$ERROR" ] && [ "$ERROR" != "None" ]; }; then
  rollback
  die "the mirror has not completed a successful update"
fi

printf '==> comparing branches and tags\n'
git ls-remote "https://gitlab.com/${PROJECT}.git" 'refs/heads/*' 'refs/tags/*' | sort -k2 >"$WORK/gitlab.refs"
git ls-remote "https://github.com/${OWNER_REPO}.git" 'refs/heads/*' 'refs/tags/*' | sort -k2 >"$WORK/github.refs"
if diff -q "$WORK/gitlab.refs" "$WORK/github.refs" >/dev/null; then
  printf '    identical: %s refs\n' "$(wc -l <"$WORK/gitlab.refs" | tr -d ' ')"
else
  printf '    the two sides differ right after the first sync:\n'
  diff "$WORK/gitlab.refs" "$WORK/github.refs" | sed 's/^/      /'
  printf '    (a push mirror can take up to five minutes to carry a new commit)\n'
fi

printf '==> done. GitHub is now a mirror of %s.\n' "$PROJECT"
printf '    Add .github/workflows/mirror-notice.yml to the GitLab project so the mirror carries it,\n'
printf '    and push commits and tags to GitLab only.\n'
