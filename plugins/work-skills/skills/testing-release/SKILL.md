---
name: testing-release
description: Use when the user wants to push a testing release / release candidate to Gerrit - squash all of dev/main into one commit on a new RC branch (dev/rc_*), e.g. "push testing release", "testing release to dev/rc_26_48_329", "push to the RC branch", "create testing release". Not for normal single-change pushes (use push-pr for those).
---

# Push a testing release to an RC branch (Gerrit)

A testing release is **one Gerrit change** that squashes **every commit on
`dev/main`** onto a fresh RC branch (`dev/rc_<yy>_<ww>_<nnn>`). Every release
has a new RC branch, which is created on the server holding only the
`Initial empty repository` commit.

The end result must be:

```
Testing Release on <DD/MM/YYYY>

<message of commit 1, without Change-Id>

<message of commit 2, without Change-Id>
...

Change-Id: I<new 40 hex>        <- exactly one, freshly generated
```

Author = the person pushing, from git config:
`AUTHOR="$(git config user.name) <$(git config user.email)>"`. If either is
empty, stop and ask the user to set it. One commit
cannot keep several authors, and Gerrit rejects a forged author, so we
don't keep the original authors.

Run the steps **in order**. If a check fails, stop and tell the user
exactly what failed. Never push without the user's confirmation in Step 8.
You can't drive nano, so the interactive rebase runs with
`GIT_SEQUENCE_EDITOR` / `GIT_EDITOR` set as shown below. Never call a bare
`git rebase -i` or `git commit --amend` that would open an editor.

## Reviewers (local config, asked on first use)

Reviewers are company details, so they are **not** stored in this skill.
They live in `~/.config/claude-skills/reviewers.conf`, one line per repo
pattern (first match wins):

```
<glob on project name>   <push options>
project-a_*              r=reviewer1@example.com,cc=lead@example.com
```

Project name: `basename "$(git remote get-url origin)" .git`.

Look up the project:
```bash
conf=~/.config/claude-skills/reviewers.conf
[ -f "$conf" ] && while read -r glob opts; do
  case "$glob" in ''|\#*) continue;; esac
  case "$project" in $glob) echo "$opts"; break;; esac
done < "$conf"
```

If the file is missing or no line matches: ask the user for the reviewers
(`r=`) and cc (`cc=`) for this project, and the pattern to save it under
(suggest `<prefix>_*`). Show the line, and after they confirm, append it to
the file (`mkdir -p ~/.config/claude-skills` first). Never write
reviewers into this skill's files.

## Step 0: Pre-checks

```bash
git remote get-url origin          # must be Gerrit (ssh ...:29418/<project>)
git status --porcelain             # must be empty
test -x "$(git rev-parse --git-path hooks)/commit-msg"
```

- Dirty tree → stop and ask (stash / commit / discard is the user's call).
- No `commit-msg` hook → install it, because it generates the new Change-Id.
  Take user, host and port from the origin URL
  (`ssh://<user>@<host>:<port>/<project>`):
  `scp -p -O -P <port> <user>@<host>:hooks/commit-msg "$(git rev-parse --git-path hooks)/"`
- An unfinished rebase (`.git/rebase-merge` exists) → stop and ask.

## Step 1: Choose the RC branch

If the user gave one (e.g. `dev/rc_26_48_329`), use it. Otherwise:

```bash
git fetch origin
git branch -r --list 'origin/dev/rc_*' --sort=-committerdate | head
```

Suggest the newest and confirm with AskUserQuestion. If the branch does not
exist on origin, stop. **Never create the RC branch**: the release manager
creates it on the server.

## Step 2: Update the RC branch and dev/main

```bash
git checkout <rc> && git pull          # first time: git checkout -b <rc> origin/<rc>
git checkout dev/main && git pull
git status
```

## Step 3: Safety check (the RC branch must be fresh)

```bash
git merge-base --is-ancestor <rc> dev/main && echo OK
git log --oneline dev/main..<rc>       # should print nothing
git rev-list --count <rc>..dev/main    # commits that will be squashed
```

If `<rc>` is **not** an ancestor of `dev/main`, the RC branch already holds
a testing release (or something else). Rebasing would replay all of
dev/main on top of it and conflict. Stop, show `git log --oneline -3 <rc>`,
and ask the user for the correct (new) RC branch.

## Step 4: Create the testing release branch

```bash
git checkout dev/main
git checkout -b testingreleases_$(date +%Y%m%d%H%M)
```

Show the user the commit count and authors
(`git log --format='%an' <rc>..HEAD | sort | uniq -c | sort -rn`) so they
know what goes in. All commits are included, which is the standard
process.

## Step 5: Interactive rebase: first `pick`, the rest `squash`

```bash
GIT_SEQUENCE_EDITOR=<this skill's base directory>/scripts/squash-todo.sh \
GIT_EDITOR=true \
git rebase -i <rc>
```

- The script keeps the first commit as `pick` and turns every other `pick`
  into `squash`. `GIT_EDITOR=true` accepts the combined message; git
  strips the `# This is a combination...` comment lines.
- If there are **conflicts**: don't resolve them on your own. Show
  `git status` and tell the user. Because `<rc>` is an ancestor of
  `dev/main` (Step 3), conflicts are rare and usually caused by merge
  commits being linearized. Offer the equivalent fallback, which gives the
  same tree and the same messages:
  ```bash
  git rebase --abort
  git log --reverse --format='%B' <rc>..HEAD > /tmp/tr_msgs   # save messages first
  git reset --soft <rc>
  git commit -F /tmp/tr_msgs --no-verify     # temporary; Step 6 rewrites it
  ```
  Use the fallback only after the user agrees.

Check: `git rev-list --count <rc>..HEAD` must be `1`.

## Step 6: Rewrite the message, new Change-Id, author

Build the final message: the subject line, a blank line, then the squashed
messages with **every** `Change-Id:` line removed. Collapse any runs of
blank lines left behind.

```bash
msg=$(mktemp)
{
  echo "Testing Release on $(date +%d/%m/%Y)"
  echo
  git log -1 --format=%B | grep -v '^Change-Id: ' | cat -s
} > "$msg"
git commit --amend -F "$msg" --author="$AUTHOR"
rm -f "$msg"
```

The amend runs the `commit-msg` hook. Because no Change-Id is left in the
message, it adds a **new** one, so Gerrit makes a new change.

Checks:
```bash
git log -1 --format=%B | grep -c '^Change-Id: I[0-9a-f]\{40\}$'   # must be 1
git log -1 --format=%B | tail -1                                   # the Change-Id line
git log -1 --format='%an <%ae>'                                    # must equal $AUTHOR
```

If the author is wrong, run
`git commit --amend --author="$AUTHOR" --no-edit`.

## Step 7: Verify that the code equals dev/main

```bash
git diff --stat dev/main HEAD     # must print NOTHING
git diff --stat <rc> HEAD | tail -1
```

Any difference from `dev/main` means something went wrong. Stop and don't
push.

## Step 8: Final review, confirm, push

Show the user:
- project, target `<rc>`, local branch name
- number of commits squashed, and the diffstat summary
- the subject line + the first ~15 lines + the Change-Id line of the message
- author
- reviewers / cc from `reviewers.conf`

Ask with AskUserQuestion: "Push testing release to `<rc>`?". Only on yes:

```bash
git push origin HEAD:refs/for/<rc>%<push options from reviewers.conf>
```

Report the Gerrit change URL printed in the push output.

### If the push is rejected

- **invalid author / forge author**: re-run the `--author` amend from
  Step 6 (the Change-Id stays), then push again.
- **no new changes**: the same tree was already pushed to this RC branch.
  Tell the user; don't force it.
- **missing Change-Id**: the hook didn't run. Install it (Step 0), then
  `git commit --amend --no-edit` and re-check.
- Anything else: show the error and stop.

## Afterwards

Leave the `testingreleases_*` branch in place. Offer to switch back with
`git checkout dev/main`. Don't delete branches unless asked.
