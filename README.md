# Meshuka, Ronin, and Sensei

Local combined project for the three agents.

- `meshuka/` is the ACP / ERC-8183 evaluator and verdict hook.
- `ronin/` is the separate ERC-8004 identity NFT and the dry-run stablecoin cron flows.
- `sensei/` is the first ACP coordinator. It requests epoch reviews and leaves the verdict to Meshuka.

Each of those folders, and this root, has a `.dockerignore` so build output, git metadata, secrets, and zip archives stay out of a Docker build context.

Nothing in this repository has been deployed, signed, or swapped.
