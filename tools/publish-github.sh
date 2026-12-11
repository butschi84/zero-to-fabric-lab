#!/usr/bin/env bash
# Publish the lab to GitHub as a snapshot: the GitLab history stays private, GitHub
# gets ONE new commit per publication on top of what it already has (never a force-push).
#
#   tools/publish-github.sh                       dry run: build the snapshot commit and run every check
#   GO=yes MSG="Update: phase 10" tools/publish-github.sh   build, check, push, tag the GitLab commit gh-YYYY-MM-DD
#
# REF (default origin/main) is the GitLab commit to publish. The GitHub token comes from
# the git credential helper (scope: repo); it is never written anywhere.
set -euo pipefail
GH_REPO=${GH_REPO:-butschi84/zero-to-fabric-lab}
GH_NAME=${GH_NAME:-butschi84}
GH_EMAIL=${GH_EMAIL:-15814479+butschi84@users.noreply.github.com}
REF=${REF:-origin/main}
MSG=${MSG:-"Zero to Fabric lab: EVPN-VXLAN from underlay to observability"}
SRC=$(cd "$(dirname "$0")/.." && pwd)
SELF=tools/publish-github.sh
fail() { echo "CHECK FAILED: $*" >&2; exit 1; }

git -C "$SRC" fetch -q origin
SHA=$(git -C "$SRC" rev-parse "$REF^{commit}")
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
git clone -q --no-local --no-checkout "$SRC" "$WORK/repo"; cd "$WORK/repo"
TREE=$(git rev-parse "$SHA^{tree}")

PARENT=""
if git fetch -q "https://github.com/$GH_REPO.git" main 2>/dev/null; then
  PARENT=$(git rev-parse FETCH_HEAD)
  [ "$(git rev-parse "$PARENT^{tree}")" = "$TREE" ] && { echo "GitHub main already has this content ($PARENT)"; exit 0; }
fi
COMMIT=$(GIT_AUTHOR_NAME="$GH_NAME" GIT_AUTHOR_EMAIL="$GH_EMAIL" GIT_COMMITTER_NAME="$GH_NAME" GIT_COMMITTER_EMAIL="$GH_EMAIL" \
  git commit-tree "$TREE" ${PARENT:+-p "$PARENT"} -m "$MSG")

# --- checks (the same as for the first publication, 2026-11-27) ---
[ -z "$PARENT" ] || [ "$(git rev-list --count "$PARENT..$COMMIT")" = 1 ] || fail "more than one new commit"
[ "$(git log -1 --format='%ae %ce' "$COMMIT")" = "$GH_EMAIL $GH_EMAIL" ] || fail "author/committer is not the noreply address"
git log -1 --format=%B "$COMMIT" | grep -qi "co-authored" && fail "commit message has a Co-Authored-By line"
git show "$COMMIT:LICENSE" | grep -q "Apache License" && git show "$COMMIT:LICENSE" | grep -q "Version 2.0" || fail "LICENSE is not Apache-2.0"
git cat-file -e "$COMMIT:README.md" || fail "README.md missing"
# private addresses, local paths, internal hosts, tokens, agent names - in text AND binary files (pcap, png)
PAT='icloud\.com|co-authored-by|/Users/|/private/tmp|romanhuesler|saas\.opensight|gitlab\.com/butschinet|glpat-|gh[opsu]_[A-Za-z0-9]{20}|eyJ[A-Za-z0-9_-]{30}|Bearer [A-Za-z0-9._-]{20,}|PRIVATE KEY-----|claude|anthropic|jethro|second ?brain|agent-files|onedrive'
HITS=$(git grep -a -n -i -E "$PAT" "$COMMIT" -- . ":!$SELF" | cut -c1-160 || true)
[ -z "$HITS" ] || { echo "$HITS" | head -20 >&2; fail "sensitive strings found (above)"; }
git grep -q -w -i -E "mia|ari|quinn|sarah|paul|nora|adrian" "$COMMIT" -- '*.md' '*.sh' '*.py' '*.yml' '*.yaml' ":!$SELF" \
  && { git grep -n -w -i -E "mia|ari|quinn|sarah|paul|nora|adrian" "$COMMIT" -- '*.md' '*.sh' '*.py' '*.yml' '*.yaml' ":!$SELF" | head >&2; fail "agent names found"; }
echo "snapshot $COMMIT of GitLab $SHA: $(git ls-tree -r --name-only "$COMMIT" | wc -l | tr -d ' ') files, parent ${PARENT:-none} - all checks passed"

[ "${GO:-}" = yes ] || { echo "dry run: GO=yes pushes to https://github.com/$GH_REPO"; exit 0; }
TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill | sed -n 's/^password=//p')
[ -n "$TOKEN" ] || fail "no GitHub credential"
git push -q "https://x-access-token:${TOKEN}@github.com/$GH_REPO.git" "$COMMIT:refs/heads/main" 2>&1 | sed "s/$TOKEN/***/g"
TAG=gh-$(date -u +%F)
git -C "$SRC" tag -a "$TAG" "$SHA" -m "published to github.com/$GH_REPO as $COMMIT"
git -C "$SRC" push -q origin "$TAG"
echo "pushed $COMMIT to github.com/$GH_REPO, tagged GitLab $SHA as $TAG"
