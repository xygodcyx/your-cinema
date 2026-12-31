#!/usr/bin/env bash
set -euo pipefail

# 生成「上次 Release Tag -> 本次 Release」之间的全部 commit 更新日志（Markdown）
# 用法: bash scripts/generate_release_notes.sh [target_tag_or_ref]

TARGET_LABEL="${1:-}"
if [[ -n "$TARGET_LABEL" ]] && git rev-parse --verify --quiet "${TARGET_LABEL}^{commit}" >/dev/null 2>&1; then
  TARGET_REF="$TARGET_LABEL"
else
  TARGET_REF="HEAD"
fi

PREV_TAG="$(git describe --tags --abbrev=0 "${TARGET_REF}^" --match 'v*' 2>/dev/null || true)"

# 若当前 ref 恰好无祖先 tag，尝试从按版本号排序的已有 v* tag 中找前一个
if [[ -z "$PREV_TAG" && -n "$TARGET_LABEL" ]]; then
  PREV_TAG="$(git tag -l 'v*' --sort=-v:refname | awk -v cur="$TARGET_LABEL" '$0 != cur { print; exit }' || true)"
fi

if [[ -n "$PREV_TAG" ]]; then
  RANGE="${PREV_TAG}..${TARGET_REF}"
  COMMITS="$(git log --no-merges --pretty=format:'- %s (%h)' "$RANGE" || true)"
else
  COMMITS="$(git log --no-merges --pretty=format:'- %s (%h)' "$TARGET_REF" || true)"
fi

if [[ -z "$COMMITS" ]]; then
  COMMITS="$(git log -n 1 --pretty=format:'- %s (%h)' "$TARGET_REF" || true)"
fi

REMOTE_URL="$(git remote get-url origin 2>/dev/null || echo 'https://github.com/xygodcyx/your-cinema')"
REPO_URL="$(echo "$REMOTE_URL" | sed -E 's#^git@github\.com:#https://github.com/#; s#\.git$##')"

if [[ -n "$PREV_TAG" && -n "$TARGET_LABEL" ]]; then
  echo "## 更新日志（${PREV_TAG} -> ${TARGET_LABEL}）"
elif [[ -n "$TARGET_LABEL" ]]; then
  echo "## 更新日志（${TARGET_LABEL}）"
else
  echo "## 更新日志"
fi
echo ""
printf '%s\n' "$COMMITS"

if [[ -n "$PREV_TAG" && -n "$TARGET_LABEL" ]]; then
  echo ""
  echo "完整提交对比: ${REPO_URL}/compare/${PREV_TAG}...${TARGET_LABEL}"
fi
