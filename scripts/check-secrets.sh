#!/usr/bin/env bash
# Fail if the working tree appears to contain a live credential or a local identity.
#
# Run before committing / uploading。覆盖四类：
#   1. 服务商风格 API Key（OpenAI / DeepSeek `sk-…`）
#   2. pi-host 配对 / 设备令牌（`ppt2.` / `pdt2.`）
#   3. PEM 私钥块（整行 `-----BEGIN … PRIVATE KEY-----`）
#   4. 本机绝对主目录路径（`/Users/<name>/`）——会泄漏开发机用户名
#
# 说明：
#   - 真实服务器 IP 不写进本脚本（写进来本身就是泄漏）；那类问题靠 docs/qa/ 下的证据
#     文件与发布前人工复核，本脚本只挡可机械识别的形态。
#   - `/home/<name>/` 不作为命中项：`/home/ubuntu`、`/home/deploy` 是云主机默认用户，
#     在契约示例与测试里正常出现，纳入会产生大量假阳性。
set -euo pipefail

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$ROOT"

# 排除：构建产物、依赖、发布件、测试私钥 fixture，以及本脚本自身（规则文本会自命中）。
# `--hidden` 让 `.env` 这类点文件也进扫描（rg 默认跳过隐藏文件）；.gitignore 规则仍生效。
rg_flags=(
  --hidden
  --glob '!.git'
  --glob '!**/.git/**'
  --glob '!**/node_modules/**'
  --glob '!**/.build/**'
  --glob '!**/dist/**'
  --glob '!**/build/**'
  --glob '!**/release/**'
  --glob '!**/Vendor/**'
  --glob '!**/Tests/**/Fixtures/**'
  --glob '!scripts/check-secrets.sh'
)

grep_excludes=(
  --exclude-dir=node_modules --exclude-dir=.build --exclude-dir=dist
  --exclude-dir=build --exclude-dir=release --exclude-dir=Vendor
  --exclude-dir=Fixtures --exclude-dir=docs --exclude-dir=.tmp
  --exclude-dir=.claude --exclude-dir=.pi
  --exclude=check-secrets.sh --exclude=.git --exclude=AGENTS.md
)

status=0
index=false
case ${1-} in
  --index)
    index=true
    fixtures='apps/ios/PIiOSKit/Tests/PIiOSNetTests/Fixtures/*.key'
    # Only exclude the nine checked-in key fixtures if paths, modes and blob IDs match.
    fixture_set=$(git ls-files --stage -- "$fixtures" | git hash-object --stdin)
    paths=(.)
    if [[ $fixture_set == 3109af1368fc0c1345097c8ae398665b279198bd ]]; then
      paths+=(":!$fixtures")
    fi
    # Scan exactly what would be committed, including force-added, ignored files.
    forbidden=$(git ls-files --cached -- AGENTS.md docs/ apps/ios/design/ .pi/ .claude/ .tmp/ '*.local.md' \
      ':(glob)**/session-cache.sqlite' ':(glob)**/session-cache.sqlite-*' \
      '.env' '*/.env' '.env.*' '*/.env.*' ':!.env.example' ':!*/.env.example' '*.seed.json')
    if [[ -n $forbidden ]]; then
      printf 'Local-only paths in index:\n%s\n' "$forbidden" >&2
      status=1
    fi
    ;;
  '') ;;
  *) printf 'Usage: %s [--index]\n' "$0" >&2; exit 2 ;;
esac

# scan <kind> <pattern> [skip-pattern]
# skip-pattern 用于滤掉刻意保留的假阳性（测试用示例路径等）。
scan() {
  local kind="$1"
  local pattern="$2"
  local skip="${3:-}"
  local hits

  if $index; then
    local rc=0
    hits=$(git grep --cached -IEn --no-color -e "$pattern" -- "${paths[@]}") || rc=$?
    if (( rc > 1 )); then exit "$rc"; fi
    if [[ -n $skip && -n $hits ]]; then
      hits=$(printf '%s\n' "$hits" | grep -vE -e "$skip") || [[ $? == 1 ]]
    fi
  elif command -v rg >/dev/null 2>&1; then
    if hits=$(rg --no-heading --color=never -Hn -e "$pattern" "${rg_flags[@]}" .); then
      :
    else
      local rg_status=$?
      # 1 = no match; anything else is a scan error and must fail closed.
      if [[ $rg_status -ne 1 ]]; then
        echo "check-secrets: rg scan failed (status $rg_status)" >&2
        status=1
        return
      fi
      hits=""
    fi
    if [[ -n "$skip" && -n "$hits" ]]; then
      hits=$(printf '%s\n' "$hits" | rg -v -e "$skip" || true)
    fi
  else
    # Exclude options must precede `--`; after `--` they are treated as paths.
    if hits=$(grep -RHInE "${grep_excludes[@]}" -e "$pattern" .); then
      :
    else
      local grep_status=$?
      if [[ $grep_status -ne 1 ]]; then
        echo "check-secrets: grep scan failed (status $grep_status)" >&2
        status=1
        return
      fi
      hits=""
    fi
    if [[ -n "$skip" && -n "$hits" ]]; then
      hits=$(printf '%s\n' "$hits" | grep -vE -e "$skip" || true)
    fi
  fi

  if [[ -n "$hits" ]]; then
    printf '%s\n' "$hits" | awk -F : -v kind="$kind" '{ print $1 ":" $2 " (" kind ")" }'
    status=1
  fi
}

scan 'API Key' 'sk-[A-Za-z0-9_-]{30,}'                # 占位符 sk-REPLACE_ME 不会命中
scan '配对或设备令牌' '(ppt2|pdt2)\.[A-Za-z0-9._-]{20,}'
scan 'PEM 私钥' '-----BEGIN [A-Z ]*PRIVATE KEY-----[[:space:]]*$'
scan '本机路径' '/Users/[A-Za-z0-9._-]+/' '/Users/(me|user|shared)/'

if [[ $status -ne 0 ]]; then
  echo '✗ 检查失败：移除本地文件或敏感值，已泄露的凭据需轮换。' >&2
  exit 1
fi
echo "✓ 未发现疑似凭证或本机身份信息"
