// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CobaltRangeFeeLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract CobaltRangeFeeLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    uint256 private constant Q64 = 1 << 64;

    event RangeRegistered(uint256 indexed rangeId, uint64 lowerTick, uint64 upperTick);
    event RangeActivated(uint256 indexed rangeId, uint64 tick);
    event LiquidityDecreased(address indexed account, uint256 indexed rangeId, uint256 amount, uint256 settledFees);
    event VolumeProcessed(
        address indexed payer,
        uint256 indexed rangeId,
        uint256 volume,
        uint256 feeAmount,
        uint256 growthDelta,
        uint256 dust
    );
    event FeesCollected(address indexed account, uint256 amount);
    event DustSwept(address indexed recipient, uint256 amount);

    receive() external payable {}

    function testRangeRegistrationAndActivation() external {
        CobaltRangeFeeLedger ledger = _deploy();
        vm.expectEmit(true, false, false, true, address(ledger));
        emit RangeRegistered(1, 10, 20);
        ledger.registerRange(10, 20);
        require(ledger.rangeCount() == 1, "range count");
        require(ledger.feeCollector() == address(this), "collector");

        vm.expectEmit(true, false, false, true, address(ledger));
        emit RangeActivated(1, 15);
        ledger.activateRange(1, 15);
        require(ledger.activeRangeId() == 1, "active range");
        require(ledger.tickCursor() == 15, "cursor");
    }

    function testTierScheduleUsesVolumeAtStartOfEachCall() external {
        CobaltRangeFeeLedger ledger = _activeLedger(1_000_000_000);
        require(ledger.currentFeeBps() == 40, "initial tier");
        require(ledger.previewFee(0) == 0, "zero preview");
        require(ledger.previewFee(1) == 1, "fee rounds up");
        require(ledger.previewFee(250) == 1, "exact fee");
        require(ledger.previewFee(251) == 2, "fractional fee");

        vm.deal(address(this), 14_000);
        ledger.processVolume{value: 4_000}(1_000_000);
        require(ledger.currentFeeBps() == 25, "middle tier");
        require(ledger.previewFee(1_000) == 3, "middle tier preview");

        ledger.processVolume{value: 10_000}(4_000_000);
        require(ledger.currentFeeBps() == 10, "top tier");
        require(ledger.previewFee(1_000) == 1, "top tier preview");
        require(ledger.totalVolume() == 5_000_000, "volume total");
        require(ledger.totalFeesReceived() == 14_000, "fee total");
    }

    function testVolumeProcessingEmitsAndTracksGrowthAndDust() external {
        CobaltRangeFeeLedger ledger = _activeLedger(3);
        uint256 growth = (4 * Q64) / 3;
        vm.deal(address(this), 4);

        vm.expectEmit(true, true, false, true, address(ledger));
        emit VolumeProcessed(address(this), 1, 1_000, 4, growth, 1);
        ledger.processVolume{value: 4}(1_000);

        require(_growth(ledger, 1) == growth, "range growth");
        require(ledger.globalFeeGrowth() == growth, "global growth");
        require(ledger.protocolDust() == 1, "dust");
        require(ledger.pendingFees(1, address(this)) == 3, "pending fees");
        require(ledger.totalFeesReceived() == 4, "received");
        require(address(ledger).balance == 4, "native balance");
    }

    function testMultipleAccountsSettleAndCollectTheirShares() external {
        CobaltRangeFeeLedger ledger = _activeLedger(0);
        vm.prank(ALICE);
        ledger.increaseLiquidity(1, 6);
        vm.prank(BOB);
        ledger.increaseLiquidity(1, 4);

        vm.deal(address(this), 10);
        ledger.processVolume{value: 10}(2_500);
        require(ledger.pendingFees(1, ALICE) == 6, "Alice pending");
        require(ledger.pendingFees(1, BOB) == 4, "Bob pending");

        vm.expectEmit(true, true, false, true, address(ledger));
        emit LiquidityDecreased(ALICE, 1, 2, 6);
        vm.prank(ALICE);
        ledger.decreaseLiquidity(1, 2);
        require(ledger.claimableFees(ALICE) == 6, "Alice settled");
        require(ledger.pendingFees(1, ALICE) == 0, "Alice snapshot");

        vm.expectEmit(true, false, false, true, address(ledger));
        emit FeesCollected(ALICE, 6);
        vm.prank(ALICE);
        ledger.collectFees();
        require(ALICE.balance == 6, "Alice payment");

        vm.prank(BOB);
        ledger.increaseLiquidity(1, 1);
        require(ledger.claimableFees(BOB) == 4, "Bob settled");
        vm.prank(BOB);
        ledger.collectFees();
        require(BOB.balance == 4, "Bob payment");
        require(ledger.totalFeesPaid() == 10, "paid total");
        require(ledger.totalFeesReceived() == 10, "received total");
        require(address(ledger).balance == 0, "empty ledger");
    }

    function testLatePositionStartsAtCurrentGrowth() external {
        CobaltRangeFeeLedger ledger = _activeLedger(4);
        vm.deal(address(this), 8);
        ledger.processVolume{value: 4}(1_000);

        vm.prank(ALICE);
        ledger.increaseLiquidity(1, 4);
        require(ledger.pendingFees(1, ALICE) == 0, "no earlier fees");
        require(ledger.claimableFees(ALICE) == 0, "no earlier settlement");
        require(_positionSnapshot(ledger, 1, ALICE) == ledger.globalFeeGrowth(), "current snapshot");

        ledger.processVolume{value: 4}(1_000);
        require(ledger.pendingFees(1, ALICE) == 2, "later Alice share");
        require(ledger.pendingFees(1, address(this)) == 6, "creator share");

        vm.prank(ALICE);
        ledger.decreaseLiquidity(1, 4);
        require(ledger.claimableFees(ALICE) == 2, "Alice later settlement");
        require(ledger.pendingFees(1, address(this)) == 6, "creator remains pending");
    }

    function testCollectionAndDustSweepCompleteAccounting() external {
        CobaltRangeFeeLedger ledger = _activeLedger(3);
        vm.deal(address(this), 4);
        ledger.processVolume{value: 4}(1_000);
        ledger.decreaseLiquidity(1, 3);
        require(ledger.claimableFees(address(this)) == 3, "settled amount");

        ledger.collectFees();
        require(ledger.claimableFees(address(this)) == 0, "ledger cleared");
        require(ledger.totalFeesPaid() == 3, "position payment");
        require(ledger.protocolDust() == 1, "dust retained");
        require(address(ledger).balance == 1, "dust balance");

        vm.expectEmit(true, false, false, true, address(ledger));
        emit DustSwept(address(this), 1);
        ledger.sweepDust();
        require(ledger.protocolDust() == 0, "dust cleared");
        require(ledger.totalFeesPaid() == 4, "all payments");
        require(address(ledger).balance == 0, "fully paid");
    }

    function testModificationValidation() external {
        CobaltRangeFeeLedger ledger = _activeLedger(1);
        try ledger.increaseLiquidity(1, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.ZeroAmount.selector), "zero increase selector");
        }

        try ledger.decreaseLiquidity(1, 2) {
            revert("expected InsufficientLiquidity");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.InsufficientLiquidity.selector), "decrease selector");
        }

        try ledger.increaseLiquidity(99, 1) {
            revert("expected UnknownRange");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.UnknownRange.selector), "unknown range selector");
        }
        require(ledger.globalFeeGrowth() == 0, "growth unchanged");
    }

    function testVolumeRequirements() external {
        CobaltRangeFeeLedger ledger = _deploy();
        vm.deal(address(this), 2);
        try ledger.processVolume{value: 0}(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.ZeroAmount.selector), "zero volume selector");
        }

        try ledger.processVolume{value: 1}(250) {
            revert("expected NoActiveRange");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.NoActiveRange.selector), "active range selector");
        }

        ledger.registerRange(0, 10);
        ledger.activateRange(1, 0);
        try ledger.processVolume{value: 1}(250) {
            revert("expected NoActiveLiquidity");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.NoActiveLiquidity.selector), "liquidity selector");
        }
        require(ledger.totalVolume() == 0, "volume unchanged");
    }

    function testIncorrectFeeRevertsWithBothAmounts() external {
        CobaltRangeFeeLedger ledger = _activeLedger(10);
        vm.deal(address(this), 4);
        try ledger.processVolume{value: 3}(1_000) {
            revert("expected IncorrectFee");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectFee.selector, 4, 3)),
                "incorrect fee selector and arguments"
            );
        }
        require(ledger.totalVolume() == 0, "volume unchanged");
        require(ledger.totalFeesReceived() == 0, "fees unchanged");
        require(ledger.globalFeeGrowth() == 0, "growth unchanged");
    }

    function testRangeAccessAndTickBoundaries() external {
        CobaltRangeFeeLedger ledger = _deploy();
        vm.prank(ALICE);
        try ledger.registerRange(0, 10) {
            revert("expected OnlyCollector");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.OnlyCollector.selector), "register access selector");
        }

        try ledger.registerRange(9, 9) {
            revert("expected InvalidRange");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.InvalidRange.selector), "invalid range selector");
        }

        ledger.registerRange(0, 10);
        vm.prank(ALICE);
        try ledger.activateRange(1, 0) {
            revert("expected OnlyCollector");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.OnlyCollector.selector), "activation access selector");
        }

        try ledger.activateRange(1, 10) {
            revert("expected TickOutsideRange");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.TickOutsideRange.selector), "tick selector");
        }
        ledger.activateRange(1, 9);
        require(ledger.tickCursor() == 9, "valid upper boundary predecessor");
    }

    function testEmptyCollectionAndSweepReverts() external {
        CobaltRangeFeeLedger ledger = _deploy();
        try ledger.collectFees() {
            revert("expected NothingToCollect");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.NothingToCollect.selector), "collection selector");
        }

        try ledger.sweepDust() {
            revert("expected NothingToCollect");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.NothingToCollect.selector), "empty dust selector");
        }

        vm.prank(ALICE);
        try ledger.sweepDust() {
            revert("expected OnlyCollector");
        } catch (bytes memory reason) {
            require(_matches(reason, IContract.OnlyCollector.selector), "sweep access selector");
        }
    }

    function _deploy() private returns (CobaltRangeFeeLedger ledger) {
        ledger = new CobaltRangeFeeLedger(address(this));
    }

    function _activeLedger(uint256 liquidity) private returns (CobaltRangeFeeLedger ledger) {
        ledger = _deploy();
        ledger.registerRange(0, 1_000);
        ledger.activateRange(1, 500);
        if (liquidity != 0) ledger.increaseLiquidity(1, liquidity);
    }

    function _growth(CobaltRangeFeeLedger ledger, uint256 rangeId) private view returns (uint256) {
        (, , , uint256 growth) = ledger.rangeInfo(rangeId);
        return growth;
    }

    function _positionSnapshot(CobaltRangeFeeLedger ledger, uint256 rangeId, address account) private view returns (uint256) {
        (, uint256 snapshot) = ledger.positionInfo(rangeId, account);
        return snapshot;
    }

    function _matches(bytes memory reason, bytes4 selector) private pure returns (bool) {
        return keccak256(reason) == keccak256(abi.encodeWithSelector(selector));
    }
}
