// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LichenRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract LichenRangeFeeLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event FeeGrowthReported(uint256 delta, uint256 feeGrowthInside);
    event LiquidityIncreased(address indexed account, uint256 amount, uint256 newLiquidity, uint256 settledFees);
    event LiquidityDecreased(address indexed account, uint256 amount, uint256 newLiquidity, uint256 settledFees);
    event FeesCollected(address indexed account, uint256 amount);

    function testIncreaseLiquidityEmitsAndTracksPosition() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        vm.expectEmit(true, false, false, true, address(ledger));
        emit LiquidityIncreased(address(this), 100, 100, 0);
        ledger.increaseLiquidity(100);
        assertPosition(ledger, address(this), 100, 0, 0);
        require(ledger.liquidityCap() == 1_000_000);
        require(ledger.growthReporter() == address(this));
        require(ledger.feeGrowthInside() == 0);
    }

    function testGrowthSettlesOnIncreaseAndCollect() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        ledger.increaseLiquidity(100);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit FeeGrowthReported(2e18, 2e18);
        ledger.reportFeeGrowth(2e18);
        require(ledger.pendingFees(address(this)) == 200);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit LiquidityIncreased(address(this), 50, 150, 200);
        ledger.increaseLiquidity(50);
        assertPosition(ledger, address(this), 150, 2e18, 200);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesCollected(address(this), 200);
        uint256 collected = ledger.collectFees();
        require(collected == 200);
        assertPosition(ledger, address(this), 150, 2e18, 0);
        require(ledger.pendingFees(address(this)) == 0);
    }

    function testDecreaseSettlesAndCollectsLaterGrowth() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        ledger.increaseLiquidity(500);
        ledger.reportFeeGrowth(1e18);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit LiquidityDecreased(address(this), 200, 300, 500);
        ledger.decreaseLiquidity(200);
        assertPosition(ledger, address(this), 300, 1e18, 500);
        ledger.reportFeeGrowth(1e18);
        require(ledger.pendingFees(address(this)) == 800);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesCollected(address(this), 800);
        uint256 collected = ledger.collectFees();
        require(collected == 800);
        assertPosition(ledger, address(this), 300, 2e18, 0);
    }

    function testMultipleActorsHaveIndependentPositions() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        address first = address(0xA11CE);
        address second = address(0xB0B);
        vm.prank(first);
        ledger.increaseLiquidity(100);
        vm.prank(second);
        ledger.increaseLiquidity(200);
        ledger.reportFeeGrowth(1e18);
        require(ledger.pendingFees(first) == 100);
        require(ledger.pendingFees(second) == 200);
        vm.prank(first);
        ledger.increaseLiquidity(25);
        assertPosition(ledger, first, 125, 1e18, 100);
        vm.prank(second);
        ledger.decreaseLiquidity(50);
        assertPosition(ledger, second, 150, 1e18, 200);
        ledger.reportFeeGrowth(1e18);
        require(ledger.pendingFees(first) == 225);
        require(ledger.pendingFees(second) == 350);
    }

    function testCapAppliesToEveryContributionAndIsPerAccount() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        ledger.increaseLiquidity(600_000);
        ledger.increaseLiquidity(400_000);
        assertPosition(ledger, address(this), 1_000_000, 0, 0);
        try ledger.increaseLiquidity(1) {
            revert("expected AccountCapExceeded");
        } catch (bytes memory reason) {
            requireError(reason, IContract.AccountCapExceeded.selector);
        }
        assertPosition(ledger, address(this), 1_000_000, 0, 0);
        address other = address(0xCAFE);
        vm.prank(other);
        ledger.increaseLiquidity(1_000_000);
        assertPosition(ledger, other, 1_000_000, 0, 0);
    }

    function testZeroAmountRevertsAcrossEntryPoints() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        try ledger.increaseLiquidity(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            requireError(reason, IContract.ZeroAmount.selector);
        }
        try ledger.decreaseLiquidity(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            requireError(reason, IContract.ZeroAmount.selector);
        }
        try ledger.reportFeeGrowth(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            requireError(reason, IContract.ZeroAmount.selector);
        }
    }

    function testOnlyReporterCanReportGrowth() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        vm.prank(address(0xBAD));
        try ledger.reportFeeGrowth(1) {
            revert("expected OnlyGrowthReporter");
        } catch (bytes memory reason) {
            requireError(reason, IContract.OnlyGrowthReporter.selector);
        }
        ledger.reportFeeGrowth(1);
        require(ledger.feeGrowthInside() == 1);
    }

    function testInsufficientLiquidityRevertsWithoutChangingPosition() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        ledger.increaseLiquidity(10);
        try ledger.decreaseLiquidity(11) {
            revert("expected InsufficientLiquidity");
        } catch (bytes memory reason) {
            requireError(reason, IContract.InsufficientLiquidity.selector);
        }
        assertPosition(ledger, address(this), 10, 0, 0);
    }

    function testCollectWithoutFeesReverts() external {
        LichenRangeFeeLedger ledger = new LichenRangeFeeLedger(address(this));
        try ledger.collectFees() returns (uint256 amount) {
            revert("expected NoFees");
        } catch (bytes memory reason) {
            requireError(reason, IContract.NoFees.selector);
        }
        require(ledger.pendingFees(address(this)) == 0);
    }

    function assertPosition(
        LichenRangeFeeLedger ledger,
        address account,
        uint256 expectedLiquidity,
        uint256 expectedDebt,
        uint256 expectedCredit
    ) private view {
        (uint256 liquidity, uint256 feeDebt, uint256 feeCredit) = ledger.positionOf(account);
        require(liquidity == expectedLiquidity, "liquidity mismatch");
        require(feeDebt == expectedDebt, "fee debt mismatch");
        require(feeCredit == expectedCredit, "fee credit mismatch");
    }

    function requireError(bytes memory reason, bytes4 selector) private pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(selector)), "unexpected revert");
    }
}
