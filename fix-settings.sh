#!/usr/bin/env bash
# 修复 ~/.claude/settings.json：把 statusLine 与 hooks 合并回去。
#
# 场景：CC Switch 等代理切换工具会重写 ~/.claude/settings.json，
#       丢弃它不认识的 statusLine / hooks 字段，导致状态栏和通知失效。
#       本脚本读取当前配置 → 合并回所需字段 → 原子写回。
#
# 特性：
#   - 幂等：兼容 HTTP / command 通知 hook，不重复安装
#   - 非破坏：保留其他工具/事件的 hook；合并前后都校验 JSON
#   - 安全：写入前生成 .bak 备份，临时文件 + 原子 mv 替换
#   - 自定位：从脚本自身位置推导仓库路径，移动仓库后仍可用
set -euo pipefail

SETTINGS="${CC_TOOLS_SETTINGS_PATH:-$HOME/.claude/settings.json}"

# 脚本所在目录即 so-tools 仓库根目录（本脚本放在仓库根目录）
REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

command -v jq >/dev/null 2>&1 || { echo "❌ 需要 jq：brew install jq" >&2; exit 1; }
NOTIFY=$(jq -nr --arg path "$REPO_DIR/notify/notify-cc-tools.sh" '"bash " + ($path | @sh)')
STATUSLINE=$(jq -nr --arg path "$REPO_DIR/statusline/statusline.sh" '"bash " + ($path | @sh)')

# 文件不存在则以空对象起步
CURRENT='{}'
if [ -e "$SETTINGS" ]; then CURRENT=$(cat "$SETTINGS"); fi

# 当前内容必须是合法 JSON，否则中止（不覆盖可能损坏的文件）
if ! jq -e -s 'length == 1 and (.[0] | type == "object" and (.hooks == null or (.hooks | type == "object")))' <<< "$CURRENT" >/dev/null 2>&1; then
  echo "❌ $SETTINGS 必须是合法 JSON 对象，hooks 必须是对象，已中止。请先手动检查。" >&2
  exit 1
fi

mkdir -p "$(dirname "$SETTINGS")"
TMP=$(mktemp "$SETTINGS.tmp.XXXXXX")
trap 'rm -f "$TMP"' EXIT

jq \
  --arg sl "$STATUSLINE" \
  --arg notify "$NOTIFY" '
  def notify_command:
    .type == "command" and ((.command // "") | test("(^|[/ ])notify-cc-tools\\.sh([\"\u0027 ]|$)"));
  def notify_http:
    .type == "http" and ((.url // "") | test("^http://(127\\.0\\.0\\.1|localhost|\\[::1\\])(:[0-9]+)?/hook/(stop|notification|stopfailure|userpromptsubmit)$"));
  # 仅移除受管理的 handler，同组其他工具及分组属性保持原样。
  def prune(matches):
    map(if (.hooks | type) == "array" then
      .hooks |= map(select(matches | not))
      | select(.hooks | length > 0)
    else . end);
  def ensure($event; $path):
    .hooks = (.hooks // {})
    | .hooks[$event] = (
        (.hooks[$event] // [])
        | if any(.[]; ((.matcher // "") == "" or .matcher == ".*") and
            any(.hooks[]?; notify_http and ((.url | endswith($path))))) then
            prune(notify_command)
          else
            prune(notify_command or notify_http)
            + [{matcher: "", hooks: [{type: "command", command: $notify}]}]
          end
      );
  def remove_legacy($event; $script):
    if .hooks[$event] then
      .hooks[$event] |= prune(.type == "command" and ((.command // "") | contains($script)))
      | if .hooks[$event] == [] then del(.hooks[$event]) else . end
    else . end;
  .statusLine = ((.statusLine // {}) + {type: "command", command: $sl, refreshInterval: (.statusLine.refreshInterval // 5)})
  | ensure("Stop"; "/hook/stop")
  | ensure("Notification"; "/hook/notification")
  | ensure("StopFailure"; "/hook/stopfailure")
  | ensure("UserPromptSubmit"; "/hook/userpromptsubmit")
  | remove_legacy("PreToolUse"; "hook-pre-skill.sh")
  | remove_legacy("UserPromptExpansion"; "hook-skill-tracker.sh")
' <<< "$CURRENT" > "$TMP"

# 校验合并结果，再备份并原子替换
if ! jq empty "$TMP" >/dev/null 2>&1; then
  echo "❌ 合并结果非法 JSON，已中止，原文件未改动。" >&2
  exit 1
fi

if [ -f "$SETTINGS" ]; then cp -p "$SETTINGS" "$SETTINGS.bak"; fi
mv "$TMP" "$SETTINGS"
trap - EXIT

echo "✅ 已修复：$SETTINGS"
if [ -f "$SETTINGS.bak" ]; then echo "   备份：    $SETTINGS.bak"; fi
echo "   已写入：  statusLine + hooks(Stop/Notification/StopFailure/UserPromptSubmit)"
echo "   提示：    若当前会话未立即生效，重开一个 Claude Code 会话即可。"
