#!/usr/bin/env bash
# Proves Tempo's Morpho vault and Uniswap rows on Tempo mainnet with eth_call:
# TempoProbe's code is placed by state override at an address that already
# holds the tokens, and runs each call through our checker, then for real.
# Nothing is sent and no key is used.
set -euo pipefail
cd "$(dirname "$0")/.."
FORGE=${FORGE:-forge}
CAST=${CAST:-cast}
RPC=${TEMPO_RPC_URL:-https://rpc.tempo.xyz}

$FORGE build --offline >/dev/null 2>&1
CODE=$($FORGE inspect TempoProbe deployedBytecode)

OUSD=0x20c0000000000000000000006a37DA5C996874BE
PATHUSD=0x20C0000000000000000000000000000000000000
USDCE=0x20C000000000000000000000b9537d11c60E8b50
VAULT=0x0D136e26B4D9e4836fc5cb202baeb49Cb6f5df48
# Holders used as the probe's address: Uniswap's V4 PoolManager holds OUSD (the
# vault test doesn't touch it); a V3 pool holds a little pathUSD (the swap runs
# through V4, so the V3 pool isn't used).
OUSD_HOLDER=0x33620f62C5b9B2086dD6b62F4A297A9f30347029
PATHUSD_HOLDER=0x6d682b729773e26296b0df9ffef1d2ae2710cd2f

echo "Morpho vault (100 OUSD in, all shares redeemed): shares, assets back, allowance left"
$CAST call "$OUSD_HOLDER" "vault(address,address,uint256)(uint256,uint256,uint256)" \
  "$VAULT" "$OUSD" 100000000 --override-code "$OUSD_HOLDER:$CODE" --rpc-url "$RPC"

echo "Uniswap V4 via the Universal Router (5 pathUSD to USDC.e, 0.01% hookless pool): spent, received"
$CAST call "$PATHUSD_HOLDER" "swapV4(address,address,uint24,int24,uint128)(uint256,uint256)" \
  "$PATHUSD" "$USDCE" 100 1 5000000 --override-code "$PATHUSD_HOLDER:$CODE" --rpc-url "$RPC"
