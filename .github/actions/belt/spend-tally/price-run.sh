#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/belt/spend-tally/price-run.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The money cost of one agent run (feature 015 FR-009, contracts/prices-and-budgets.md), from the
# run's `agent_usage.json` and the price table the install projected.
#
#   model  primary_model, else aw_info.json's model unless that is `per-agent`
#   date   the run's start (aw_info.json created_at, else RUN_STARTED_AT), as a UTC date
#   price  the model's entry with the latest `from` on or before that date; a dated snapshot
#          (`claude-haiku-4-5-20251001`, as the provider reports an alias) takes its alias's
#          entries when the table has none under the dated name (live check T015, 12/12/2026)
#   cost   (input*in + output*out + cache_read*cr + cache_write*cw) / 1e6, in the entry's currency
#
# A run with no usage or no price has a null cost and a reason, never 0: a total that took it for
# 0 would read as cheaper than it was.
#
# Usage: price-run.sh USAGE_FILE [INFO_FILE], or both in the environment. Environment:
# PRICES_JSON, the table as `{"<model>": [{from, currency, input, output, cacheRead, cacheWrite}]}`;
# RUN_STARTED_AT, used when the info file has no start time. Prints one JSON object:
# {model, date, cost, currency, credits, reason}, reason `priced`, `no-price` or `no-usage`.
set -euo pipefail

usage_file="${1:-${USAGE_FILE:-}}"
info_file="${2:-${INFO_FILE:-}}"
: "${usage_file:?the agent_usage.json of the run is required}"
prices="${PRICES_JSON:-}"
[ -n "$prices" ] || prices='{}'

usage='null'
if [ -s "$usage_file" ] && jq -e 'type == "object"' "$usage_file" >/dev/null 2>&1; then
  usage="$(jq -c . "$usage_file")"
fi
info='{}'
if [ -n "$info_file" ] && [ -s "$info_file" ] && jq -e 'type == "object"' "$info_file" >/dev/null 2>&1; then
  info="$(jq -c . "$info_file")"
fi

jq -nc --argjson usage "$usage" --argjson info "$info" --argjson prices "$prices" --arg started "${RUN_STARTED_AT:-}" '
  def number: if type == "number" then . else null end;
  (($usage // {}).primary_model // null) as $primary
  | ([$primary, ($info.model // empty | select(. != "per-agent"))] | map(select(type == "string" and . != "")) | .[0]) as $model
  | ((($info.created_at // $started) // "") | tostring | .[0:10]) as $date
  | (($usage // {}).ai_credits | number) as $credits
  | if $usage == null or (["input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens"] | all(. as $key | ($usage[$key] | number) == null)) then
      {model: $model, date: $date, cost: null, currency: null, credits: $credits, reason: "no-usage"}
    else
      (($model // "") as $name
        | ($prices[$name] // (if ($name | test("-[0-9]{8}$")) then $prices[$name | sub("-[0-9]{8}$"; "")] else null end) // [])) as $entries
      | ([$entries[] | select(.from <= $date)] | sort_by(.from) | last) as $price
      | if $price == null or $date == "" then
          {model: $model, date: $date, cost: null, currency: null, credits: $credits, reason: "no-price"}
        else
          {model: $model, date: $date,
           cost: ((($usage.input_tokens // 0) * $price.input + ($usage.output_tokens // 0) * $price.output
                   + ($usage.cache_read_tokens // 0) * $price.cacheRead + ($usage.cache_write_tokens // 0) * $price.cacheWrite) / 1000000),
           currency: $price.currency, credits: $credits, reason: "priced"}
        end
    end'
