// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity ^0.8.34;

import {Test} from "forge-std/Test.sol";
import {TimelockController} from "openzeppelin-contracts/contracts/governance/TimelockController.sol";
import {TimelockHandover} from "../../script/governance/TimelockHandover.sol";
import {TIMELOCK_CREATIONCODE} from "../../script/governance/TimelockInitCode.sol";

/**
 * @dev The timelock is deployed from pinned bytes, not compiled, so that its metadata hash - and with
 *      it the timelock's address - cannot move with the compiler. These tests hold the pin to two
 *      things: that it still lands the timelocks where they live, and that its code is still what
 *      the source compiles to.
 */
contract TimelockPinTest is Test, TimelockHandover {
    address constant DEPLOYER = 0x12EE2de7BF086388B1D560eb95e7191Edfab9823;

    function test_pinnedTimelockLandsTheLiveTimelocks() public pure {
        assertEq(_timelockAddress(DEPLOYER, SEPOLIA_TIMELOCK_DELAY), 0xa7BE91643898210F375A0934198BAC293A209a69);
        assertEq(_timelockAddress(DEPLOYER, MAINNET_TIMELOCK_DELAY), 0x7D82DDF1402d89f2012589120a3912DDEcAcaD76);
    }

    /**
     * @dev Only the trailing CBOR metadata may differ: an OpenZeppelin bump that changes what the
     *      timelock DOES fails here, and needs a deliberate new pin and new timelock addresses.
     */
    function test_pinnedTimelockMatchesTheSourceButForMetadata() public pure {
        assertEq(_stripMetadata(TIMELOCK_CREATIONCODE), _stripMetadata(type(TimelockController).creationCode));
    }

    /**
     * @dev Drops solc's CBOR blob ({ipfs, solc}: 51 bytes, then its length 0x0033). It is searched for
     *      rather than taken from the end, because via-IR places data after it in this creation code.
     */
    function _stripMetadata(bytes memory code) private pure returns (bytes memory out) {
        bytes7 marker = 0xa2646970667358;
        uint256 n = code.length;
        for (uint256 at; at + 53 <= n; ++at) {
            if (bytes7(_slice(code, at, 7)) != marker) continue;
            require(code[at + 51] == 0x00 && code[at + 52] == 0x33, "pin: unexpected metadata layout");
            return bytes.concat(_slice(code, 0, at), _slice(code, at + 53, n - at - 53));
        }
        return code;
    }

    function _slice(bytes memory b, uint256 from, uint256 len) private pure returns (bytes memory out) {
        out = new bytes(len);
        for (uint256 i; i < len; ++i) {
            out[i] = b[from + i];
        }
    }
}
