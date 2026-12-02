# Redmine skill for Claude Code

Lets Claude Code read and update Redmine tickets and log time through the
Redmine REST API.

Installed as part of the `work-skills` plugin (see the repo README).

Requires `bash`, `curl` and `jq`.

## Configure

Claude asks for the URL on first use and creates this file; you paste the
key in yourself. Or create `~/.config/redmine.env` by hand (never commit it):

```
REDMINE_URL=https://redmine.example.com
REDMINE_API_KEY=<your key from Redmine → My account → API access key>
```

```bash
chmod 600 ~/.config/redmine.env
```

The Redmine REST API must be enabled (Administration → Settings → API).

## Use

Ask Claude things like "show my open tickets", "log 2h on #1234 for
development", or "move #1234 to Resolved with a note". Before every write,
Claude shows a `--dry-run` preview and waits for you to confirm.

Set `REDMINE_DRY_RUN=1` in the environment to block all writes.

Writes are allowed only on tickets whose tracker is `Bug` or `Development`
(override with `REDMINE_WRITE_TRACKERS=Bug,Development,...` in `redmine.env`).
