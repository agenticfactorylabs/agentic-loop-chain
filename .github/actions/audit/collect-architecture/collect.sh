#!/usr/bin/env bash
# Managed by @software-factory-dev/loop@0.5.1. Source: payload/actions/audit/collect-architecture/collect.sh. Profile digest: 533f501f068f. Update with `software-factory update --force`; consumer edits may be overwritten.
#
# The code audit's architecture facts, computed before its agent starts (feature 015 FR-014,
# contracts/architecture-scan.md). Stack-blind: every fact about a language comes from the stack
# packs' values (`sourceFiles`, `imports`, `testFiles`, `generatedFiles`), projected into the
# worker's env at install, and every rule from the profile (`audit.architecture`). Nothing leaves
# the runner: no forge call, no model, no network; git and the checkout only.
#
# What it writes, each list capped at MAX_FACTS with its total exact:
#   modules    each module's source and test file counts
#   edges      module-to-module import counts
#   cycles     modules that import each other round a loop (strongly connected components)
#   breaches   an import from one declared layer into a layer it may not import
#   untested   modules with source files and no test file
#   largest    source files by line count
#   churn      files by the number of commits that changed them in the last CHURN_DAYS days
#   notScanned source files in a language no pack reads (FR-015)
#   complete   false when a step failed, so the agent says its facts are partial
#
# Reads:
#   ROOT               the checkout (default .)
#   OUTPUT             where the JSON goes (default /tmp/gh-aw/agent/architecture.json)
#   SOURCE_FILES, IMPORT_STATEMENTS, IMPORT_SPECIFIERS, IMPORT_RESOLVE
#                      one value per pack that reads imports, in the same order, joined by " %% "
#   TEST_FILES, GENERATED_FILES
#                      extended regular expressions, the packs' alternatives together
#   LAYERS             "name=<regex>>may,may" per layer, joined by " %% "; empty is no layer check
#   MODULE_DEPTH       directory depth that makes a module; empty takes each MODULE_ROOTS entry
#                      and the directory under it
#   MODULE_ROOTS       the profile's project paths, joined by " %% "
#   CHURN_DAYS         default 90
#   MAX_FACTS          default 50
# Writes: OUTPUT, and cycles=, breaches=, untested=, complete= to GITHUB_OUTPUT. Never fails on
# what it finds; only a missing ROOT is an error.
set -uo pipefail

root="${ROOT:-.}"
output="${OUTPUT:-/tmp/gh-aw/agent/architecture.json}"
max="${MAX_FACTS:-50}"
case "$max" in '' | *[!0-9]*) max=50 ;; esac
days="${CHURN_DAYS:-90}"
case "$days" in '' | *[!0-9]*) days=90 ;; esac
depth="${MODULE_DEPTH:-}"
case "$depth" in *[!0-9]*) depth="" ;; esac
[ -d "$root" ] || { echo "::error::collect-architecture: ROOT '$root' is not a directory" >&2; exit 1; }
root="$(cd "$root" && pwd)"
mkdir -p "$(dirname "$output")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

complete=true
partial() {
  echo "::warning::collect-architecture: $1; the facts are partial."
  complete=false
}

# One value per line, from the env's " %% "-joined form.
split_values() {
  [ -n "$1" ] || return 0
  printf '%s\n' "$1" | awk 'BEGIN { RS = "\n" } { n = split($0, parts, / %% /); for (i = 1; i <= n; i++) print parts[i] }'
}

# The number of a regular expression's parenthesised groups: every "(" outside a bracket
# expression. The pack values carry no backslash, so no "(" is escaped.
group_count() {
  printf '%s' "$1" | sed -E 's/\[:[a-z]+:\]//g; s/\[[^]]*\]//g' | tr -cd '(' | wc -c | tr -d ' '
}

sep=$'\001'
cd "$root" || exit 1
commit="$(git rev-parse HEAD 2>/dev/null || true)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git ls-files > "$work/tracked" || partial "git ls-files failed"
else
  find . \( -name node_modules -o -name .git \) -prune -o -type f -print | sed 's|^\./||' > "$work/tracked"
fi

# The files that count: tracked, not generated.
if [ -n "${GENERATED_FILES:-}" ]; then
  grep -vE -- "$GENERATED_FILES" "$work/tracked" > "$work/files" || true
else
  cp "$work/tracked" "$work/files"
fi
if [ -n "${TEST_FILES:-}" ]; then
  grep -E -- "$TEST_FILES" "$work/files" > "$work/tests" || true
else
  : > "$work/tests"
fi

mapfile -t source_patterns < <(split_values "${SOURCE_FILES:-}")
mapfile -t statements < <(split_values "${IMPORT_STATEMENTS:-}")
mapfile -t specifiers < <(split_values "${IMPORT_SPECIFIERS:-}")
mapfile -t resolutions < <(split_values "${IMPORT_RESOLVE:-}")
if [ "${#source_patterns[@]}" -ne "${#statements[@]}" ] || [ "${#source_patterns[@]}" -ne "${#specifiers[@]}" ] || [ "${#source_patterns[@]}" -ne "${#resolutions[@]}" ]; then
  partial "the packs' import values do not line up (${#source_patterns[@]} source patterns, ${#statements[@]} statements, ${#specifiers[@]} specifiers, ${#resolutions[@]} resolutions)"
  source_patterns=()
fi

# Source files (tests apart: a test imports across layers by design), each with its pack's
# resolution, and every import line read with that pack's expressions.
: > "$work/sources"
: > "$work/imports"
for index in "${!source_patterns[@]}"; do
  pattern="${source_patterns[$index]}" statement="${statements[$index]}" specifier="${specifiers[$index]}" resolution="${resolutions[$index]}"
  groups="$(group_count "$specifier")"
  if [ "$groups" -lt 1 ] || [ "$groups" -gt 9 ]; then
    partial "pack $((index + 1))'s import specifier has $groups groups"
    continue
  fi
  # Not `grep -vxF -f`: with no test files its empty pattern list drops every line.
  grep -E -- "$pattern" "$work/files" | awk 'FILENAME == ARGV[1] { test[$0] = 1; next } !($0 in test)' "$work/tests" - > "$work/rule-sources" || true
  # A file another pack already claimed stays that pack's.
  awk -F '\t' 'FILENAME == ARGV[1] { claimed[$2] = 1; next } !($0 in claimed)' "$work/sources" "$work/rule-sources" > "$work/rule-new"
  awk -v resolution="$resolution" '{ print resolution "\t" $0 }' "$work/rule-new" >> "$work/sources"
  [ -s "$work/rule-new" ] || continue
  xargs -d '\n' grep -nHE -- "$statement" < "$work/rule-new" > "$work/rule-lines" 2>/dev/null
  status=$?
  if [ "$status" -ne 0 ] && [ "$status" -ne 123 ]; then
    partial "reading pack $((index + 1))'s imports failed ($status)"
    continue
  fi
  awk -v meta="$work/rule-meta" -v texts="$work/rule-texts" '{
      file = $0; sub(/:.*/, "", file)
      rest = substr($0, length(file) + 2); line = rest; sub(/:.*/, "", line)
      print file "\t" line > meta
      print substr(rest, length(line) + 2) > texts
    }' "$work/rule-lines"
  [ -s "$work/rule-meta" ] || continue
  # A pack's expression may hold a slash, so the substitution is delimited by a control character.
  sed -E "s${sep}.*${specifier}.*${sep}\\${groups}${sep}; t; s${sep}.*${sep}${sep}" "$work/rule-texts" > "$work/rule-targets" || { partial "pack $((index + 1))'s import specifier does not run"; continue; }
  # A target keeps no quote around it: a pack value may not carry a double quote, so the
  # expression takes the target with whatever quoted it, and the quotes go here.
  paste "$work/rule-meta" "$work/rule-targets" | awk -F '\t' -v resolution="$resolution" '{
      target = $3; gsub(/^[\047"`]+|[\047"`;,]+$/, "", target)
      if (target != "") print resolution "\t" $1 "\t" $2 "\t" target
    }' >> "$work/imports"
  rm -f "$work/rule-meta" "$work/rule-texts" "$work/rule-targets"
done

# Resolve each import to a file or directory of the repository, decide its module and layer, and
# write the internal edges and the layer breaches. Everything else is external and dropped.
mapfile -t layer_specs < <(split_values "${LAYERS:-}")
printf '%s\n' "${layer_specs[@]+"${layer_specs[@]}"}" > "$work/layers"
split_values "${MODULE_ROOTS:-}" > "$work/roots"

module_awk='
function dirname_of(path,   i) { i = match(path, /\/[^\/]*$/); return i ? substr(path, 1, i - 1) : "" }
function basename_of(path) { sub(/.*\//, "", path); return path }
function strip_ext(path,   base) { base = basename_of(path); if (base !~ /\./ || base ~ /^\./) return path; return substr(path, 1, length(path) - length(base) + index(base, ".") - 1) }
function module_of(path, is_dir,   d, n, parts, i, m, best, rest, r) {
  d = is_dir ? path : dirname_of(path)
  if (depth != "") {
    if (d == "") return "."
    n = split(d, parts, "/"); m = parts[1]
    for (i = 2; i <= depth && i <= n; i++) m = m "/" parts[i]
    return m
  }
  best = ""
  for (r = 1; r <= root_count; r++) {
    if (roots[r] == "." || roots[r] == "") continue
    if ((d == roots[r] || index(d, roots[r] "/") == 1) && length(roots[r]) > length(best)) best = roots[r]
  }
  rest = best == "" ? d : (d == best ? "" : substr(d, length(best) + 2))
  if (rest == "") return best == "" ? "." : best
  split(rest, parts, "/")
  return best == "" ? parts[1] : best "/" parts[1]
}
function layer_of(path,   i) { for (i = 1; i <= layer_count; i++) if (path ~ layer_regex[i]) return layer_name[i]; return "" }
function load_common(   line, eq, gt, r) {
  while ((getline line < roots_file) > 0) if (line != "") roots[++root_count] = line
  while ((getline line < layers_file) > 0) {
    if (line == "") continue
    eq = index(line, "="); gt = 0
    for (r = length(line); r > eq; r--) if (substr(line, r, 1) == ">") { gt = r; break }
    if (!eq || !gt) continue
    layer_count++
    layer_name[layer_count] = substr(line, 1, eq - 1)
    layer_regex[layer_count] = substr(line, eq + 1, gt - eq - 1)
    layer_may[layer_count] = "," substr(line, gt + 1) ","
    layer_index[layer_name[layer_count]] = layer_count
  }
}
'

awk -F '\t' -v depth="$depth" -v roots_file="$work/roots" -v layers_file="$work/layers" \
  -v edges="$work/edges" -v breaches="$work/breaches" "$module_awk"'
function normalise(path,   n, parts, out, count, i) {
  n = split(path, parts, "/"); count = 0
  for (i = 1; i <= n; i++) {
    if (parts[i] == "" || parts[i] == ".") continue
    if (parts[i] == "..") { if (count > 0) count--; continue }
    out[++count] = parts[i]
  }
  path = ""
  for (i = 1; i <= count; i++) path = path (i > 1 ? "/" : "") out[i]
  return path
}
function remember_dirs(path,   d) { d = dirname_of(path); while (d != "" && !(d in dirs)) { dirs[d] = 1; d = dirname_of(d) } }
function add_suffixes(key, target,   n, parts, s, i) {
  n = split(key, parts, "/"); s = parts[n]
  for (i = n; i >= 1; i--) {
    if (i < n) s = parts[i] "/" s
    if (!(s in suffix)) suffix[s] = target; else if (suffix[s] != target) suffix[s] = "\001"
  }
}
# The file or directory an import names, as "F<TAB>path" or "D<TAB>path"; "" when external.
function resolve(resolution, file, target,   path, dots, rest, base, j, n, parts, s, i) {
  if (resolution == "relative-path") {
    if (target !~ /^\./) return ""
    path = normalise(dirname_of(file) "/" target)
    if (path in key) return key[path]
    if (strip_ext(path) in key) return key[strip_ext(path)]
    return ""
  }
  if (resolution == "module-path") {
    dots = match(target, /^\.+/) ? RLENGTH : 0
    rest = substr(target, dots + 1); gsub(/\./, "/", rest)
    if (dots > 0) {
      base = dirname_of(file)
      for (j = 1; j < dots; j++) base = dirname_of(base)
      path = normalise(base "/" rest)
      if (path in key) return key[path]
      if (path in dirs) return "D\t" path
      return ""
    }
    if (rest in key) return key[rest]
    if (rest in dirs) return "D\t" rest
    if (rest ~ /\// && (rest in suffix) && suffix[rest] != "\001") return suffix[rest]
    return ""
  }
  if (resolution == "package-path") {
    n = split(target, parts, "/")
    s = ""
    for (i = 2; i <= n; i++) {
      s = parts[i]; for (j = i + 1; j <= n; j++) s = s "/" parts[j]
      if (s in dirs) return "D\t" s
    }
    return ""
  }
  return ""
}
BEGIN { load_common() }
FILENAME == ARGV[1] {
  # sources: resolution TAB path
  path = $2
  key[path] = "F\t" path
  if (!(strip_ext(path) in key)) key[strip_ext(path)] = "F\t" path
  add_suffixes(strip_ext(path), "F\t" path)
  if (basename_of(path) ~ /^(index|__init__)\./ && dirname_of(path) != "") {
    if (!(dirname_of(path) in key)) key[dirname_of(path)] = "D\t" dirname_of(path)
    add_suffixes(dirname_of(path), "D\t" dirname_of(path))
  }
  remember_dirs(path)
  next
}
{
  # imports: resolution TAB file TAB line TAB target
  resolved = resolve($1, $2, $4)
  if (resolved == "") next
  is_dir = substr(resolved, 1, 1) == "D"; to = substr(resolved, 3)
  if (!is_dir && to == $2) next
  from_module = module_of($2, 0); to_module = module_of(to, is_dir)
  if (from_module != to_module) print from_module "\t" to_module > edges
  from_layer = layer_of($2); to_layer = layer_of(is_dir ? to "/" : to)
  if (from_layer != "" && to_layer != "" && from_layer != to_layer && index(layer_may[layer_index[from_layer]], "," to_layer ",") == 0)
    print from_layer "\t" to_layer "\t" $2 "\t" $3 > breaches
}
' "$work/sources" "$work/imports" || partial "resolving imports failed"
touch "$work/edges" "$work/breaches"

# Modules: each source and test file counted where it lives.
awk -F '\t' -v depth="$depth" -v roots_file="$work/roots" -v layers_file="$work/layers" "$module_awk"'
BEGIN { load_common() }
FILENAME == ARGV[1] { sources[$2] = 1; next }
FILENAME == ARGV[2] { tests[$0] = 1; next }
{
  if ($0 in tests) { m = module_of($0, 0); test_count[m]++; seen[m] = 1 }
  else if ($0 in sources) { m = module_of($0, 0); file_count[m]++; seen[m] = 1 }
}
END { for (m in seen) print m "\t" (file_count[m] + 0) "\t" (test_count[m] + 0) }
' "$work/sources" "$work/tests" "$work/files" | sort > "$work/modules" || partial "counting modules failed"

# Cycles: the strongly connected components of the module graph with more than one member
# (Tarjan). Each is written as its members in order, the first repeated at the end.
sort -u "$work/edges" | awk -F '\t' '
function connect(v,   i, w, member, cycle, count, members) {
  index_of[v] = counter; low[v] = counter; counter++
  stack[++top] = v; on_stack[v] = 1
  for (i = 1; i <= degree[v]; i++) {
    w = next_of[v, i]
    if (!(w in index_of)) { connect(w); if (low[w] < low[v]) low[v] = low[w] }
    else if (on_stack[w] && index_of[w] < low[v]) low[v] = index_of[w]
  }
  if (low[v] == index_of[v]) {
    count = 0
    do { member = stack[top--]; on_stack[member] = 0; members[++count] = member } while (member != v)
    if (count > 1) {
      cycle = ""
      for (i = count; i >= 1; i--) cycle = cycle members[i] "\t"
      print cycle members[count]
    }
  }
}
{ if (!($1 in node)) { node[$1] = 1; order[++nodes] = $1 }; if (!($2 in node)) { node[$2] = 1; order[++nodes] = $2 }; next_of[$1, ++degree[$1]] = $2 }
END { counter = 0; top = 0; for (i = 1; i <= nodes; i++) if (!(order[i] in index_of)) connect(order[i]) }
' > "$work/cycles" || partial "finding cycles failed"

# The largest source files, by lines.
awk -F '\t' '{ print $2 }' "$work/sources" > "$work/source-paths"
if [ -s "$work/source-paths" ]; then
  xargs -d '\n' wc -l < "$work/source-paths" 2>/dev/null | awk '$2 != "total" || NF > 2 { n = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); print n "\t" $0 }' | sort -t "$(printf '\t')" -k1,1nr -k2,2 > "$work/largest" || partial "measuring files failed"
else
  : > "$work/largest"
fi

# Churn: commits that changed each file still tracked, over the window. A shallow checkout gives
# what history it has.
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git log --since="${days} days ago" --format= --name-only 2>/dev/null > "$work/changed" || partial "reading git history failed"
  awk 'FILENAME == ARGV[1] { files[$0] = 1; next } $0 != "" && ($0 in files) { count[$0]++ } END { for (f in count) print count[f] "\t" f }' "$work/files" "$work/changed" | sort -t "$(printf '\t')" -k1,1nr -k2,2 > "$work/churn"
else
  : > "$work/churn"
fi

# Not scanned: source code no pack reads. Documents, data, media and configuration are not code.
awk -F '\t' 'FILENAME == ARGV[1] { read[$2] = 1; next }
  FILENAME == ARGV[2] { read[$0] = 1; next }
  !($0 in read) {
    base = $0; sub(/.*\//, "", base)
    if (base !~ /\./ || base ~ /^\./) next
    ext = tolower(base); sub(/.*\./, "", ext)
    if (ext ~ /^(md|markdown|mdx|txt|rst|adoc|json|jsonc|json5|yaml|yml|toml|ini|cfg|conf|properties|lock|xml|csv|tsv|svg|png|jpe?g|gif|ico|webp|bmp|pdf|woff2?|ttf|eot|otf|mp3|mp4|webm|wav|zip|gz|tgz|tar|jar|env|example|sample|template|tmpl|gitignore|gitattributes|gitkeep|editorconfig|npmrc|nvmrc|license|html?|css|scss|sass|less|map|snap|sql|graphql|gql|proto|prisma|sln|slnx|csproj|fsproj|props|targets|config|resx|cshtml|razor|mod|sum|cfg|pem|crt|key|db|sqlite|log|bak|patch|diff)$/) next
    print $0
  }' "$work/sources" "$work/tests" "$work/files" > "$work/not-scanned" || partial "listing files no pack reads failed"

# The facts, as JSON. Each list goes through a file, not a process substitution: a jq built for
# Windows cannot open bash's /proc file descriptors, and the tests run there too.
tsv() { jq -R -s 'split("\n") | map(select(length > 0) | rtrimstr("\r") | split("\t"))' "$@"; }
tab="$(printf '\t')"
tsv "$work/modules" > "$work/modules.json"
sort "$work/edges" | uniq -c | awk '{ n = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); print n "\t" $0 }' | sort -t "$tab" -k1,1nr -k2,2 | tsv > "$work/edges.json"
tsv "$work/cycles" > "$work/cycles.json"
sort -t "$tab" -k3,3 -k4,4n "$work/breaches" | tsv > "$work/breaches.json"
tsv "$work/largest" > "$work/largest.json"
tsv "$work/churn" > "$work/churn.json"
sort "$work/not-scanned" | tsv > "$work/not-scanned.json"
jq -n \
  --arg commit "$commit" --argjson max "$max" --argjson days "$days" --argjson complete "$complete" \
  --slurpfile modules "$work/modules.json" \
  --slurpfile edges "$work/edges.json" \
  --slurpfile cycles "$work/cycles.json" \
  --slurpfile breaches "$work/breaches.json" \
  --slurpfile largest "$work/largest.json" \
  --slurpfile churn "$work/churn.json" \
  --slurpfile notscanned "$work/not-scanned.json" '
  def capped(items): {total: (items | length), items: (items | .[:$max])};
  ($modules[0] | map({path: .[0], files: (.[1] | tonumber), testFiles: (.[2] | tonumber)})) as $mods |
  {
    commit: $commit,
    modules: ($mods | sort_by(-.files, .path) | .[:$max]),
    edges: capped($edges[0] | map({from: .[1], to: .[2], count: (.[0] | tonumber)})),
    cycles: capped($cycles[0]),
    breaches: capped($breaches[0] | map({layer: .[0], imports: .[1], file: .[2], line: (.[3] | tonumber)})),
    untested: capped($mods | map(select(.files > 0 and .testFiles == 0)) | sort_by(-.files, .path) | map(.path)),
    largest: capped($largest[0] | map({file: .[1], lines: (.[0] | tonumber)})),
    churn: ({days: $days} + capped($churn[0] | map({file: .[1], changes: (.[0] | tonumber)}))),
    notScanned: capped($notscanned[0] | map({file: .[0], why: "no pack reads it"})),
    complete: $complete
  }' > "$output" || { echo "::error::collect-architecture: writing $output failed" >&2; exit 1; }

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  jq -r '"cycles=\(.cycles.total)\nbreaches=\(.breaches.total)\nuntested=\(.untested.total)\ncomplete=\(.complete)"' "$output" | tr -d '\r' >> "$GITHUB_OUTPUT"
fi
jq -r '"Architecture facts: \(.modules | length) modules, \(.edges.total) module edges, \(.cycles.total) cycles, \(.breaches.total) layer breaches, \(.untested.total) untested modules, \(.notScanned.total) files no pack reads; complete \(.complete)."' "$output"
