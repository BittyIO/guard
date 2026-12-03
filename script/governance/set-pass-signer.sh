#!/usr/bin/env bash
# Names the premium pass signer on the testnet guards: the key the web signs passes with
# (PREMIUM_PASS_TESTNET_SIGNER_PRIVATE_KEY). Testnets must never name the mainnet signer, or a
# testnet purchase would carry premium onto mainnet vaults.
#
#   set-pass-signer.sh <signer address> [sepolia|base-sepolia ...]   (default: both)
#
# Sepolia's guard config is the timelock's, so the call goes through timelock.sh (60s delay).
# Base Sepolia has no timelock yet, so the deployer sends it directly.
# The key is read from $PK and never printed (zsh): read -s "PK?Private key: " && echo; export PK
set -euo pipefail
cd "$(dirname "$0")/../.."

G=0x000000000F5fcD35885BfE4c700042cE7cb39554
KEY=$(cast keccak bitty.premium.passSigner)

[ $# -ge 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
SIGNER=$1; shift
[[ $SIGNER =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "not an address: $SIGNER" >&2; exit 1; }
[ -n "${PK:-}" ] || { echo "set PK first (see the header of this script)" >&2; exit 1; }
CHAINS=("$@"); [ ${#CHAINS[@]} -gt 0 ] || CHAINS=(sepolia base-sepolia)
DATA=$(cast calldata 'setAddress(bytes32,address)' "$KEY" "$SIGNER")
lc() { echo "$1" | tr '[:upper:]' '[:lower:]'; }

for c in "${CHAINS[@]}"; do
  case $c in
    sepolia) R=https://ethereum-sepolia-rpc.publicnode.com ;;
    base-sepolia) R=https://base-sepolia-rpc.publicnode.com ;;
    *) echo "testnets only: $c" >&2; exit 1 ;;
  esac
  now=$(cast call $G 'getAddress(bytes32)(address)' "$KEY" --rpc-url "$R")
  if [ "$(lc "$now")" = "$(lc "$SIGNER")" ]; then echo "== $c already names $SIGNER"; continue; fi
  echo "== $c: passSigner $now -> $SIGNER"
  if [ "$c" = sepolia ]; then
    script/governance/timelock.sh run sepolia guard "$DATA"
  else
    cast send $G "$DATA" --rpc-url "$R" --private-key "$PK" | grep -E '^(status|transactionHash)'
  fi
  echo "   now: $(cast call $G 'getAddress(bytes32)(address)' "$KEY" --rpc-url "$R")"
done
