# gateway-quota-accuracy

> 📖 **Read the write-up:** [Admission vs Completion: How AI Gateways Charge Token Quotas](https://webofmike.com/admission-vs-completion-token-quotas/)

Agent Router (formerly Envoy AI Gateway) [v1.3.0](https://github.com/theagentrouter/agent-router/releases/tag/v1.3.0) fixed an off-by-one in `QuotaPolicy`: admission used to charge one token up front, then the real usage on top, so a 28-token request deducted 29. v1.3.0 charges zero at admission and deducts exactly what the upstream reports when the response completes.

This repo is a from-scratch reproduction of that fix, built on top of the Agent Router project's own quota e2e test fixtures (`tests/e2e/testdata/backend_quota_ratelimit.yaml` and the shared ratelimit/redis manifests, both copied near-verbatim and credited in the manifest headers — see [Credit](#credit)). It gives a fake upstream a `QuotaPolicy` of 100 tokens/hour, then drives three requests that each declare exactly how many tokens they used, and checks the gateway charges exactly what was declared, no more.

## What this proves

- A request can ask for 97 of a 100-token budget and succeed.
- A second request for the remaining 3 tokens also succeeds — 97 + 3 = 100, not 101.
- A third request for 1 more token is rejected with `429`, because the budget is now exactly spent.

If the pre-v1.3.0 off-by-one were still present, the second request would have been the one to fail (97 + 1 admission charge + 3 = 101, over budget one request early).

## The comparison: admission-time vs completion-time charging

Agent Router's `QuotaPolicy` is enforced by a shared gRPC rate-limit service (Redis-backed) that the gateway calls on both the request and the response path. It charges `0` tokens at admission and the real usage once the response completes.

I originally wrote this section assuming [agentgateway's `localRateLimit`](https://agentgateway.dev/docs/standalone/latest/documentation/configuration/resiliency/rate-limits/) pre-charges the declared request size at admission. agentgateway's own docs say the opposite is true by default: with `tokenize` unset or `false`, "the number of tokens that are used for the request cannot be calculated. Because of this, the request is always allowed, unless the rate limit is set to 0 tokens," and the real usage is debited only once the response reports it, same as Agent Router's fixed behavior. agentgateway's admission-time charge is opt-in: set `tokenize: true` on the AI backend and agentgateway estimates the token count itself before sending, gates admission on that estimate, then reconciles against the real usage afterward.

Neither design is strictly better. Agent Router's centralized counter needs the separate rate-limit service and Redis to stay up, and admits a request purely on whether the bucket is currently depleted, reserving nothing for requests already in flight. agentgateway's default behavior needs no external service, but the same "reserve nothing" gap exists there too: a burst of concurrent requests can all be admitted before any of them reports its real usage back.

## Running it

**Status: UNVERIFIED.** Every manifest and command below is copied from Agent Router's own v1.3.0 docs and e2e test fixtures (cited in each file), not invented — but this repo was built on a Docker host that already had 13+ other `kind` clusters running (each control plane pegged at 50-95% CPU in `docker stats`), and `kind create cluster` repeatedly failed to bootstrap under that load (`kubeadm: client rate limiter Wait returned an error`, i.e. the API server couldn't answer its own bootstrap requests in time). That's host contention, not a problem with this config. Run it on a quieter Docker host:

```bash
./scripts/install.sh
# in another terminal, once install.sh prints the port-forward command:
kubectl port-forward -n envoy-gateway-system svc/<the-gateway-service> 8888:80
# back in the first terminal:
./scripts/demo.sh
```

Expected output: `HTTP 200`, `HTTP 200`, `HTTP 429`, in that order.

Tear down with `kind delete cluster --name gateway-quota-accuracy`.

## Scope

Standalone `kind` cluster, Envoy Gateway v1.10.0, Agent Router v1.3.0, a fake upstream (the project's own `ai-gateway-testupstream` test image, which echoes back a caller-supplied `usage` block instead of calling a real model). No real LLM key needed and none of v1.3.0's other features (failover, OpenAI Files API, workload identity federation) are exercised here — just the one bug fix named above.

## Credit

`manifests/00-redis-and-ratelimit.yaml` and the shape of `manifests/01-gateway-and-backend.yaml` / `manifests/02-quota-policy.yaml` are adapted from the [Agent Router](https://github.com/theagentrouter/agent-router) project's own `examples/token_ratelimit/redis.yaml`, `tests/e2e/testdata/ai_gateway_ratelimit.yaml`, and `tests/e2e/testdata/backend_quota_ratelimit.yaml` (Apache-2.0, Copyright Envoy AI Gateway Authors), renamed for this demo. The install steps in `scripts/install.sh` follow the project's own `docs/getting-started/` pages.

## Links

- [Agent Router v1.3.0 release notes](https://github.com/theagentrouter/agent-router/releases/tag/v1.3.0)
- [QuotaPolicy docs](https://theagentrouter.ai/docs/capabilities/traffic/quota-policy)
- [agentgateway's token-based rate limits, the comparison point](https://agentgateway.dev/docs/standalone/latest/documentation/configuration/resiliency/rate-limits/)
