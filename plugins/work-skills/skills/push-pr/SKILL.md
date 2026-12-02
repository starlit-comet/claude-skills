---
name: push-pr
description: Use whenever the user wants to push a PR / change for review in any git repo, push to Gerrit, "push for review", "raise a PR", or run `git push ... refs/for/...`. Runs pre-push checks (branch up to date with origin, commit message format with ticket, Notes and Change-Id) before pushing.
---

# Push PR for review

Applies to any git project the user works on. Detect how the repo is
reviewed:
- **Gerrit** (remote on port 29418, or `.git/hooks/commit-msg` adds
  `Change-Id`): a "PR" is `git push origin HEAD:refs/for/<target>`.
- **GitHub / GitLab** (no Gerrit): push the branch and open a PR with
  `gh pr create` (or the GitLab equivalent). The `Change-Id` rule applies
  only to Gerrit repos.

Run every check below **in order**. If a check fails, stop, tell the user
exactly what failed, and fix it (or ask) before going on. Never push with a
failing check unless the user explicitly says to skip that check.

## Step 0: Find the target branch

```bash
git branch --show-current
git rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null   # usually origin/dev/main
```

Target = the upstream branch (normally `dev/main`). If there is no upstream,
ask the user which branch to target. Never push straight to `refs/heads/*`.

Also make sure the working tree is clean (`git status --porcelain`). If there
are uncommitted changes, ask whether they belong in the commit.

## Rule 0: Branch must be up to date with origin

```bash
git fetch origin
git rev-list --count HEAD..origin/<target>    # commits on origin we don't have
```

- If the count is > 0: run `git pull --rebase origin <target>`. If there are
  conflicts, stop and help the user resolve them. Then re-run the check.
- Pass only when the count is `0`: there are no new changes on origin.
- After a rebase, re-run anything the repo needs (build/tests) if the user
  wants, and re-check that the version bump (mobile, below) is still
  higher than what origin has.

## Rule 1: Commit message format

Check each commit that will be pushed:

```bash
git log --format='%H%n%B%n----END----' origin/<target>..HEAD
```

Gerrit makes one change per commit, so there is normally exactly one. If
there is more than one, tell the user and ask if they should be squashed.

Required format:

```
Development #<ticket>: <title from the ticket>

Notes:
- <detail bullet, wrapped ~72 cols>
- <detail bullet>

Change-Id: I<40 hex chars>
```

Checks:
1. **Subject** starts with `Development #<digits>: ` or `Bug #<digits>: `
   (no leading space, exactly that capitalization, a colon then a space,
   then a non-empty title).
   Regex: `^(Development|Bug) #[0-9]+: \S.*$`
2. Line 2 is blank.
3. A `Notes:` section exists (exactly `Notes:`, not `Note :` / `Notes :`),
   followed by at least one `- ` bullet.
4. (Gerrit repos) The **last non-empty line** is `Change-Id: I[0-9a-f]{40}`, and it appears
   only once. If it is missing, the Gerrit `commit-msg` hook is not
   installed or was skipped; re-run `git commit --amend --no-edit` once the
   hook exists (`.git/hooks/commit-msg`).
5. No `Co-Authored-By` line.

**Use the previous commits for info.** Run
`git log -5 --format='%B----' origin/<target>` to see how recent commits in
this repo are written, and use them as the style reference. If the ticket
number or title is missing or unclear, ask the user for it. Never invent a
ticket number.

**Fixing a bad message:** rewrite it with `git commit --amend`, keeping the
existing `Change-Id` line **unchanged** (changing it creates a new Gerrit
change instead of a new patch set). Show the user the new message before
amending.

## Repo-specific check: Flutter / mobile apps

If the repo has a `pubspec.yaml`, every push must bump `version:` in `pubspec.yaml` compared with
`origin/<target>`:

```bash
git diff origin/<target>..HEAD -- pubspec.yaml | grep '^[-+]version:'
```

If it isn't bumped, bump it the same way as earlier bumps in the history
and include it in the same commit (amend).

## Push

When all checks pass, show a short summary (target branch, commit subject,
checks passed) and push:

```bash
git push origin HEAD:refs/for/<target>          # Gerrit
git push -u origin HEAD && gh pr create --base <target>   # GitHub
```

Report the change / PR URL from the output.

## After the push: offer to log time in Redmine

Only after a successful push. Take the ticket number from the commit
subject (`Development #<id>` / `Bug #<id>`). Follow the `redmine` skill
(installed in the same plugin) and its rules, including its first-time
setup; don't call the API any other way. If the redmine skill isn't
available, skip this step.

1. `<redmine skill dir>/scripts/redmine.sh time --issue <id>` to show
   the time already logged on the ticket.
2. Ask with AskUserQuestion whether to log time now. Ask for the hours and
   the activity (default "Dev: Code"). Never guess the hours.
3. If yes: `redmine.sh log <id> <hours> --activity "..." --comment "<commit subject title>" --dry-run`,
   show the preview, confirm again with AskUserQuestion, then run it
   without `--dry-run` and report the time entry id.
4. If the script refuses (tracker isn't Bug/Development, or there's an
   error), report it and stop. The push itself is already done.

Don't change the ticket's status here unless the user asks. Status changes
go through the redmine skill's close flow.
