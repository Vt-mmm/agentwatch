# AgentWatch 0.15.22

Claude Opus 5.6 and Claude Sonnet 5.6 (released 2026-12-21) now have their list
prices: Opus $4 input, $20 output, $0.20 cache read, $5 cache write per 1M
tokens; Sonnet $2, $10, $0.10, $2.50. Neither has a long-context tier.
GPT-6.3 Astra, which showed "price unavailable" before, uses GPT-6.2 Astra's
rates: $8, $40, $0.40, $10, with input and cache at 2x and output at 1.5x above
272k input tokens.

Setting up Pi with a Studio key accepts Opus 5.6 and Sonnet 5.6 before Pi's own
catalog lists them. Pi's catalog still wins once it does.

The pricing label changes, so cached coaching queries are rebuilt once.

Company use of the 5.6 models needs an Agent Studio that serves them. Agent
Studio 0.60.2 does not yet.

The full Swift test suite and the signed universal app packaging are release
gates.
