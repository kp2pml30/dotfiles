#!/usr/bin/env bash
# The Codex weekly window, read with dsh's Codex credentials
set -euo pipefail

creds=~/.dsh/dsh-auth/credentials.json
curl -sf -m 20 https://chatgpt.com/backend-api/wham/usage \
	-H "Authorization: Bearer $(jq -r '.providers["openai-codex"].access' "$creds")" \
	-H "ChatGPT-Account-Id: $(jq -r '.providers["openai-codex"].accountId' "$creds")" |
	jq -er '.rate_limit.primary_window | "codex week \(.used_percent)% resets in \(.reset_after_seconds/3600|floor)h"'
