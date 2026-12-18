#!/bin/sh
#
# aplogno.sh - reserve APLOGNO() numbers on apache/httpd trunk and hand them
# out from a local list.  See SKILL.md beside this script.
#
#   aplogno.sh list [--all]             free numbers (--all: used ones too)
#   aplogno.sh take [-n N] <topic>      take N (default 1) free numbers for
#                                       <topic>; prints them on stdout, one
#                                       APLOGNO(nnnnn) per line.  Local only.
#   aplogno.sh reserve <N>              dry run: show what would be reserved
#   aplogno.sh reserve --push <N>       reserve N numbers: PUSHES a commit to
#                                       the public apache/httpd trunk
#
# "make allocate-aplogno" neither fetches nor pushes, so run by hand it can
# return numbers somebody else owns, and it commits on whatever branch is
# checked out.  "reserve" runs that same target, taken from the fetched
# trunk, in a throwaway worktree at the trunk tip, and pushes the commit.
# The push is never forced; if trunk moved, it starts over from the new tip.
# Numbers join the local list only once the push is known to be on trunk.
#
# What makes the push add exactly one commit, and nothing else:
#   - the tip is fetched from the same URL that is pushed to, into a ref of
#     our own, so no local branch, tag or stale tracking ref can stand in
#     for it: the tip was trunk on the server
#   - the commit pushed is the only one on top of that tip, and changes only
#     next-number
#   - the push is not forced, so the server takes it only while its trunk is
#     still that tip
#   - it names one URL and one ref, and pushes no tags, whatever the
#     checkout's remote and push configuration says
#
# A taken number is never returned to the free list: numbers are cheap, and
# reusing one is the mistake this script exists to prevent.
#
# Environment:
#   HTTPD_SRC         httpd git checkout, needed by "reserve" only (default:
#                     the one containing the current directory, else ./httpd,
#                     else ../httpd).  Its branch and working tree are not
#                     touched.
#   HTTPD_UPSTREAM    remote for apache/httpd (default: "upstream" if there
#                     are both an "origin" and an "upstream", else "origin").
#                     Only its push URL is used.
#   APLOGNO_DIR       where the list lives (default:
#                     ${XDG_STATE_HOME:-~/.local/state}/httpd-aplogno), one
#                     per user, shared by all checkouts
#   APLOGNO_ANY_REMOTE=1  allow a remote that is not apache/httpd (testing)
#
# List format, tab separated: number, free|used, date, topic.

set -eu

HTTPD_SRC=${HTTPD_SRC:-}
APLOGNO_DIR=${APLOGNO_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/httpd-aplogno}
LIST=$APLOGNO_DIR/list
LOCK=$APLOGNO_DIR/lock
NN=docs/log-message-tags/next-number
TIPREF=refs/aplogno/trunk
MAX=50

# Run from a hook or "git rebase -x", GIT_DIR and friends would point every
# git below at some other repository.
unset $(git rev-parse --local-env-vars)

die() { echo "aplogno.sh: $*" >&2; exit 1; }
note() { echo "aplogno.sh: $*" >&2; }
usage() { sed -n '6,12p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

locked=; tmp=
cleanup() {
    if [ -n "$tmp" ]; then
        git -C "$HTTPD_SRC" worktree remove --force "$tmp/wt" >/dev/null 2>&1 || :
        rm -rf "$tmp"
        tmp=
    fi
    if [ -n "$locked" ]; then rmdir "$LOCK" 2>/dev/null || :; locked=; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

check_count() {
    case "$1" in ''|0*|*[!0-9]*) die "N must be a positive integer";; esac
    [ ${#1} -le 4 ] && [ "$1" -le $MAX ] || die "N is limited to $MAX"
}

# The list lock is only ever held for a moment, so there is no heartbeat.
lock() {
    mkdir -p "$APLOGNO_DIR"
    i=0
    until mkdir "$LOCK" 2>/dev/null; do
        i=$((i + 1))
        [ $i -lt 20 ] || die "$LOCK is still held after 20s; if no aplogno.sh is running, rmdir it"
        sleep 1
    done
    locked=1
    [ -f "$LIST" ] || : > "$LIST"
}

cmd_list() {
    all=
    case "${1:-}" in '') ;; --all) all=1;; *) usage;; esac
    [ -f "$LIST" ] || { note "no list yet ($LIST)"; return 0; }
    awk -F'\t' -v all="$all" '
        $2 == "free" { f++ }
        all || $2 == "free" { print }
        END { printf "%d free, %d used\n", f, NR - f }' "$LIST"
}

cmd_take() {
    n=1
    if [ "${1:-}" = -n ]; then [ $# -ge 2 ] || usage; n=$2; shift 2; fi
    [ $# -eq 1 ] && [ -n "$1" ] || usage
    case "$1" in -*) usage;; esac
    check_count "$n"
    topic=$(printf %s "$1" | tr '\t\n' '  ')
    lock
    free=$(awk -F'\t' '$2 == "free"' "$LIST" | wc -l | tr -d ' ')
    [ "$free" -ge "$n" ] || die "only $free free, $n wanted; nothing taken. Leave APLOGNO() bare and ask the user to reserve more"
    new=$LIST.new.$$
    TOPIC=$topic awk -F'\t' -v OFS='\t' -v n="$n" -v d="$(date +%Y-%m-%d)" '
        $2 == "free" && n > 0 { n--; $2 = "used"; $3 = d; $4 = ENVIRON["TOPIC"] }
        { print }' "$LIST" > "$new"
    # Print what changed only after the new list is in place.
    got=$(awk -F'\t' 'NR == FNR { was[$1] = $2; next }
        was[$1] == "free" && $2 == "used" { print "APLOGNO(" $1 ")" }' "$LIST" "$new")
    mv "$new" "$LIST"
    echo "$got"
}

cmd_reserve() {
    push=
    if [ "${1:-}" = --push ]; then push=1; shift; fi
    [ $# -eq 1 ] || usage
    check_count "$1"; n=$1

    if [ -z "$HTTPD_SRC" ]; then
        for d in "$(git rev-parse --show-toplevel 2>/dev/null || :)" ./httpd ../httpd; do
            # .git is a file in a worktree
            if [ -n "$d" ] && [ -e "$d/.git" ] && [ -f "$d/include/ap_release.h" ]; then
                HTTPD_SRC=$(cd "$d" && pwd); break
            fi
        done
        [ -n "$HTTPD_SRC" ] || die "no httpd git checkout here, in ./httpd or in ../httpd; cd to one or set HTTPD_SRC"
        note "using checkout $HTTPD_SRC"
    fi
    g() { git -C "$HTTPD_SRC" "$@"; }
    if [ -n "${HTTPD_UPSTREAM:-}" ]; then up=$HTTPD_UPSTREAM
    elif g remote get-url origin >/dev/null 2>&1 && g remote get-url upstream >/dev/null 2>&1; then up=upstream
    else up=origin; fi
    url=$(g remote get-url --push --all "$up") || die "remote '$up' not found in $HTTPD_SRC"
    case "$url" in *"
"*) die "remote '$up' has more than one push URL; refusing to guess";; esac
    case "${url%.git}" in
        *[:/]apache/httpd) ;;
        *) [ -n "${APLOGNO_ANY_REMOTE:-}" ] || die "$up is $url, not apache/httpd; a number reserved there is not reserved";;
    esac

    # The tip always comes from the URL the push goes to, never from a ref
    # that a local branch, a tag or a narrowed fetch refspec could shadow.
    fetch_tip() { g fetch -q --no-tags "$url" "+refs/heads/trunk:$TIPREF"; }

    try=0
    while :; do
        try=$((try + 1))
        [ $try -le 5 ] || die "trunk kept moving; gave up after 5 tries, nothing reserved"
        fetch_tip || die "fetch of trunk from $url failed; nothing reserved"
        tip=$(g rev-parse --verify "$TIPREF^{commit}")
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/aplogno.XXXXXX")
        wt=$tmp/wt
        # Only next-number is checked out; the rest shows as deleted, which
        # does not matter because the target commits that one path.
        g worktree add -q --no-checkout --detach "$wt" "$tip"
        git -C "$wt" read-tree HEAD
        git -C "$wt" checkout -q HEAD -- $NN
        cur=$(cat "$wt/$NN")
        case "$cur" in [1-9][0-9][0-9][0-9][0-9]) ;; *) die "unexpected next-number '$cur'";; esac
        next=$((cur + n))

        git -C "$wt" show "HEAD:Makefile.in" | sed -n '/^allocate-aplogno:/,/^$/p' > "$tmp/alloc.mk"
        [ -s "$tmp/alloc.mk" ] || die "no allocate-aplogno target in trunk's Makefile.in"
        (cd "$wt" && make -s -f "$tmp/alloc.mk" allocate-aplogno N="$n" GIT=git top_srcdir="$wt") >&2 \
            || die "make allocate-aplogno failed; nothing reserved"

        # Trust nothing: one commit, on the tip, one path, the right number.
        # The rev-list is the one that counts: it is exactly what a push on
        # top of $tip would add.
        new=$(git -C "$wt" rev-parse HEAD)
        [ "$(git -C "$wt" rev-list "$tip..$new")" = "$new" ] \
            && [ "$(git -C "$wt" rev-parse "$new^@")" = "$tip" ] \
            && [ "$(git -C "$wt" diff --name-only --no-renames "$tip" "$new")" = "$NN" ] \
            && [ "$(git -C "$wt" show "$new:$NN")" = "$next" ] \
            || die "the target did not make the expected commit; nothing pushed"

        if [ -z "$push" ]; then
            note "dry run: would push this to trunk at $url:"
            git -C "$wt" show "$new"
            return 0
        fi

        # To the URL, not the remote: one destination, one ref, no tags, and
        # no force, so the server refuses unless its trunk is still $tip.
        git -C "$wt" push --no-follow-tags --no-recurse-submodules \
            "$url" "$new:refs/heads/trunk" >&2 && break
        # It may have arrived although the push reported an error.
        fetch_tip || die "push failed and so did the fetch after it; check whether $new is on trunk before trying again"
        g merge-base --is-ancestor "$new" "$TIPREF" && break
        [ "$(g rev-parse --verify "$TIPREF^{commit}")" != "$tip" ] || die "push refused although trunk did not move; nothing reserved"
        note "trunk moved; starting over from the new tip"
        cleanup
    done

    lock
    i=$cur
    while [ "$i" -lt "$next" ]; do
        if g grep -qE "APLOGNO\( *$i *\)" "$new" -- '*.c' '*.h'; then
            note "WARNING: $i is already used on trunk; left off the list"
        elif awk -F'\t' -v i="$i" '$1 == i { f = 1 } END { exit !f }' "$LIST"; then
            note "WARNING: $i is already on the list; not added again"
        else
            printf '%s\tfree\t%s\t\n' "$i" "$(date +%Y-%m-%d)" >> "$LIST"
        fi
        i=$((i + 1))
    done
    note "reserved $cur to $((next - 1)) in $new"
    cmd_list
}

[ $# -ge 1 ] || usage
c=$1; shift
case "$c" in
    list) cmd_list "$@";;
    take) cmd_take "$@";;
    reserve) cmd_reserve "$@";;
    *) usage;;
esac
