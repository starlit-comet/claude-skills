#!/usr/bin/env bash
# Redmine REST API helper for Claude Code.
# Config: ~/.config/redmine.env (or $REDMINE_ENV) with REDMINE_URL and REDMINE_API_KEY.
# Write commands (update, log) accept --dry-run, which prints the request
# instead of sending it. Setting REDMINE_DRY_RUN=1 forces dry-run for all writes.
set -euo pipefail

ENV_FILE="${REDMINE_ENV:-$HOME/.config/redmine.env}"
if [[ -z "${REDMINE_URL:-}" || -z "${REDMINE_API_KEY:-}" ]]; then
  [[ -f "$ENV_FILE" ]] || { echo "error: $ENV_FILE not found (needs REDMINE_URL, REDMINE_API_KEY)" >&2; exit 2; }
  # shellcheck disable=SC1090
  set -a; source "$ENV_FILE"; set +a
fi
: "${REDMINE_URL:?REDMINE_URL not set}"
: "${REDMINE_API_KEY:?REDMINE_API_KEY not set}"
REDMINE_URL="${REDMINE_URL%/}"
DRY_RUN="${REDMINE_DRY_RUN:-0}"

die() { echo "error: $*" >&2; exit 1; }

# api METHOD PATH [JSON_BODY]
api() {
  local method="$1" path="$2" body="${3:-}"
  if [[ "$method" != "GET" && "$DRY_RUN" == "1" ]]; then
    echo "[dry-run] $method $REDMINE_URL$path"
    [[ -n "$body" ]] && jq . <<<"$body"
    return 0
  fi
  local args=(-sS --max-time 30 -X "$method" -H "X-Redmine-API-Key: $REDMINE_API_KEY"
              -w $'\n%{http_code}')
  # This Redmine (Rails 2 / Ruby 1.8) ignores JSON request bodies, so send
  # {"obj":{"k":v}} as form fields obj[k]=v.
  if [[ -n "$body" ]]; then
    local field
    while IFS= read -r -d '' field; do args+=(--data-urlencode "$field"); done < <(
      jq -j 'to_entries[] as $o | $o.value | to_entries[] | "\($o.key)[\(.key)]=\(.value)\u0000"' <<<"$body")
  fi
  local out code
  out=$(curl "${args[@]}" "$REDMINE_URL$path")
  code="${out##*$'\n'}"; out="${out%$'\n'*}"
  if [[ "$code" -ge 400 ]]; then
    echo "error: HTTP $code from $method $path" >&2
    [[ -n "$out" ]] && echo "$out" >&2
    exit 1
  fi
  printf '%s\n' "$out"
}

# resolve NAME_OR_ID PATH JQ_ARRAY  -> prints id (case-insensitive name match)
resolve() {
  local val="$1" path="$2" arr="$3"
  if [[ "$val" =~ ^[0-9]+$ ]]; then echo "$val"; return; fi
  local id
  id=$(api GET "$path" | jq -r --arg n "$val" "$arr | map(select((.name|ascii_downcase) == (\$n|ascii_downcase))) | .[0].id // empty")
  [[ -n "$id" ]] || die "no match for '$val' in $path (run the matching list command to see options)"
  echo "$id"
}

# Writes are only allowed on issues whose tracker is in this list
# (comma-separated, case-insensitive). Override in redmine.env if your role changes.
WRITE_TRACKERS="${REDMINE_WRITE_TRACKERS:-Bug,Development}"

# require_writable ISSUE_ID -> exits unless the issue's tracker is allowed
require_writable() {
  local id="$1" tracker
  tracker=$(api GET "/issues/$id.json" | jq -r '.issue.tracker.name')
  local t; IFS=',' read -ra allowed <<<"$WRITE_TRACKERS"
  for t in "${allowed[@]}"; do
    [[ "${tracker,,}" == "$(echo "$t" | xargs | tr '[:upper:]' '[:lower:]')" ]] && return 0
  done
  die "refusing to modify #$id: tracker is '$tracker'; writes are allowed only on: $WRITE_TRACKERS"
}

# tracker_ids "Bug,Development" -> "1%7C13" (names or ids, for tracker_id=)
tracker_ids() {
  local list="$1" t ids=() all
  all=$(api GET /trackers.json)
  IFS=',' read -ra names <<<"$list"
  for t in "${names[@]}"; do
    t=$(echo "$t" | xargs)
    if [[ "$t" =~ ^[0-9]+$ ]]; then ids+=("$t"); continue; fi
    local id
    id=$(jq -r --arg n "$t" '.trackers[] | select((.name|ascii_downcase)==($n|ascii_downcase)) | .id' <<<"$all")
    [[ -n "$id" ]] || die "no tracker named '$t' (run: trackers)"
    ids+=("$id")
  done
  local IFS='|'; echo "${ids[*]}" | sed 's/|/%7C/g'
}

# my_entries FROM TO [EXTRA_QUERY] -> JSON array of all my time entries (paged)
my_entries() {
  local from="$1" to="$2" extra="${3:-}" off=0 acc='[]' page n total
  while :; do
    page=$(api GET "/time_entries.json?user_id=me&from=$from&to=$to&limit=100&offset=$off$extra")
    acc=$(jq -s '.[0] + .[1].time_entries' <(echo "$acc") <(echo "$page"))
    n=$(jq '.time_entries | length' <<<"$page"); total=$(jq '.total_count // 0' <<<"$page")
    off=$((off + n))
    [[ "$n" -eq 0 || "$off" -ge "$total" ]] && break
  done
  echo "$acc"
}

usage() {
  cat <<'EOF'
Usage: redmine.sh <command> [args]

Read:
  me                                  Current user
  issue <id> [--journals]             Show an issue (optionally with history)
  issues [--all|--mine] [--project P] [--status open|closed|*] [--limit N]
         [--tracker "Bug,Development"] [--any-tracker]
                                      List issues (default: assigned to me, open,
                                      Bug and Development only)
  statuses | activities | priorities | trackers | projects
  members <project>                   Users that can be assigned in a project
  time [--from YYYY-MM-DD] [--to YYYY-MM-DD] [--issue ID] [--all-users]
                                      Time entries (default: mine, today)
  timesheet [--from YYYY-MM-DD] [--to YYYY-MM-DD]
                                      Estimate vs logged per ticket, per-day totals,
                                      open Bug/Development tickets with no time
                                      (default: Monday of last week .. today)

Write (add --dry-run to preview without sending):
  update <id> [--status S] [--note TEXT] [--done PCT] [--assign USER_ID|me]
              [--priority P] [--subject TEXT] [--estimated HOURS] [--dry-run]
  log <issue_id> <hours> [--activity A] [--comment TEXT] [--date YYYY-MM-DD] [--dry-run]

Close flow (Development tickets assigned to you):
  close-plan <id>                     Read-only: current state + remaining steps
  close-step <id> [--dry-run] [--time-confirmed]
                                      Do exactly the next step, then verify.
                                      Exit 4 = needs time-log confirmation before Closed.
EOF
}

cmd="${1:-help}"; shift || true

case "$cmd" in
  me)
    api GET /users/current.json | jq '.user | {id, login, firstname, lastname, mail}' ;;

  issue)
    id="${1:?issue id required}"; shift
    inc="?include=relations,children"
    [[ "${1:-}" == "--journals" ]] && inc="$inc,journals"
    api GET "/issues/$id.json$inc" | jq '.issue | {
      id, subject, project: .project.name, tracker: .tracker.name,
      status: .status.name, priority: .priority.name,
      author: .author.name, assigned_to: .assigned_to.name,
      done_ratio, estimated_hours, spent_hours, start_date, due_date,
      created_on, updated_on, description,
      children: [.children[]? | {id, subject}],
      journals: [.journals[]? | {user: .user.name, created_on, notes,
                 changes: [.details[]? | {name, old_value, new_value}]}]
    } | with_entries(select(.value != null and .value != []))' ;;

  issues)
    # Default: only the trackers in WRITE_TRACKERS (Bug, Development).
    q="assigned_to_id=me&status_id=open&limit=100&sort=updated_on:desc"
    trackers="$WRITE_TRACKERS"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --all) q="${q/assigned_to_id=me&/}" ;;
        --mine) ;;
        --project) q="$q&project_id=$2"; shift ;;
        --status) q="${q/status_id=open/status_id=$2}"; shift ;;
        --limit) q="${q/limit=100/limit=$2}"; shift ;;
        --tracker) trackers="$2"; shift ;;
        --any-tracker) trackers="" ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    if [[ -n "$trackers" ]]; then
      q="$q&tracker_id=$(tracker_ids "$trackers")"
    fi
    api GET "/issues.json?$q" | jq -r '"total: \(.total_count)",
      (.issues[] | "\(.tracker.name) #\(.id)\t[\(.status.name)]\t\(.done_ratio // 0)%\test=\(.estimated_hours // "-")h\t\(.project.name)\t\(.subject | gsub("&amp;";"&"))\t(\(.assigned_to.name // "-"))")' ;;

  statuses)   api GET /issue_statuses.json | jq -r '.issue_statuses[] | "\(.id)\t\(.name)\(if .is_closed then " (closed)" else "" end)"' ;;
  activities) api GET /enumerations/time_entry_activities.json | jq -r '.time_entry_activities[] | "\(.id)\t\(.name)\(if .is_default then " (default)" else "" end)"' ;;
  priorities) api GET /enumerations/issue_priorities.json | jq -r '.issue_priorities[] | "\(.id)\t\(.name)\(if .is_default then " (default)" else "" end)"' ;;
  trackers)   api GET /trackers.json | jq -r '.trackers[] | "\(.id)\t\(.name)"' ;;
  projects)   api GET "/projects.json?limit=100" | jq -r '.projects[] | "\(.id)\t\(.identifier)\t\(.name)"' ;;
  members)
    api GET "/projects/${1:?project required}/memberships.json?limit=100" \
      | jq -r '.memberships[] | select(.user) | "\(.user.id)\t\(.user.name)\t\([.roles[].name]|join(","))"' ;;

  time)
    today=$(date +%F); from="$today"; to="$today"; extra="&user_id=me"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --from) from="$2"; shift ;;
        --to) to="$2"; shift ;;
        --issue) extra="$extra&issue_id=$2"; shift ;;
        --all-users) extra="${extra/&user_id=me/}" ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    api GET "/time_entries.json?from=$from&to=$to&limit=100$extra" | jq -r '
      (.time_entries[] | "\(.spent_on)\t\(.hours)h\t#\(.issue.id // "-")\t\(.activity.name)\t\(.user.name)\t\(.comments)"),
      "total: \([.time_entries[].hours] | add // 0)h"' ;;

  timesheet)
    # Estimate vs logged per ticket, per-day totals, and open Bug/Development
    # tickets with nothing logged. Default range: Monday of last week .. today.
    today=$(date +%F)
    from=$(date -d "$(date -d "$today" +%F) -$(( $(date +%u) - 1 + 7 )) days" +%F); to="$today"
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --from) from="$2"; shift ;;
        --to) to="$2"; shift ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    entries=$(my_entries "$from" "$to")
    echo "== Time logged $from .. $to: $(jq '[.[].hours] | add // 0' <<<"$entries")h =="
    echo
    echo "-- Per ticket: estimate vs logged --"
    for id in $(jq -r '[.[].issue.id // empty] | unique | .[]' <<<"$entries"); do
      iss=$(api GET "/issues/$id.json" | jq '.issue')
      mine_all=$(my_entries 2000-01-01 2099-12-31 "&issue_id=$id" | jq '[.[].hours] | add // 0')
      jq -r --argjson e "$entries" --argjson mine "$mine_all" --arg id "$id" '
        . as $i
        | ($e | map(select((.issue.id|tostring) == $id))) as $mine_r
        | ($mine_r | map(.hours) | add // 0) as $inr
        | (.estimated_hours) as $est
        | "\(.tracker.name) #\(.id)  \(.subject | gsub("&amp;";"&"))  [\(.status.name), \(.done_ratio // 0)%]",
          "  estimate \($est // "none")\(if $est then "h" else "" end) | logged by me: \($mine)h total, \($inr)h in range | all users: \(.spent_hours // 0)h"
          + (if $est == null then "  -> NO ESTIMATE"
             elif $mine < $est then "  -> MISSING \(($est - $mine) * 100 | round / 100)h"
             elif $mine > $est then "  -> OVER by \(($mine - $est) * 100 | round / 100)h"
             else "  -> matches estimate" end),
          ($mine_r | sort_by(.spent_on)[] | "    \(.spent_on)  \(.hours)h  \(.activity.name)  \(.comments // "" | if . == "" then "(no comment)" else . end)")
      ' <<<"$iss"
    done
    noissue=$(jq '[.[] | select(.issue == null)]' <<<"$entries")
    if [[ "$(jq length <<<"$noissue")" -gt 0 ]]; then
      echo "(no ticket)"
      jq -r '.[] | "    \(.spent_on)  \(.hours)h  \(.activity.name)  \(.comments // "")"' <<<"$noissue"
    fi
    echo
    echo "-- Per day --"
    d="$from"
    while [[ ! "$d" > "$to" ]]; do
      h=$(jq --arg d "$d" '[.[] | select(.spent_on == $d) | .hours] | add // 0' <<<"$entries")
      dow=$(date -d "$d" +%a)
      flag=""
      if [[ "$dow" != "Sat" && "$dow" != "Sun" ]]; then
        [[ "$h" == "0" ]] && flag="  <- nothing logged"
      fi
      echo "$d $dow  ${h}h$flag"
      d=$(date -d "$d +1 day" +%F)
    done
    echo
    echo "-- Open $WRITE_TRACKERS tickets assigned to me with nothing logged by me --"
    open=$(api GET "/issues.json?assigned_to_id=me&status_id=open&limit=100&tracker_id=$(tracker_ids "$WRITE_TRACKERS")")
    for id in $(jq -r '.issues[].id' <<<"$open"); do
      n=$(api GET "/time_entries.json?user_id=me&issue_id=$id&limit=1" | jq '.total_count // 0')
      [[ "$n" -eq 0 ]] && jq -r --argjson id "$id" '.issues[] | select(.id == $id)
        | "\(.tracker.name) #\(.id)  \(.subject | gsub("&amp;";"&"))  [\(.status.name), \(.done_ratio // 0)%]  estimate \(.estimated_hours // "none")\(if .estimated_hours then "h" else "" end)"' <<<"$open"
    done
    ;;

  update)
    id="${1:?issue id required}"; shift
    [[ "$id" =~ ^[0-9]+$ ]] || die "issue id must be numeric"
    fields='{}'
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --status)    fields=$(jq --argjson v "$(resolve "$2" /issue_statuses.json .issue_statuses)" '.status_id=$v' <<<"$fields"); shift ;;
        --priority)  fields=$(jq --argjson v "$(resolve "$2" /enumerations/issue_priorities.json .issue_priorities)" '.priority_id=$v' <<<"$fields"); shift ;;
        --note)      fields=$(jq --arg v "$2" '.notes=$v' <<<"$fields"); shift ;;
        --done)      fields=$(jq --argjson v "$2" '.done_ratio=$v' <<<"$fields"); shift ;;
        --assign)    if [[ "$2" == "me" ]]; then a=$(api GET /users/current.json | jq .user.id); else a="$2"; fi
                     fields=$(jq --argjson v "$a" '.assigned_to_id=$v' <<<"$fields"); shift ;;
        --subject)   fields=$(jq --arg v "$2" '.subject=$v' <<<"$fields"); shift ;;
        --estimated) fields=$(jq --argjson v "$2" '.estimated_hours=$v' <<<"$fields"); shift ;;
        --dry-run)   DRY_RUN=1 ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    [[ "$fields" != '{}' ]] || die "nothing to update"
    require_writable "$id"
    body=$(jq -c '{issue: .}' <<<"$fields")
    if [[ "$DRY_RUN" == "1" ]]; then api PUT "/issues/$id.json" "$body"
    else api PUT "/issues/$id.json" "$body" >/dev/null
         echo "updated #$id"; "$0" issue "$id" | jq '{id, subject, status, assigned_to, done_ratio}'; fi ;;

  log)
    id="${1:?issue id required}"; hours="${2:?hours required}"; shift 2
    [[ "$id" =~ ^[0-9]+$ ]] || die "issue id must be numeric"
    [[ "$hours" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "hours must be a number like 1.5"
    require_writable "$id"
    entry=$(jq -n --argjson i "$id" --argjson h "$hours" '{issue_id:$i, hours:$h}')
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --activity) entry=$(jq --argjson v "$(resolve "$2" /enumerations/time_entry_activities.json .time_entry_activities)" '.activity_id=$v' <<<"$entry"); shift ;;
        --comment)  entry=$(jq --arg v "$2" '.comments=$v' <<<"$entry"); shift ;;
        --date)     entry=$(jq --arg v "$2" '.spent_on=$v' <<<"$entry"); shift ;;
        --dry-run)  DRY_RUN=1 ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    res=$(api POST /time_entries.json "$(jq -c '{time_entry: .}' <<<"$entry")")
    if [[ "$DRY_RUN" == "1" ]]; then echo "$res"
    else jq '.time_entry | {id, issue: .issue.id, hours, activity: .activity.name, spent_on, comments}' <<<"$res"; fi ;;

  close-plan|close-step)
    # Development-ticket close flow. close-plan is read-only; close-step does
    # exactly one step on the freshly fetched state, then re-reads to verify.
    id="${1:?issue id required}"; shift
    [[ "$id" =~ ^[0-9]+$ ]] || die "issue id must be numeric"
    time_ok=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --time-confirmed) time_ok=1 ;;
        *) die "unknown option $1" ;;
      esac; shift
    done
    # ordered steps: from_status|from_done|to_status|to_done
    STEPS=("Assigned|40|Dev In Progress|50" "Dev In Progress|50|Review|60" "Review|60|Resolved|70"
           "Resolved|70|Test in Progress|80" "Test in Progress|80|Tested|90" "Tested|90|Closed|100")
    j=$(api GET "/issues/$id.json")
    me_id=$(api GET /users/current.json | jq .user.id)
    tracker=$(jq -r .issue.tracker.name <<<"$j"); st=$(jq -r .issue.status.name <<<"$j")
    done_r=$(jq -r '.issue.done_ratio // 0' <<<"$j"); asg=$(jq -r '.issue.assigned_to.id // empty' <<<"$j")
    asg_name=$(jq -r '.issue.assigned_to.name // "nobody"' <<<"$j"); spent=$(jq -r '.issue.spent_hours // 0' <<<"$j")
    echo "#$id [$tracker] status=$st done=$done_r% assigned=$asg_name spent=${spent}h"
    [[ "$tracker" == "Development" ]] || die "close flow is only for Development tickets (this is '$tracker')"
    [[ "$asg" == "$me_id" ]] || die "ticket is assigned to $asg_name, not you"
    stl="${st,,}"
    # work out where we are: pre (set 40%), index into STEPS, or done
    start=-1; pre=0
    if [[ "$stl" == "closed" ]]; then echo "STATE: already Closed"; exit 0; fi
    if [[ "$stl" == "assigned" && "$done_r" != "40" ]]; then pre=1; start=0
    else
      for i in "${!STEPS[@]}"; do
        IFS='|' read -r fs fd _ _ <<<"${STEPS[$i]}"
        [[ "$stl" == "${fs,,}" && "$done_r" == "$fd" ]] && { start=$i; break; }
      done
    fi
    [[ $start -ge 0 ]] || die "unexpected state (status '$st', ${done_r}%): does not match any close step; stopping"

    if [[ "$cmd" == "close-plan" ]]; then
      echo "Remaining steps:"
      n=1
      [[ $pre == 1 ]] && { echo "  $n. %Done ${done_r} -> 40 (status stays Assigned)"; n=$((n+1)); }
      for ((i=start; i<${#STEPS[@]}; i++)); do
        IFS='|' read -r fs fd ts td <<<"${STEPS[$i]}"
        extra=""; [[ "$ts" == "Closed" ]] && extra="   <- pauses for time-log check (logged now: ${spent}h)"
        echo "  $n. $fs -> $ts, %Done $fd -> $td$extra"; n=$((n+1))
      done
      exit 0
    fi

    # close-step: one step only
    require_writable "$id"
    if [[ $pre == 1 ]]; then ts="$st"; td=40; fields=$(jq -n '{done_ratio:40}')
    else
      IFS='|' read -r _ _ ts td <<<"${STEPS[$start]}"
      if [[ "$ts" == "Closed" && $time_ok != 1 ]]; then
        echo "NEEDS_TIME_CONFIRMATION: logged ${spent}h on #$id; ask the user to log/confirm time, then rerun with --time-confirmed"
        exit 4
      fi
      sid=$(resolve "$ts" /issue_statuses.json .issue_statuses)
      fields=$(jq -n --argjson s "$sid" --argjson d "$td" '{status_id:$s, done_ratio:$d}')
    fi
    body=$(jq -c '{issue: .}' <<<"$fields")
    if [[ "$DRY_RUN" == "1" ]]; then echo "STEP: -> $ts, ${td}%"; api PUT "/issues/$id.json" "$body"; exit 0; fi
    api PUT "/issues/$id.json" "$body" >/dev/null
    sleep 3
    v=$(api GET "/issues/$id.json")
    vs=$(jq -r .issue.status.name <<<"$v"); vd=$(jq -r '.issue.done_ratio // 0' <<<"$v")
    if [[ "${vs,,}" != "${ts,,}" || "$vd" != "$td" ]]; then
      die "VERIFY FAILED on #$id: expected '$ts' ${td}%, Redmine now shows '$vs' ${vd}%; stopping"
    fi
    echo "OK: #$id now '$vs' ${vd}%" ;;

  help|-h|--help) usage ;;
  *) usage; exit 1 ;;
esac
