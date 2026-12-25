# Sensei ACP agent

Sensei is the ACP coordinator for Meshuka and Ronin. This is the first local build.

- Ronin plans the stablecoin epoch record. It does not get judged here.
- Meshuka stays the ACP / ERC-8183 evaluator. Sensei does not complete or reject a job.
- Sensei records an epoch-review request, accepts the submitted record hash, and lets the owner close that review after Meshuka has judged it.
- Sensei is not an ERC-8004 identity NFT.
- Swaps and broadcasts stay disabled.

Epochs are 1 through 6. Review chains are Base (8453), Monad (143), and BNB Chain (56). The Base plan size recorded here is 10 cents.

Nothing here has been deployed.
