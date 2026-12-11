// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarlinRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MarlinRangeFeeLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant Q = 2 ** 96;

    function testAccumulatorNeverNarrowsSilently() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        ledger.createRange(1, 1);
        try ledger.grow(1, uint256(1) << 32) {
            revert("expected AccumulatorOverflow");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AccumulatorOverflow.selector)),
                "wrong error"
            );
        }
        require(ledger.feeGrowthInsideOf(1) == 0, "inside accumulator must be unchanged");
        require(ledger.feeGrowthGlobal() == 0, "global accumulator must be unchanged");
        require(ledger.tickCursor() == 0, "cursor must be unchanged");
    }

    function testSettlementMultipliesBeforeDividing() external {
        MarlinRangeFeeLedger ledger = new MarlinRangeFeeLedger();
        address owner = address(0xB0B);
        ledger.createRange(1, 100);
        vm.prank(owner);
        ledger.openPosition(7, 1, 1e18);
        ledger.grow(1, 50);
        ledger.requestSettle(7);
        ledger.executeSettle(7);
        require(ledger.tokensOwedOf(7) == 5e17, "fees must be computed at full precision");
        vm.prank(owner);
        ledger.collect(7);
        require(ledger.balanceCollected(owner) == 5e17, "owner must receive the full settled amount");
    }
}
