#!/usr/bin/env bash
set -u

CONFIG_FILE="${GIT_RECORDER_CONFIG:-$HOME/.config/git-recorder/config.json}"
LOG_FILE="${GIT_RECORDER_LOG:-$HOME/.config/git-recorder/recorder.log}"

log() {
  mkdir -p "$(dirname "$LOG_FILE")"
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"
}

json_get_string() {
  local key="$1"
  python3 - "$CONFIG_FILE" "$key" <<'PY'
import json
import sys

path, key = sys.argv[1], sys.argv[2]
try:
    with open(path, 'r', encoding='utf-8') as f:
        data = json.load(f)
except FileNotFoundError:
    sys.exit(2)
value = data.get(key, '')
if isinstance(value, str):
    print(value)
elif isinstance(value, bool):
    print('true' if value else 'false')
elif value is None:
    print('')
else:
    print(value)
PY
}

json_get_array_lines() {
  local key="$1"
  python3 - "$CONFIG_FILE" "$key" <<'PY'
import json
import sys

path, key = sys.argv[1], sys.argv[2]
try:
    with open(path, 'r', encoding='utf-8') as f:
        data = json.load(f)
except FileNotFoundError:
    sys.exit(2)
value = data.get(key, [])
if isinstance(value, list):
    for item in value:
        print(str(item))
PY
}

sanitize_filename() {
  local value="$1"
  value="${value//\//-}"
  value="${value//:/-}"
  value="${value// /-}"
  value="${value//../.}"
  printf '%s' "$value"
}

is_ignored() {
  local repo_path="$1"
  local repo_name="$2"
  local item

  while IFS= read -r item; do
    [ -z "$item" ] && continue
    if [ "$item" = "$repo_name" ] || [ "$item" = "$repo_path" ]; then
      return 0
    fi
  done < <(json_get_array_lines "ignoreRepos" 2>/dev/null || true)

  while IFS= read -r item; do
    [ -z "$item" ] && continue
    case "$repo_path" in
      "$item"|"$item"/*) return 0 ;;
    esac
  done < <(json_get_array_lines "ignorePaths" 2>/dev/null || true)

  return 1
}

frontmatter_escape() {
  printf '%s' "$1" | sed 's/"/\\"/g'
}

commit_type_tag() {
  local subject="$1"
  case "$subject" in
    feat:*|feat\(*\):*) echo "feature" ;;
    fix:*|fix\(*\):*) echo "bugfix" ;;
    refactor:*|refactor\(*\):*) echo "refactor" ;;
    docs:*|docs\(*\):*) echo "docs" ;;
    test:*|test\(*\):*) echo "test" ;;
    chore:*|chore\(*\):*) echo "chore" ;;
    perf:*|perf\(*\):*) echo "performance" ;;
    ci:*|ci\(*\):*) echo "ci" ;;
    *) echo "commit" ;;
  esac
}

append_once() {
  local file="$1"
  local line="$2"
  mkdir -p "$(dirname "$file")"
  touch "$file"
  if ! grep -Fqx -- "$line" "$file"; then
    printf '%s\n' "$line" >> "$file"
  fi
}

write_commit_record() {
  if [ ! -f "$CONFIG_FILE" ]; then
    log "config not found: $CONFIG_FILE"
    return 0
  fi

  local vault root_dir include_diff max_diff_lines repo_strategy
  vault="$(json_get_string "obsidianVault")"
  root_dir="$(json_get_string "rootDir")"
  include_diff="$(json_get_string "includeDiff")"
  max_diff_lines="$(json_get_string "maxDiffLines")"
  repo_strategy="$(json_get_string "repoNameStrategy")"

  [ -z "$root_dir" ] && root_dir="Git Records"
  [ -z "$max_diff_lines" ] && max_diff_lines="300"
  [ -z "$repo_strategy" ] && repo_strategy="directory"

  if [ -z "$vault" ] || [ ! -d "$vault" ]; then
    log "obsidianVault is empty or not found: $vault"
    return 0
  fi

  if ! git rev-parse --git-dir >/dev/null 2>&1; then
    log "not a git repository"
    return 0
  fi

  local repo_path repo_name branch full_hash short_hash author_name author_email commit_iso commit_date commit_time subject body tag
  repo_path="$(git rev-parse --show-toplevel 2>/dev/null)" || return 0
  case "$repo_strategy" in
    remote)
      repo_name="$(git config --get remote.origin.url | sed -E 's#/$##; s#\.git$##; s#.*[:/]([^/]+)$#\1#')"
      [ -z "$repo_name" ] && repo_name="$(basename "$repo_path")"
      ;;
    directory|*)
      repo_name="$(basename "$repo_path")"
      ;;
  esac
  repo_name="$(sanitize_filename "$repo_name")"

  if is_ignored "$repo_path" "$repo_name"; then
    log "ignored repo: $repo_name ($repo_path)"
    return 0
  fi

  branch="$(git branch --show-current 2>/dev/null)"
  [ -z "$branch" ] && branch="DETACHED"
  full_hash="$(git rev-parse HEAD)"
  short_hash="$(git rev-parse --short HEAD)"
  author_name="$(git show -s --format='%an' HEAD)"
  author_email="$(git show -s --format='%ae' HEAD)"
  commit_iso="$(git show -s --format='%aI' HEAD)"
  commit_date="$(git show -s --format='%ad' --date=format:'%Y-%m-%d' HEAD)"
  commit_time="$(git show -s --format='%ad' --date=format:'%H:%M:%S' HEAD)"
  subject="$(git show -s --format='%s' HEAD)"
  body="$(git show -s --format='%b' HEAD)"
  tag="$(commit_type_tag "$subject")"

  local year month day root daily_dir daily_file repo_dir commit_dir commit_file repo_index readme_file
  year="${commit_date:0:4}"
  month="${commit_date:5:2}"
  day="${commit_date:8:2}"
  root="$vault/$root_dir"
  daily_dir="$root/Daily/$year/$month"
  daily_file="$daily_dir/$commit_date.md"
  repo_dir="$root/Repos/$repo_name"
  commit_dir="$repo_dir/Commits/$year/$month/$commit_date"
  commit_file="$commit_dir/$short_hash.md"
  repo_index="$repo_dir/README.md"
  readme_file="$root/README.md"

  mkdir -p "$daily_dir" "$commit_dir" "$repo_dir"

  local changed_files stat_output diff_output daily_link repo_link commit_wikilink
  changed_files="$(git show --name-status --format='' HEAD)"
  stat_output="$(git show --stat --oneline --format='' HEAD)"
  diff_output=""
  if [ "$include_diff" = "true" ]; then
    diff_output="$(git show --format='' --find-renames --find-copies HEAD | sed -n "1,${max_diff_lines}p")"
  fi

  daily_link="$root_dir/Daily/$year/$month/$commit_date"
  repo_link="$root_dir/Repos/$repo_name/README"
  commit_wikilink="$root_dir/Repos/$repo_name/Commits/$year/$month/$commit_date/$short_hash"

  cat > "$commit_file" <<EOF
---
type: git-commit
repo: "$(frontmatter_escape "$repo_name")"
branch: "$(frontmatter_escape "$branch")"
commit: "$full_hash"
short_commit: "$short_hash"
author: "$(frontmatter_escape "$author_name")"
author_email: "$(frontmatter_escape "$author_email")"
date: "$commit_date $commit_time"
repo_path: "$(frontmatter_escape "$repo_path")"
tags:
  - git
  - commit
  - $tag
---

# $subject

## 基本信息

- 仓库：[[${repo_link}|${repo_name}]]
- 分支：\`$branch\`
- Commit：\`$full_hash\`
- Author：$author_name <$author_email>
- 时间：$commit_date $commit_time
- 仓库路径：\`$repo_path\`
- Daily：[[${daily_link}|${commit_date}]]

## Commit Message

\`\`\`text
$subject
$body
\`\`\`

## 文件变更

\`\`\`text
$changed_files
\`\`\`

## 统计

\`\`\`text
$stat_output
\`\`\`
EOF

  if [ "$include_diff" = "true" ]; then
    cat >> "$commit_file" <<EOF

## Diff 摘要

> 最多记录 $max_diff_lines 行，可在 config.json 中调整。

\`\`\`diff
$diff_output
\`\`\`
EOF
  fi

  if [ ! -f "$daily_file" ]; then
    cat > "$daily_file" <<EOF
# Git 提交记录 - $commit_date

EOF
  fi
  append_once "$daily_file" "## $repo_name"
  append_once "$daily_file" "- $commit_time [[${commit_wikilink}|${short_hash}]] $subject"

  if [ ! -f "$repo_index" ]; then
    cat > "$repo_index" <<EOF
# $repo_name

- 仓库路径：\`$repo_path\`

## 提交记录

EOF
  fi
  append_once "$repo_index" "- $commit_date $commit_time [[${commit_wikilink}|${short_hash}]] $subject"

  if [ ! -f "$readme_file" ]; then
    cat > "$readme_file" <<EOF
# Git Records

这里由 git-recorder 自动记录本机 Git 提交。

## 入口

- [[${root_dir}/Daily|Daily]]
- [[${root_dir}/Repos|Repos]]

EOF
  fi

  log "recorded commit $short_hash for $repo_name"
}

write_rewrite_record() {
  log "post-rewrite triggered; commit rewrite detected. Detailed rewrite journal is not enabled in this MVP."
}

write_merge_record() {
  log "post-merge triggered in $(git rev-parse --show-toplevel 2>/dev/null || pwd)"
}

main() {
  local event="${1:-post-commit}"
  case "$event" in
    post-commit) write_commit_record ;;
    post-rewrite) write_rewrite_record ;;
    post-merge) write_merge_record ;;
    *) log "unknown event: $event" ;;
  esac
}

main "$@"
