#!/usr/bin/env bash
# Sends a call through the governance timelock from the deployer key.
#
#   timelock.sh schedule     <chain> <target> <calldata> [salt]   queue a call
#   timelock.sh execute      <chain> <target> <calldata> [salt]   run it once its delay has passed
#   timelock.sh run          <chain> <target> <calldata>          schedule, wait the delay, execute
#                                                                  (only where the delay is under an hour)
#   timelock.sh cancel       <chain> <operation id>               drop a queued call
#   timelock.sh status       <chain> <target> <calldata> [salt]   is it queued / ready / done
#   timelock.sh accept-admin <chain>                              the timelock accepts the guard admin;
#                                                                  on a long delay, run it again once ready
#   timelock.sh batch-schedule <chain> <file> [salt]              queue every call in <file> as one operation
#   timelock.sh batch-execute  <chain> <file> [salt]              run it once its delay has passed
#   timelock.sh batch-status   <chain> <file> [salt]              is it queued / ready / done
#
# A batch file has one call per line, `<target> <calldata>`; blank lines and # comments are skipped.
# The calls run in file order and all-or-nothing. Before queueing, each is simulated as the timelock
# against the chain as it is now, and nothing is sent if one reverts.
#
# <target> is an address, or "guard" for the Bitty guard. <calldata> comes from `cast calldata`, e.g.
#   timelock.sh run sepolia guard "$(cast calldata 'setUint(bytes32,uint256)' <key> 1)"
# The salt defaults to 0; a call identical to one already executed needs a different salt.
#
# The key is read from $PK and never printed. Set it with a hidden prompt (zsh):
#   read -s "PK?Private key: " && echo; export PK
# Needs: cast, and GOVERNANCE_TIMELOCK in deployments/<chain>.toml (written by GovernanceHandover).
set -euo pipefail
cd "$(dirname "$0")/../.."

GUARD=0x000000000F5fcD35885BfE4c700042cE7cb39554
ZERO=0x0000000000000000000000000000000000000000000000000000000000000000

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
[ $# -ge 2 ] || usage
cmd=$1 chain=$2

case $chain in
  sepolia) R=https://ethereum-sepolia-rpc.publicnode.com ;;
  base-sepolia) R=https://base-sepolia-rpc.publicnode.com ;;
  mainnet) R=https://ethereum-rpc.publicnode.com ;;
  bsc) R=https://bsc-dataseed.bnbchain.org ;; # publicnode asks a token for some of what cast send reads
  base) R=https://mainnet.base.org ;; # publicnode asks a token for some of what cast send reads
  arbitrum) R=https://arb1.arbitrum.io/rpc ;; # likewise
  robinhood) R=https://rpc.mainnet.chain.robinhood.com ;;
  *) echo "unknown chain: $chain" >&2; exit 1 ;;
esac
TL=$(grep -E '^GOVERNANCE_TIMELOCK *=' "deployments/$chain.toml" | cut -d'"' -f2 || true)
[ -n "$TL" ] || { echo "no GOVERNANCE_TIMELOCK in deployments/$chain.toml - run GovernanceHandover first" >&2; exit 1; }
DELAY=$(cast call "$TL" 'getMinDelay()(uint256)' --rpc-url "$R" | cut -d' ' -f1)

target() { [ "$1" = guard ] && echo $GUARD || echo "$1"; }
need_key() { [ -n "${PK:-}" ] || { echo "set PK first (see the header of this script)" >&2; exit 1; }; }
op_id() { cast call "$TL" 'hashOperation(address,uint256,bytes,bytes32,bytes32)(bytes32)' "$1" 0 "$2" $ZERO "$3" --rpc-url "$R"; }
send() { cast send "$TL" "$@" --rpc-url "$R" --private-key "$PK" | grep -E '^(status|transactionHash)'; }

state() { # <id> -> unset | waiting | ready | done
  local s
  s=$(cast call "$TL" 'getOperationState(bytes32)(uint8)' "$1" --rpc-url "$R")
  case $s in 0) echo unset ;; 1) echo waiting ;; 2) echo ready ;; 3) echo done ;; *) echo "state $s" ;; esac
}

schedule() { # <to> <data> <salt>
  need_key
  echo "schedule on $TL (delay ${DELAY}s): op $(op_id "$1" "$2" "$3")"
  send 'schedule(address,uint256,bytes,bytes32,bytes32,uint256)' "$1" 0 "$2" $ZERO "$3" "$DELAY"
}

execute() { # <to> <data> <salt>
  need_key
  local id s
  id=$(op_id "$1" "$2" "$3"); s=$(state "$id")
  [ "$s" = ready ] || { echo "op $id is $s, not ready - nothing sent" >&2; exit 1; }
  echo "execute op $id"
  send 'execute(address,uint256,bytes,bytes32,bytes32)' "$1" 0 "$2" $ZERO "$3"
}

batch_load() { # <file> -> TS VS DS: cast array literals of the targets, values and calldatas
  [ -f "$1" ] || { echo "no batch file $1" >&2; exit 1; }
  local t d rest n=0
  TS="" VS="" DS="" CALLS=()
  while read -r t d rest || [ -n "$t" ]; do
    { [ -z "$t" ] || [ "${t:0:1}" = "#" ]; } && continue
    [[ $d =~ ^0x[0-9a-fA-F]{8} ]] || { echo "bad calldata on the line for $t: $d" >&2; exit 1; }
    t=$(target "$t")
    TS+="${TS:+,}$t" VS+="${VS:+,}0" DS+="${DS:+,}$d"
    CALLS+=("$t $d"); n=$((n + 1))
  done < "$1"
  [ $n -gt 0 ] || { echo "no calls in $1" >&2; exit 1; }
  TS="[$TS]" VS="[$VS]" DS="[$DS]"
}
batch_id() { cast call "$TL" 'hashOperationBatch(address[],uint256[],bytes[],bytes32,bytes32)(bytes32)' "$TS" "$VS" "$DS" $ZERO "$1" --rpc-url "$R"; }

batch_simulate() { # every call, as the timelock, now; exits if one reverts
  local c out bad=0 i=0
  for c in "${CALLS[@]}"; do
    i=$((i + 1))
    if out=$(cast call --from "$TL" ${c%% *} "${c#* }" --rpc-url "$R" 2>&1); then
      echo "  $i. ok      ${c%% *} ${c#* }" | cut -c1-110
    else
      echo "  $i. REVERTS ${c%% *} ${c#* }" | cut -c1-110; echo "     $out" | head -2; bad=1
    fi
  done
  [ $bad = 0 ] || { echo "a call reverts as the timelock today - nothing sent" >&2; exit 1; }
  # The guard takes an implementation or a protocol without checking it holds code, so the simulation
  # passes a mistyped or not-yet-deployed address; it would only fail in use, a delay later.
  local d a sel
  for c in "${CALLS[@]}"; do
    d=${c#* }; sel=${d:0:10}
    case $sel in
      $(cast sig 'setImplementation(address,uint8)')) a=$(cast decode-calldata 'setImplementation(address,uint8)' "$d" | head -1) ;;
      $(cast sig 'addProtocols(address[],uint8[])')) a=$(cast decode-calldata 'addProtocols(address[],uint8[])' "$d" | head -1 | tr -d '[],') ;;
      *) continue ;;
    esac
    for a in $a; do
      [ "$(cast codesize "$a" --rpc-url "$R")" -gt 0 ] \
        || { echo "no code at $a (in a ${sel} call) - deploy it first; nothing sent" >&2; bad=1; }
    done
  done
  [ $bad = 0 ] || exit 1
}

# Waiting in this shell is only sensible for a short delay; a mainnet's days are waited between runs.
SHORT_DELAY=3600

ready_at() { # <id> -> local time the op becomes executable
  date -r "$(cast call "$TL" 'getTimestamp(bytes32)(uint256)' "$1" --rpc-url "$R" | cut -d' ' -f1)"
}

wait_ready() { # <id>
  local s
  while :; do
    s=$(state "$1")
    [ "$s" = ready ] && return
    [ "$s" = waiting ] || { echo "op $1 is $s - stopping" >&2; exit 1; }
    sleep 10
  done
}

case $cmd in
  schedule) schedule "$(target "$3")" "$4" "${5:-$ZERO}" ;;
  execute) execute "$(target "$3")" "$4" "${5:-$ZERO}" ;;
  status) id=$(op_id "$(target "$3")" "$4" "${5:-$ZERO}"); echo "op $id: $(state "$id")" ;;
  cancel) need_key; echo "cancel op $3"; send 'cancel(bytes32)' "$3" ;;
  run)
    [ "$DELAY" -le $SHORT_DELAY ] \
      || { echo "the delay is ${DELAY}s: use schedule now and execute once it has passed" >&2; exit 1; }
    to=$(target "$3"); salt=$(cast keccak "$(date +%s)$RANDOM")
    schedule "$to" "$4" "$salt"
    echo "waiting ${DELAY}s for the delay (salt $salt)"
    wait_ready "$(op_id "$to" "$4" "$salt")"
    execute "$to" "$4" "$salt"
    ;;
  accept-admin)
    read -r pending at < <(cast call $GUARD 'pendingDefaultAdmin()(address,uint48)' --rpc-url "$R" | tr '\n' ' '; echo)
    at=${at%% *}
    [ "$(echo "$pending" | tr '[:upper:]' '[:lower:]')" = "$(echo "$TL" | tr '[:upper:]' '[:lower:]')" ] \
      || { echo "the guard's pending admin is $pending, not the timelock - nothing sent" >&2; exit 1; }
    now=$(cast block latest -f timestamp --rpc-url "$R")
    # The guard accepts strictly after `at`; the execute lands at least DELAY after the schedule.
    [ $((now + DELAY)) -gt "$at" ] \
      || { echo "too early: the guard accepts from $(date -r "$at") on - nothing sent" >&2; exit 1; }
    p=$(cast calldata 'acceptDefaultAdminTransfer()')
    id=$(op_id $GUARD "$p" $ZERO)
    [ "$(state "$id")" = unset ] && schedule $GUARD "$p" $ZERO
    if [ "$DELAY" -gt $SHORT_DELAY ] && [ "$(state "$id")" != ready ]; then
      echo "scheduled: op $id is ready from $(ready_at "$id") - run accept-admin again then"
      exit 0
    fi
    echo "waiting ${DELAY}s for the delay"
    wait_ready "$id"
    execute $GUARD "$p" $ZERO
    echo "guard admin now: $(cast call $GUARD 'defaultAdmin()(address)' --rpc-url "$R")"
    ;;
  batch-schedule)
    need_key; batch_load "$3"; salt=${4:-$ZERO}; id=$(batch_id "$salt")
    [ "$(state "$id")" = unset ] || { echo "op $id is already $(state "$id") - nothing sent" >&2; exit 1; }
    echo "simulating ${#CALLS[@]} calls as the timelock $TL:"
    batch_simulate
    echo "scheduleBatch on $TL (delay ${DELAY}s): op $id"
    send 'scheduleBatch(address[],uint256[],bytes[],bytes32,bytes32,uint256)' "$TS" "$VS" "$DS" $ZERO "$salt" "$DELAY"
    echo "ready from $(ready_at "$id") - run batch-execute then"
    ;;
  batch-execute)
    need_key; batch_load "$3"; salt=${4:-$ZERO}; id=$(batch_id "$salt"); s=$(state "$id")
    [ "$s" = ready ] || { echo "op $id is $s, not ready - nothing sent" >&2; exit 1; }
    echo "executeBatch op $id (${#CALLS[@]} calls)"
    send 'executeBatch(address[],uint256[],bytes[],bytes32,bytes32)' "$TS" "$VS" "$DS" $ZERO "$salt"
    ;;
  batch-status)
    batch_load "$3"; id=$(batch_id "${4:-$ZERO}"); s=$(state "$id")
    [ "$s" = waiting ] && s="waiting, ready from $(ready_at "$id")"
    echo "op $id: $s"
    ;;
  *) usage ;;
esac
