// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.34;

import {DeployScript} from "./BaseDeploy.sol";
import {TimelockHandover} from "./governance/TimelockHandover.sol";
import {VmSafe} from "forge-std/Vm.sol";

/**
 * @title GovernanceHandover
 * @notice Puts the deployer behind a timelock on one chain (see {TimelockHandover}): Sepolia with a
 *         one-minute delay, and Base Sepolia likewise; Ethereum, BNB Chain, Base, Arbitrum and Robinhood Chain with seven days; any
 *         other chain reverts.
 *
 *      Run (the sender must be the deployer, the current guard admin):
 *        forge script script/GovernanceHandover.s.sol:GovernanceHandover --sig "deploy(string)" <chain> \
 *          --private-key $PK --broadcast
 *
 *      Then the timelock accepts the guard admin, once the guard's 7-day wait is over:
 *        script/governance/timelock.sh accept-admin <chain>
 *      and script/governance/check.sh <chain> prints PASS.
 *
 *      The timelock address is written to deployments/<chain>.toml as GOVERNANCE_TIMELOCK, on a
 *      broadcast only (a dry run without --broadcast writes nothing).
 */
contract GovernanceHandover is DeployScript, TimelockHandover {
    function deploy() public override {
        (, address sender,) = vm.readCallers();
        address timelock = _handover(sender);
        // Only a broadcast records it: after a dry run the timelock is not on chain, and timelock.sh and
        // check.sh would read one that does not exist.
        if (vm.isContext(VmSafe.ForgeContext.ScriptBroadcast)) saveAddress("GOVERNANCE_TIMELOCK", timelock);
    }
}
