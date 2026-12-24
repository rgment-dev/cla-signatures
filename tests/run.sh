#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2154,SC2329
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
workflow="$here/../.github/workflows/cla.yml"

# The script lives in the workflow, so a reusable workflow needs no checkout of this repository.
script=$(awk '
  /^      - id: cla$/ { found = 1 }
  found && /^        run: \|$/ { body = 1; next }
  body && /^          / { sub(/^          /, ""); print; next }
  body && /^$/ { print; next }
  body { exit }
' "$workflow")
[ -n "$script" ] || { echo "x  the script could not be read out of the workflow"; exit 1; }

CLA_LIBRARY=1
# bash 3.2 on macOS cannot source a process substitution.
lib=$(mktemp)
event=$(mktemp)
trap 'rm -f "$lib" "$event"' EXIT
printf '%s\n' "$script" > "$lib"
# shellcheck disable=SC1090
source "$lib"
set +e

failed=0
same() {
  if [ "$2" == "$3" ]; then
    printf 'ok %s\n' "$1"
  else
    printf 'x  %s\n--- wanted\n%s\n--- got\n%s\n' "$1" "$3" "$2"
    failed=1
  fi
}

commits='[
  {"commit": {"authors": {"nodes": [
    {"email": "r@example.com", "name": "R", "user": {"databaseId": 1, "login": "rgdevment"}},
    {"email": "private@example.com", "name": "New Person", "user": {"databaseId": 99, "login": "newbie"}},
    {"email": "bot@tool.example", "name": "Some Tool", "user": null}]}}},
  {"commit": {"authors": {"nodes": [
    {"email": "Unlinked@Example.com", "name": "Unlinked", "user": null}]}}},
  {"commit": {"authors": {"nodes": [
    {"email": "r@example.com", "name": "R", "user": {"databaseId": 1, "login": "rgdevment"}},
    {"email": "old@example.com", "name": "Old", "user": {"databaseId": 42, "login": "olduser"}}]}}}
]'

people_seen=$(people <<< "$commits")
same "every author and co-author, once" "$people_seen" "$(printf '%s\n' \
  $'account\t1\trgdevment' \
  $'account\t42\tolduser' \
  $'account\t99\tnewbie' \
  $'email\tbot@tool.example\tSome Tool' \
  $'email\tunlinked@example.com\tUnlinked' | sort -u -t $'\t' -k1,2)"

GITHUB_EVENT_PATH=$event
printf '{"pull_request": {"number": 5, "user": {"id": 7, "login": "alice"}}}' > "$event"
same "whoever opened the pull request is named" "$(opener)" $'account\t7\talice'
printf '{"issue": {"number": 5, "user": {"id": 7, "login": "alice"}}, "comment": {}}' > "$event"
same "and named the same from a comment" "$(opener)" $'account\t7\talice'

ALLOWLIST='rgdevment, dependabot[bot] ,ci-*'
allowed rgdevment && a=yes || a=no
same "an exact login is allowed" "$a" yes
allowed 'dependabot[bot]' && a=yes || a=no
same "brackets are part of the name" "$a" yes
allowed dependabotb && a=yes || a=no
same "brackets are not a character class" "$a" no
allowed ci-runner && a=yes || a=no
same "a star matches the rest" "$a" yes
allowed rgdevment2 && a=yes || a=no
same "a prefix is not the name" "$a" no

ALLOWLIST='id:1,dependabot[bot]'
allowed renamed 1 && a=yes || a=no
same "an account number is allowed under any login" "$a" yes
allowed rgdevment 999 && a=yes || a=no
same "somebody else on the old login is not" "$a" no
allowed renamed 12 && a=yes || a=no
same "a number that starts the same is not the number" "$a" no
allowed renamed && a=yes || a=no
same "no number is no match" "$a" no
ALLOWLIST='id:'
allowed renamed '' && a=yes || a=no
same "an empty number lets nobody through" "$a" no

exempt=$(awk '/^      allowlist:$/ { found = 1 } found && /^        default: / { print $2; exit }' "$workflow")
same "nobody is exempt by a login that can be renamed" \
  "$(tr ',' '\n' <<< "$exempt" | grep -vE '^id:[0-9]+$|\[bot\]$')" ""

ALLOWLIST='rgdevment, dependabot[bot] ,ci-*'

signatures='{"signedContributors": [{"name": "olduser", "id": 42}]}'
everyone=$({ printf '%s\n' "$people_seen"; opener; } | sort -u -t $'\t' -k1,2)
same "who still owes a signature" "$(unsigned "$signatures" <<< "$everyone")" "$(printf '%s\n' \
  $'account\t7\talice' \
  $'account\t99\tnewbie' \
  $'email\tbot@tool.example\tSome Tool' \
  $'email\tunlinked@example.com\tUnlinked')"
same "nobody owes anything on an empty pull request" "$(unsigned "$signatures" <<< "")" ""

# What the Contents API hands back: base64 broken every 60 characters.
long=$(jq -n '{signedContributors: [range(5) | {name: "someone\(.)", id: ., comment_id: 1, created_at: "x", repoId: 1, pullRequestNo: 1}]}')
wrapped=$(printf '%s\n' "$long" | base64 | tr -d '\n' | fold -w 60)
file=$(jq -n --arg content "$wrapped" '{content: $content, sha: "abc"}')
same "a wrapped file decodes" "$(decoded <<< "$file" | jq -c '.signedContributors | length')" 5

same "the phrase signs" "$(printf 'I have read the CLA Document and I hereby sign the CLA' | plain)" \
  "i have read the cla document and i hereby sign the cla"
same "case, spacing and a full stop do not" \
  "$(printf '  I have read the CLA document  and I hereby sign the CLA.\n' | plain)" \
  "i have read the cla document and i hereby sign the cla"
same "a different sentence does not sign" "$(printf 'I have read the CLA' | plain)" "i have read the cla"

NOT_SIGNED="Sign it." SIGN_PHRASE="I sign" DOCUMENT_URL="https://example.com/CLA.md"
said=$(worded "$(unsigned "$signatures" <<< "$everyone")")
same "the comment carries its marker first" "$(head -1 <<< "$said")" "$marker"
same "the comment names an account by mention" "$(grep -c '^- @alice$' <<< "$said")" 1
same "an address is never mentioned as a login" "$(grep -c '@bot@tool' <<< "$said")" 0
same "the phrase is quoted" "$(grep -c '^> I sign$' <<< "$said")" 1

same "a minimum split over two lines is still the minimum" \
  "$(printf 'A signature of version 1.3 or\nlater counts.\n' | minimum_in)" 1.3
same "and so is one split before its number" "$(printf 'signature of version\n1.4 or later\n' | minimum_in)" 1.4
same "the version signed may be split too" "$(printf 'Agreement, version\n1.6.\n' | version_in)" 1.6

hostile=$'email\ta`@victim`@x.example\t`[free](https://evil.example) <img src=x> @victim'
said=$(worded "$hostile")
# shellcheck disable=SC2016
same "a name or an address out of a commit stays inside code" "$(tail -1 <<< "$said")" \
  '- `[free](https://evil.example) <img src=x> @victim`, whose address `a@victim@x.example` belongs to no GitHub account and so cannot sign: add it to an account, or take the commit or its credit line out'
# shellcheck disable=SC2016
same "a name made of nothing but backticks is someone" \
  "$(worded $'email\tx@x.example\t```' | tail -1 | cut -d, -f1)" '- `someone`'

listed='[{"commit": {"authors": {"totalCount": 1, "nodes": [{"email": "a@example.com"}]}}}]'
same "commits whose authors are all listed go through" "$(all_listed <<< "$listed" | jq length)" 1
all_listed <<< "${listed/: 1,/: 2,}" > /dev/null 2>&1 && a=yes || a=no
same "a commit with more authors than were listed is refused" "$a" no

MINIMUM_VERSION=
same "with no minimum, an unversioned signature still counts" \
  "$(standing '{"signedContributors": [{"id": 42}]}' 42)" signed
same "and nobody who never signed is let through" \
  "$(standing '{"signedContributors": [{"id": 42}]}' 7)" unsigned

MINIMUM_VERSION=1.6
ledger_mixed='{"signedContributors": [
  {"id": 42},
  {"id": 43, "version": "1.3"},
  {"id": 44, "version": "1.3"}, {"id": 44, "version": "1.6"},
  {"id": 45, "version": "1.10"},
  {"id": 46, "version": "1.9"}, {"id": 46, "version": "1.5"}]}'
same "an unversioned signature is older than any minimum" "$(standing "$ledger_mixed" 42)" $'outdated\tlegacy'
same "a version below the minimum is outdated" "$(standing "$ledger_mixed" 43)" $'outdated\t1.3'
same "a newer signature beside an old one counts" "$(standing "$ledger_mixed" 44)" signed
same "versions compare as numbers, so 1.10 is above 1.6" "$(standing "$ledger_mixed" 45)" signed
same "the highest of several old versions is named" \
  "$(MINIMUM_VERSION=2.0 standing "$ledger_mixed" 46)" $'outdated\t1.9'

owe_mixed=$(unsigned "$ledger_mixed" <<< "$(printf '%s\n' \
  $'account\t42\tolduser' $'account\t43\tthree' $'account\t44\tsix' $'account\t7\talice')")
same "who still owes, with the version each one signed" "$owe_mixed" "$(printf '%s\n' \
  $'account\t42\tolduser\tlegacy' \
  $'account\t43\tthree\t1.3' \
  $'account\t7\talice')"
same "an old signature makes the status required" "$(status_of "$owe_mixed")" required
same "required wins over someone who never signed" \
  "$(status_of "$(printf '%s\n' $'account\t7\talice' $'account\t43\tthree\t1.3')")" required
same "only people who never signed make it pending" "$(status_of $'account\t7\talice')" pending
same "nobody owing makes it signed" "$(status_of "")" signed

CURRENT=1.7
said=$(worded "$owe_mixed")
same "an old signature is told which version it signed" \
  "$(grep -c '^- @three signed version 1.3; version 1.6 changed what the signature grants and needs a new one. The same comment signs it.$' <<< "$said")" 1
same "an unversioned one is told it signed an earlier version" "$(grep -c '^- @olduser signed an earlier version; ' <<< "$said")" 1
same "someone who never signed is still named plainly" "$(grep -c '^- @alice$' <<< "$said")" 1

same "the version is read from the agreement's header" \
  "$(printf '# CLA\n\nCoPanda Individual Contributor License Agreement, version 1.6.\n\nA later version 2.0 is mentioned.\n' | version_in)" 1.6
same "a document with no version reads as none" "$(printf '# CLA\n' | version_in)" ""
versioned 1.6 && a=yes || a=no
same "a dotted number is a version" "$a" yes
versioned v1.6 && a=yes || a=no
same "a leading v is not" "$a" no
versioned 1 && a=yes || a=no
same "a bare number is not" "$a" no

same "the minimum is read from the sentence that names it" \
  "$(printf 'Agreement, version 1.7.\n\nA signature of version 1.6 or later counts.\n' | minimum_in)" 1.6
same "a document that names no minimum has none" "$(printf 'Agreement, version 1.7.\n' | minimum_in)" ""

GITHUB_REPOSITORY=owner/repo
gh() { printf '{"content": "%s", "sha": "f00d"}' "$(printf 'Agreement, version 1.7.\n\nA signature of version 1.6 or later counts.\n' | base64 | tr -d '\n')"; }
same "the version, the text's fingerprint and the minimum come from the document" \
  "$(DOCUMENT_PATH=CLA.md current_version)" $'1.7\tf00d\t1.6'
gh() { printf '{"content": "%s", "sha": "f00d"}' "$(printf 'Agreement, version 1.6.\n' | base64 | fold -w 60)"; }
same "with no minimum named, only the version and fingerprint" \
  "$(DOCUMENT_PATH=CLA.md current_version)" $'1.6\tf00d\t'
same "no document gives nothing to record" "$(DOCUMENT_PATH='' current_version)" ""
gh() { printf '{"content": "%s", "sha": "f00d"}' "$(printf 'Agreement.\n' | base64)"; }
DOCUMENT_PATH=CLA.md current_version > /dev/null 2>&1 && a=yes || a=no
same "a document that names no version is refused" "$a" no

# Version 1.5 was on main when the comment was made; 1.6 came later and asks for 1.6.
document() { printf '{"content": "%s", "sha": "%s"}' "$(printf '%b' "$1" | base64 | tr -d '\n')" "$2"; }
gh() {
  case "$*" in
    *"commits?until=2026-01-02T00:00:00Z&per_page=1"*) printf '[{"sha": "then"}]' ;;
    *"commits?until="*) printf '[]' ;;
    *"CLA.md?ref=then"*) document 'Agreement, version 1.5.\n' old ;;
    *"contents/CLA.md"*) document 'Agreement, version 1.6.\n\nA signature of version 1.6 or later counts.\n' new ;;
    *"-X PUT"*) for a in "$@"; do case $a in content=*) base64 -d <<< "${a#content=}" > "$recorded" ;; esac; done ;;
    *"cla-signatures/contents/"*) document '{"signedContributors": []}' ledger ;;
    *) printf 'unexpected: %s\n' "$*" >&2; return 1 ;;
  esac
}
same "the version signed is the one on main at that moment" \
  "$(DOCUMENT_PATH=CLA.md version_at 2026-01-02T00:00:00Z)" $'1.5\told\t'
DOCUMENT_PATH=CLA.md version_at 1999-01-01T00:00:00Z > /dev/null 2>&1 && a=yes || a=no
same "a moment before the first commit is refused" "$a" no
same "a caller with no document has no version to look for" "$(DOCUMENT_PATH='' version_at 2026-01-02T00:00:00Z)" ""

recorded=$(mktemp)
trap 'rm -f "$lib" "$event" "$recorded"' EXIT
jq -n '{issue: {number: 5, user: {id: 7, login: "alice"}}, repository: {id: 3},
  comment: {id: 9, body: "I sign", created_at: "2026-01-02T00:00:00Z", user: {id: 7, login: "alice"}}}' > "$event"
(
  DOCUMENT_PATH=CLA.md NUMBER=5 CURRENT=1.6 CURRENT_TEXT=new MINIMUM_VERSION=1.6 ALLOWLIST=
  SIGNATURES_REPOSITORY=owner/cla-signatures SIGNATURES_TOKEN=x PROJECT=repo
  commits() { echo '[]'; }
  rerun() { :; }
  sign 2> /dev/null
)
same "a late run records the version of the comment, not today's" \
  "$(jq -c '.signedContributors[0] | [.id, .version, .document_sha]' "$recorded")" '[7,"1.5","old"]'
unset -f gh

MINIMUM_VERSION=
versions_hold "" 2> /dev/null && a=yes || a=no
same "no minimum needs no version" "$a" yes
MINIMUM_VERSION=1.6
versions_hold 1.7 2> /dev/null && a=yes || a=no
same "a minimum at or below the current version holds" "$a" yes
versions_hold 1.5 2> /dev/null && a=yes || a=no
same "a minimum above the current version is refused" "$a" no
versions_hold "" 2> /dev/null && a=yes || a=no
same "a minimum without a document to read is refused" "$a" no
MINIMUM_VERSION=v1.6
versions_hold 1.7 2> /dev/null && a=yes || a=no
same "a minimum that is not a version is refused" "$a" no
MINIMUM_VERSION=

exit $failed
