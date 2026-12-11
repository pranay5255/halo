// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract CobaltRangeFeeLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant WIDE_FEE = 18_446_744_073_709_551_615;
    uint256 private constant WIDE_VOLUME = 4_611_686_018_427_387_903_750;

    receive() external payable {}

    function testWideGrowthDoesNotWrapLaterSettlement() external {
        CobaltRangeFeeLedger ledger = _ledgerWithLiquidity(1);
        vm.deal(address(this), WIDE_FEE + 1);
        ledger.processVolume{value: WIDE_FEE}(WIDE_VOLUME);

        ledger.decreaseLiquidity(1, 1);
        ledger.increaseLiquidity(1, 1);
        try ledger.processVolume{value: 1}(1) {
            require(ledger.totalVolume() == WIDE_VOLUME + 1, "accepted call volume");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.AccumulatorOverflow.selector), "boundary error selector");
        }

        ledger.increaseLiquidity(1, 1);
        uint256 storedGrowth = _growth(ledger, 1);
        require(storedGrowth == ledger.globalFeeGrowth(), "stored growth must retain the full accumulator");
        require(ledger.claimableFees(address(this)) == WIDE_FEE, "earlier settlement changed");
        require(
            ledger.totalFeesReceived()
                == ledger.claimableFees(address(this)) + ledger.totalFeesPaid() + ledger.protocolDust(),
            "fee accounting must balance after the boundary call"
        );
    }

    function testFeeRoundingConservesValueAndRetainsDust() external {
        CobaltRangeFeeLedger ledger = _ledgerWithLiquidity(3);
        vm.deal(address(this), 4);
        ledger.processVolume{value: 4}(1_000);

        require(ledger.totalFeesReceived() == 4, "fees added");
        require(ledger.pendingFees(1, address(this)) == 3, "rounded position share");
        require(ledger.protocolDust() == 1, "division remainder stays with pool");
        require(
            ledger.pendingFees(1, address(this)) + ledger.protocolDust() == ledger.totalFeesReceived(),
            "rounded distribution must not exceed fees added"
        );

        ledger.decreaseLiquidity(1, 3);
        require(ledger.claimableFees(address(this)) == 3, "settled once");
        require(ledger.pendingFees(1, address(this)) == 0, "no remaining position share");
        ledger.collectFees();
        require(ledger.totalFeesPaid() == 3, "position collection");
        require(ledger.protocolDust() == 1, "collection cannot take dust");
        require(address(ledger).balance == 1, "dust remains held");

        ledger.sweepDust();
        require(ledger.totalFeesPaid() == 4, "dust paid once");
        require(ledger.totalFeesPaid() <= ledger.totalFeesReceived(), "payments bounded by fees added");
        require(ledger.protocolDust() == 0, "dust ledger cleared");
        require(address(ledger).balance == 0, "all accounted value paid");
    }

    function _ledgerWithLiquidity(uint256 liquidity) private returns (CobaltRangeFeeLedger ledger) {
        ledger = new CobaltRangeFeeLedger(address(this));
        ledger.registerRange(0, 100);
        ledger.activateRange(1, 50);
        ledger.increaseLiquidity(1, liquidity);
    }

    function _growth(CobaltRangeFeeLedger ledger, uint256 rangeId) private view returns (uint256) {
        (, , , uint256 growth) = ledger.rangeInfo(rangeId);
        return growth;
    }

    function _matches(bytes memory reason, bytes4 selector) private pure returns (bool) {
        return keccak256(reason) == keccak256(abi.encodeWithSelector(selector));
    }
}
