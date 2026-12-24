#!/bin/sh
# subtree.sh - publish the tacky-* crates as standalone repositories.
#
#   tools/subtree.sh [--dry-run] [CRATE ...]
#
# Each crate directory (by default all of CRATES) is split out of this
# repository's history with `git subtree split --prefix=CRATE -b
# split/CRATE` and the branch is pushed to $SUBTREE_REMOTE/CRATE.git as
# `main`. The crate repositories are published mirrors made here, not places
# to commit: a change to a crate is a commit in libtacky, and the next run
# carries it over.
#
# --dry-run only splits: the split/* branches are made (they stay local) and
# what would be pushed is printed; nothing touches the network.
#
# The push is forced with a lease, on the crate repository's `main` only:
# the expected value is what `git ls-remote` reads there just before (none
# for a new repository), so a mirror that someone else moved meanwhile is
# refused rather than overwritten, while a split whose history was rewritten
# (a crate moved, a commit amended before a release) still replaces the
# mirror. libtacky's own branches are never pushed from here.
#
# A tree with uncommitted or untracked changes is refused: a split takes the
# committed history, and a dirty tree means the mirror would not be what
# the checkout shows. Git runs on the host, from the checkout (or a worktree
# of it); `make subtree-push` and `make subtree-dry-run` call this.
#
# tacky-media's split carries its submodule third_party/libdatachannel: the
# gitlink is in the tree, and tacky-media/.gitmodules (ignored by libtacky,
# whose own .gitmodules is the root one) becomes the mirror's .gitmodules.
set -eu

CRATES="tacky-core tacky-crypto tacky-keyring tacky-omemo tacky-otr tacky-mtproto tacky-media tacky-livekit tacky-openpgp"
SUBTREE_REMOTE=${SUBTREE_REMOTE:-ssh://git@dev.another.im:3022/another-im}

dry=0
crates=
for a in "$@"; do
    case $a in
        --dry-run) dry=1 ;;
        -h|--help) sed -n '2,/^set -eu/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        -*) echo "subtree.sh: unknown option $a" >&2; exit 2 ;;
        *)
            case " $CRATES " in
                *" $a "*) crates="$crates $a" ;;
                *) echo "subtree.sh: $a is not one of: $CRATES" >&2; exit 2 ;;
            esac ;;
    esac
done
[ -n "$crates" ] || crates=$CRATES

root=$(git rev-parse --show-toplevel)
cd "$root"

if [ -n "$(git status --porcelain)" ]; then
    echo "subtree.sh: the tree has uncommitted or untracked changes; commit or remove them first:" >&2
    git status --short >&2
    exit 1
fi

head=$(git rev-parse --short HEAD)
for c in $crates; do
    [ -d "$c" ] || { echo "subtree.sh: no directory $c at $head" >&2; exit 1; }
    branch=split/$c
    # A fresh split each time: the split is a function of the history, so
    # the same history gives the same commits, and a rewritten one is not
    # refused for not descending from the last split.
    if git show-ref --verify --quiet "refs/heads/$branch"; then
        git branch -D "$branch" >/dev/null
    fi
    git subtree split --prefix="$c" -b "$branch" >/dev/null 2>&1 || {
        echo "subtree.sh: git subtree split --prefix=$c failed" >&2
        git subtree split --prefix="$c" -b "$branch" >&2 || true
        exit 1
    }
    sha=$(git rev-parse "$branch")
    n=$(git rev-list --count "$branch")
    url=$SUBTREE_REMOTE/$c.git
    if [ "$dry" = 1 ]; then
        printf '%s: %s (%s commits) from %s; would push %s to %s as main\n' \
            "$c" "$sha" "$n" "$head" "$branch" "$url"
        continue
    fi
    # The lease: main as it is now, or absent.
    expect=$(git ls-remote "$url" refs/heads/main | cut -f1)
    echo "$c: pushing $branch ($sha, $n commits) to $url as main (was ${expect:-absent})"
    git push --force-with-lease="refs/heads/main:$expect" "$url" "refs/heads/$branch:refs/heads/main"
done
