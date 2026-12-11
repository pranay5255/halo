// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LichenRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract LichenRangeFeeLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFreshPositionHasNoFeesWhenGrowthLimitIsReached() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        address fresh = address(0xF00D);
        ledger.reportFeeGrowth(uint256(type(uint128).max) - 5);
        try ledger.reportFeeGrowth(10) {
            vm.prank(fresh);
            ledger.increaseLiquidity(1);
            ledger.reportFeeGrowth(uint256(type(uint128).max));
            require(ledger.pendingFees(fresh) == 0, "fresh position must not accrue fees");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FeeGrowthOverflow.selector)),
                "unexpected growth error"
            );
            vm.prank(fresh);
            ledger.increaseLiquidity(1);
        }
        require(ledger.pendingFees(fresh) == 0, "fresh position must remain fee free");
        require(ledger.feeGrowthInside() == uint256(type(uint128).max) - 5);
    }
}
