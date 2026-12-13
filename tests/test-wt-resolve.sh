#!/usr/bin/env bash
# wt --print-brief: the slug/linear-id/id-shaped/epic/tombstone resolution table.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

WT="$REPO_DIR/bin/wt"
export TICKETS_DIR="$TEST_TMP/tickets"
mkdir -p "$TICKETS_DIR/auth"

brief="$TICKETS_DIR/auth/auth-refactor.md"
printf -- '---\ntitle: Auth refactor\n---\nbody\n' > "$brief"

out=$("$WT" --print-brief auth-refactor)
assert_rc "slug hit -> rc 0" $? 0
assert_eq "slug -> brief path" "$out" "$brief"

linked="$TICKETS_DIR/auth/fix-auth-timeout.md"
printf -- '---\ntitle: Fix auth timeout\nlinear: TEAM-123\n---\nbody\n' > "$linked"

out=$("$WT" --print-brief TEAM-123)
assert_eq "linear id (frontmatter) -> brief path" "$out" "$linked"

out=$("$WT" --print-brief team-123)
assert_eq "linear id is case-insensitive" "$out" "$linked"

idbrief="$TICKETS_DIR/auth/PR-1284.md"
printf -- '---\ntitle: PR feedback\n---\nbody\n' > "$idbrief"

out=$("$WT" --print-brief PR-1284)
assert_eq "id-shaped filename -> brief path" "$out" "$idbrief"

out=$("$WT" --print-brief pr-1284)
assert_eq "id-shaped arg is case-insensitive" "$out" "$idbrief"

digitslug="$TICKETS_DIR/auth/oauth-2-migration.md"
printf -- '---\ntitle: OAuth 2 migration\n---\nbody\n' > "$digitslug"
out=$("$WT" --print-brief oauth-2-migration)
assert_eq "slug shaped like id+suffix -> brief by whole name" "$out" "$digitslug"

out=$("$WT" --print-brief TEAM-123-round-2)
assert_eq "id with suffix still resolves to the id's brief" "$out" "$linked"

mkdir -p "$TICKETS_DIR/billing/billing-epic"
printf '# epic\n' > "$TICKETS_DIR/billing/billing-epic/_epic.md"
out=$("$WT" --print-brief billing-epic)
assert_eq "epic folder -> _epic.md" "$out" "$TICKETS_DIR/billing/billing-epic/_epic.md"

mkdir -p "$TICKETS_DIR/new"
target="$TICKETS_DIR/new/auth-refactor-v2.md"
printf '# moved brief\n' > "$target"
printf 'moved -> %s\n' "$target" > "$TICKETS_DIR/auth/old-name.md"
out=$("$WT" --print-brief old-name)
assert_eq "tombstone followed to target" "$out" "$target"

mkdir -p "$TICKETS_DIR/auth/oauth-2-epic"
printf '# epic\n' > "$TICKETS_DIR/auth/oauth-2-epic/_epic.md"
out=$("$WT" --print-brief oauth-2-epic)
assert_eq "id-shaped epic folder -> _epic.md" "$out" "$TICKETS_DIR/auth/oauth-2-epic/_epic.md"

"$WT" --print-brief oauth-9-nothing >/dev/null 2>&1
assert_rc "id-shaped miss -> rc 1" $? 1

"$WT" --print-brief nothing-matches-this >/dev/null 2>&1
assert_rc "miss -> rc 1" $? 1

mkdir -p "$TICKETS_DIR/parity/parity-epic"
child="$TICKETS_DIR/parity/parity-epic/02-share-sources.md"
printf -- '---\ntitle: Share sources\n---\nbody\n' > "$child"
out=$("$WT" --print-brief 02-share-sources)
assert_eq "epic child by its NN- name -> child brief" "$out" "$child"
out=$("$WT" --print-brief feature/share-sources)
assert_eq "epic child by its branch name -> child brief" "$out" "$child"
out=$("$WT" --print-brief fix/auth-refactor)
assert_eq "branch name of an unprefixed brief -> that brief" "$out" "$brief"

finish
