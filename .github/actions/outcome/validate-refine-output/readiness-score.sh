#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/outcome/validate-refine-output/readiness-score.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# Read refine's readiness record from the agent's output artefact (feature 016 FR-001, FR-003).
# The agent scores four fixed parts from 0 to 25 in one fenced `readiness` block of its comment on
# the issue; this script adds them up, so the total is the workflow's, never the model's.
#
# Prints one line of JSON:
#   {"score": <0..100>, "parts": [{"name", "score", "reason"}, ...]}   a usable record
#   {"score": "none", "why": "..."}                                     anything else
# The score is `none` when the block is absent or doubled, its JSON is invalid, a part is missing,
# unknown or repeated, or a score is not a whole number from 0 to 25. A reason is one line of at
# most 200 characters with `>` replaced, so it cannot close a marker or a comment it is quoted in.
#
# Usage: readiness-score.sh OUTPUT_FILE ISSUE_NUMBER

set -euo pipefail

output_file="$1"
issue_number="$2"

if [ ! -f "$output_file" ] || ! jq -e '.items | arrays' "$output_file" >/dev/null 2>&1; then
  echo '{"score":"none","why":"the agent output could not be read"}'
  exit 0
fi

# No apostrophes in the program: it is one single-quoted shell argument.
jq -c --arg issue "$issue_number" '
  # Every fenced block whose info string is `readiness`, as its text. An unclosed fence is no block.
  def readiness_blocks:
    (gsub("\r"; "") | split("\n")) as $lines
    | (reduce $lines[] as $line ({open: false, cur: [], out: []};
        if .open then
          if ($line | test("^ {0,3}```[ \t]*$")) then .out += [.cur | join("\n")] | .open = false | .cur = []
          else .cur += [$line] end
        elif ($line | test("^ {0,3}```readiness[ \t]*$")) then .open = true
        else . end)).out;

  def none($why): {score: "none", why: $why};

  ["problem", "criteria", "scope", "information"] as $names
  | [.items[]
      | select(.type == "add_comment" and
          (.item_number == null or (.item_number | tostring) == $issue) and
          (.body | type == "string"))
      | .body | readiness_blocks[]] as $blocks
  | if ($blocks | length) == 0 then none("no readiness block")
    elif ($blocks | length) > 1 then none("more than one readiness block")
    else
      (try ($blocks[0] | fromjson) catch null) as $record
      | if ($record | type) != "object" or ($record.parts | type) != "array" then none("the readiness block is not a JSON object with a parts list")
        elif any($record.parts[]; type != "object") then none("a part is not an object")
        elif ([$record.parts[].name] | sort) != ($names | sort) then none("the parts are not exactly problem, criteria, scope and information")
        elif any($record.parts[]; (.score | type) != "number" or .score < 0 or .score > 25 or (.score | floor) != .score) then none("a part is not scored with a whole number from 0 to 25")
        else
          [$names[] as $name | $record.parts[] | select(.name == $name)
            | {name, score, reason: ((.reason // "") | tostring | gsub("[\r\n\t]+"; " ") | .[0:200] | gsub(">"; "&gt;"))}] as $parts
          | {score: ([$parts[].score] | add), parts: $parts}
        end
    end
' "$output_file"
