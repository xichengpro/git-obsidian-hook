#!/usr/bin/env bash
set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${GIT_RECORDER_HOME:-$HOME/.config/git-recorder}"
HOOKS_DIR="${GIT_HOOKS_DIR:-$HOME/.config/git/hooks}"
CONFIG_FILE="$INSTALL_DIR/config.json"

usage() {
  cat <<'EOF'
Usage:
  ./install.sh --vault /path/to/ObsidianVault [--no-global-hooks]

Options:
  --vault PATH          Obsidian Vault 目录，必填，除非已有 config.json
  --no-global-hooks    只安装记录器文件，不设置 git core.hooksPath
  -h, --help           显示帮助

Environment:
  GIT_RECORDER_HOME    默认：~/.config/git-recorder
  GIT_HOOKS_DIR        默认：~/.config/git/hooks
EOF
}

VAULT=""
SET_GLOBAL_HOOKS="true"

while [ $# -gt 0 ]; do
  case "$1" in
    --vault)
      VAULT="${2:-}"
      shift 2
      ;;
    --no-global-hooks)
      SET_GLOBAL_HOOKS="false"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

mkdir -p "$INSTALL_DIR" "$HOOKS_DIR"
cp "$SOURCE_DIR/git-recorder.sh" "$INSTALL_DIR/git-recorder.sh"
cp "$SOURCE_DIR/post-commit" "$HOOKS_DIR/post-commit"
cp "$SOURCE_DIR/post-rewrite" "$HOOKS_DIR/post-rewrite"
cp "$SOURCE_DIR/post-merge" "$HOOKS_DIR/post-merge"
chmod +x "$INSTALL_DIR/git-recorder.sh" "$HOOKS_DIR/post-commit" "$HOOKS_DIR/post-rewrite" "$HOOKS_DIR/post-merge"

if [ -n "$VAULT" ]; then
  if [ ! -d "$VAULT" ]; then
    echo "Obsidian Vault 不存在：$VAULT" >&2
    exit 1
  fi
  python3 - "$SOURCE_DIR/config.example.json" "$CONFIG_FILE" "$VAULT" <<'PY'
import json
import sys

source, target, vault = sys.argv[1], sys.argv[2], sys.argv[3]
with open(source, 'r', encoding='utf-8') as f:
    data = json.load(f)
data['obsidianVault'] = vault
with open(target, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write('\n')
PY
elif [ ! -f "$CONFIG_FILE" ]; then
  cp "$SOURCE_DIR/config.example.json" "$CONFIG_FILE"
  echo "已创建示例配置：$CONFIG_FILE"
  echo "请编辑 obsidianVault 后再使用。"
fi

if [ "$SET_GLOBAL_HOOKS" = "true" ]; then
  git config --global core.hooksPath "$HOOKS_DIR"
fi

echo "安装完成。"
echo "记录器目录：$INSTALL_DIR"
echo "Hooks 目录：$HOOKS_DIR"
echo "配置文件：$CONFIG_FILE"
if [ "$SET_GLOBAL_HOOKS" = "true" ]; then
  echo "已设置：git config --global core.hooksPath $HOOKS_DIR"
else
  echo "未设置全局 hooks。你可以手动执行：git config --global core.hooksPath $HOOKS_DIR"
fi
