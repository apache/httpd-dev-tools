---
name: aplogno
description: Get APLOGNO() log message numbers for httpd patches without collisions - take numbers from the local list of reserved ones, or, with the user's approval, reserve a new batch on apache/httpd trunk. Use for "fill in the APLOGNOs", "allocate a log number", "reserve 10 lognos", "how many lognos do we have left", or instead of running "make allocate-aplogno".
argument-hint: "[list | take [-n N] <topic> | reserve N]"
allowed-tools: [Read, Edit, Bash, Grep, AskUserQuestion]
---

# APLOGNO numbers

Use `aplogno.sh` from this skill's directory, by absolute path. `take` and
`list` work from anywhere; `reserve` needs an httpd git checkout: it
uses `HTTPD_SRC` if set, else the one containing the current directory, else
`./httpd` or `../httpd`. The list of reserved numbers is per
user, in `~/.local/state/httpd-aplogno/`; it is local, never commit it.

Do not run `make allocate-aplogno` directly
(it neither fetches nor pushes, and commits on the current branch), do not run
`update-log-msg-tags` to fill in numbers, and never edit `next-number`.

- `aplogno.sh list [--all]`: what is free, and what went where.
- `aplogno.sh take [-n N] <topic>`: local only, no approval needed. `<topic>`
  is the branch, PR or bug the numbers are for.
- `aplogno.sh reserve N`: dry run, shows the commit.
- `aplogno.sh reserve --push N`: **pushes to public apache/httpd trunk.**

## Filling in a patch

1. Wait until the fix is final and its test is green; a taken number is never
   given back.
2. Messages at `APLOG_DEBUG` and `APLOG_TRACE1` to `APLOG_TRACE8` get no
   `APLOGNO()` at all. If the patch adds a bare one at those levels, remove the
   macro instead of numbering it. (`docs/log-message-tags/README` says debug
   messages get tags; don't follow it on that.) Leave numbers already on
   existing debug messages alone.
3. Count the bare `APLOGNO()` left in the lines the patch adds, and `take -n`
   that many. Each call site gets its own number. Don't count debug or trace
   messages when suggesting how many to reserve either.
4. Replace each placeholder in the source, rebuild, and regenerate the patch
   with `git diff`. Do not hand-edit a patch that is under review.
5. A 2.4.x version of the same message uses the **same** number as trunk:
   copy it, don't take another.

If `take` says there are too few, it took none. Leave `APLOGNO()` bare and
tell the user.

## Reserving

Run the dry run, then ask the user to approve pushing that commit for that
many numbers. Pass `--push` only after a yes to that request, or when the
user's own message asked to reserve a batch. Approval covers one push.
Suggest 10 or so, so that trunk doesn't get a commit for every message.

The script is the only thing that pushes. Never run `git push`, `git commit`
or `make allocate-aplogno` yourself for this, and never pass `--push` in the
same command as anything else. If the script refuses or a push fails, report
its message and stop: do not retry with `HTTPD_UPSTREAM`, `HTTPD_SRC` or
`APLOGNO_ANY_REMOTE` changed to get past it, do not force a push, and do not
add numbers to the list by hand.
