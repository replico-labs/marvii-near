#!/usr/bin/env bash
# Starts anvil on a fork of Base Sepolia, deploys Marvii's policy stack and a
# test paymaster there, and runs e2e/smart.mjs against it. Nothing is sent to
# a live network. Needs Foundry (anvil, forge, cast) and the contracts' submodules.
set -euo pipefail
cd "$(dirname "$0")/.."
FOUNDRY=${FOUNDRY:-$HOME/.foundry/bin}
PORT=${PORT:-8645}
RPC=http://127.0.0.1:$PORT
FORK=${BASE_SEPOLIA_RPC_URL:-https://sepolia.base.org}
# anvil's first default account (a public test key, never used on a live network)
KEY=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
HOLDER=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266

"$FOUNDRY/anvil" --fork-url "$FORK" --port "$PORT" --silent &
ANVIL=$!
trap 'kill $ANVIL' EXIT
for _ in $(seq 60); do "$FOUNDRY/cast" chain-id --rpc-url "$RPC" >/dev/null 2>&1 && break; sleep 1; done

cd ../../contracts
OUT=$(MARVII_PAUSE_HOLDER=$HOLDER "$FOUNDRY/forge" script script/DeployVenues.s.sol --offline --rpc-url "$RPC" --broadcast --private-key "$KEY" 2>&1)
POLICY=$(echo "$OUT" | grep -Eo 'VenuePolicy[^0-9a-fA-Fx]*0x[0-9a-fA-F]{40}' | grep -Eo '0x[0-9a-fA-F]{40}' | head -1)
[ -n "$POLICY" ] || { echo "$OUT" | tail -20; exit 1; }
PAYMASTER=$("$FOUNDRY/forge" create "test/KernelFork.sol:TestPaymaster.policy" --offline --rpc-url "$RPC" --private-key "$KEY" --broadcast 2>&1 | grep -Eo 'Deployed to: 0x[0-9a-fA-F]{40}' | grep -Eo '0x[0-9a-fA-F]{40}')
"$FOUNDRY/cast" send 0x0000000071727De22E5E9d8BAf0edAc6f37da032 "depositTo(address)" "$PAYMASTER" --value 10ether --rpc-url "$RPC" --private-key "$KEY" >/dev/null
cd ../near/web
RPC=$RPC POLICY=$POLICY PAYMASTER=$PAYMASTER node e2e/smart.mjs
