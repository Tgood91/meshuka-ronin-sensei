#!/usr/bin/env python3
"""Dry-run planner. Reads Ronin cron flows and prints the router each chain would use.
It never signs, broadcasts, or submits a swap."""
import json
from pathlib import Path

doc = json.loads(Path(__file__).with_name("cronjob-flows.json").read_text())
assert doc["routers"]["execution"]["swapsEnabled"] is False
assert doc["routers"]["execution"]["broadcast"] is False

for flow in doc["cronjobFlows"]:
    router = flow.get("router")
    if not router:
        print(f"{flow['chain']}: no router")
        print(f"  tokens {', '.join(flow['eligibleSymbols'])}")
        continue
    status = "planned through router" if router["routeThroughRouter"] else "blocked"
    print(f"{flow['chain']}: {status}")
    print(f"  router {router['address']}")
    print(f"  method {router['method']}")
    print(f"  fee {router['feeBps']} bps")
    print(f"  tokens {', '.join(flow['eligibleSymbols'])}")
    if flow.get("swapSizeUsd") is not None:
        print(f"  swap size ${flow['swapSizeUsd']:.2f}")
    gate = flow.get("gasGate")
    if gate:
        print(f"  gas gate: plan only when {gate['metric']} <= {gate['maxL1BaseFeeGwei']} gwei")
        print(f"  if higher: {gate['ifAbove']}")
print("dry-run only; no swaps submitted")
