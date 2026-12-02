# claude-skills

My Claude Code skills for work and personal use, packaged as a plugin
marketplace. Each group is its own plugin, so you install only the ones you
need.

| Plugin | Skills |
|---|---|
| `work-skills` | `push-pr`, `testing-release`, `redmine` |
| `personal-skills` | (none yet) |

## Install

In Claude Code:

```
/plugin marketplace add starlit-comet/claude-skills
/plugin install work-skills@starlit-skills
/plugin install personal-skills@starlit-skills
```

Restart Claude Code, then check `/skills`.

Update later with `/plugin marketplace update starlit-skills`.

## First-time setup

No company details or credentials are stored here. Each skill asks for what
it needs the first time it runs and saves it on your machine only:

| Skill | Asks for | Saved in |
|---|---|---|
| `redmine` | Redmine URL, API key (you paste the key into the file yourself) | `~/.config/redmine.env` |
| `testing-release` | Gerrit reviewers / cc per repo | `~/.config/claude-skills/reviewers.conf` |
| `push-pr` | nothing (reads git config) | none |

See `plugins/work-skills/reviewers.conf.example` for the reviewers format.

Requirements: `git`, `bash`, `curl`, `jq`.

## Adding a skill

1. Add `plugins/<work|personal>-skills/skills/<name>/SKILL.md`.
2. Bump `version` in that plugin's `.claude-plugin/plugin.json`.
3. Commit and push, then run `/plugin marketplace update starlit-skills`.

To add a new group, create `plugins/<group>/` with its own
`.claude-plugin/plugin.json` and add an entry to
`.claude-plugin/marketplace.json`.
