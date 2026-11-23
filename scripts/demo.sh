#!/usr/bin/env bash
# Proves Agent Router v1.3.0's accurate token charging: the admission check
# charges zero, and only the token cost the upstream actually reports is
# deducted from the QuotaPolicy budget -- no off-by-one.
#
# QuotaPolicy here allows 100 total tokens/hour, shared across all callers.
# We drive three requests through the gateway, each telling the fake upstream
# exactly how many tokens to report in its usage block, via
# docker.io/envoyproxy/ai-gateway-testupstream's x-response-body header.
set -euo pipefail

GATEWAY_URL="${GATEWAY_URL:-http://localhost:8888}"

req() {
  local total_tokens="$1" label="$2"
  local body response_body
  body='{"messages":[{"role":"user","content":"Say this is a test"}],"model":"quota-test-model"}'
  response_body=$(printf '{"choices":[{"message":{"content":"This is a test.","role":"assistant"}}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":%d}}' "$total_tokens")

  echo "--- $label: request declares usage.total_tokens=$total_tokens ---"
  curl -s -o /tmp/quota-demo-resp.json -w 'HTTP %{http_code}\n' \
    -X PUT "$GATEWAY_URL/v1/chat/completions" \
    -H "Host: openai.com" \
    -H "x-ai-eg-model: quota-test-model" \
    -H "x-expected-path: $(printf '/v1/chat/completions' | base64)" \
    -H "x-response-body: $(printf '%s' "$response_body" | base64)" \
    -d "$body"
  echo
}

echo "## Request A: ask for 97 of the 100-token budget"
req 97 "Request A"

echo "## Request B: ask for the remaining 3 tokens exactly"
req 3 "Request B"

echo "## Request C: ask for 1 more token -- budget is now exactly spent"
req 1 "Request C"

echo
echo "Expected: A=200, B=200 (97+3=100, budget used exactly), C=429."
echo "If the old off-by-one bug were still present, B would have been the 429"
echo "(97 + 1 admission charge + 3 = 101, over budget one request early)."
