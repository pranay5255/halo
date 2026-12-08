// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MicaTierCounter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MicaTierCounterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event VersionInstalled(
        uint256 indexed version,
        uint256 tierOneLimit,
        uint256 tierTwoLimit,
        uint256 tierOnePrice,
        uint256 tierTwoPrice,
        uint256 tierThreePrice
    );
    event CounterBumped(
        address indexed account,
        uint256 amount,
        uint256 newCounter,
        uint256 feePaid,
        uint256 version
    );
    event FeesWithdrawn(address indexed to, uint256 amount);

    function testDefaultTierConfigAndAdmin() external {
        MicaTierCounter counter = new MicaTierCounter();
        require(counter.admin() == address(this));
        require(counter.activeVersion() == 1);
        require(counter.counter() == 0);
        require(counter.collectedFees() == 0);

        (uint256 tierOneLimit, uint256 tierTwoLimit, uint256 tierOnePrice, uint256 tierTwoPrice, uint256 tierThreePrice) = counter.currentTierConfig();
        require(tierOneLimit == 10);
        require(tierTwoLimit == 25);
        require(tierOnePrice == 0.01 ether);
        require(tierTwoPrice == 0.02 ether);
        require(tierThreePrice == 0.03 ether);
    }

    function testInstallVersionEmitsAndPreservesCounterState() external {
        MicaTierCounter counter = new MicaTierCounter();
        vm.deal(address(this), 5 ether);

        uint256 firstFee = counter.quoteFee(address(this), 3);
        counter.bump{value: firstFee}(3);
        require(counter.counter() == 3);
        require(counter.volumeOf(address(this)) == 3);

        vm.expectEmit(true, false, false, true, address(counter));
        emit VersionInstalled(2, 5, 8, 0.02 ether, 0.03 ether, 0.05 ether);
        counter.installVersion(2, 5, 8, 0.02 ether, 0.03 ether, 0.05 ether);

        require(counter.activeVersion() == 2);
        require(counter.counter() == 3);
        require(counter.volumeOf(address(this)) == 3);

        (uint256 tierOneLimit, uint256 tierTwoLimit, uint256 tierOnePrice, uint256 tierTwoPrice, uint256 tierThreePrice) = counter.currentTierConfig();
        require(tierOneLimit == 5);
        require(tierTwoLimit == 8);
        require(tierOnePrice == 0.02 ether);
        require(tierTwoPrice == 0.03 ether);
        require(tierThreePrice == 0.05 ether);
    }

    function testBumpChargesTieredFeeAcrossBoundariesAndEmits() external {
        MicaTierCounter counter = new MicaTierCounter();
        vm.deal(address(this), 10 ether);

        uint256 fee = counter.quoteFee(address(this), 12);
        require(fee == 10 * 0.01 ether + 2 * 0.02 ether);

        vm.expectEmit(true, false, false, true, address(counter));
        emit CounterBumped(address(this), 12, 12, fee, 1);
        counter.bump{value: fee}(12);

        require(counter.counter() == 12);
        require(counter.volumeOf(address(this)) == 12);
        require(counter.collectedFees() == fee);
    }

    function testMultipleActorsHaveIndependentVolumes() external {
        MicaTierCounter counter = new MicaTierCounter();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 5 ether);
        vm.deal(bob, 5 ether);

        uint256 aliceFirst = counter.quoteFee(alice, 8);
        require(aliceFirst == 8 * 0.01 ether);
        vm.prank(alice);
        counter.bump{value: aliceFirst}(8);

        uint256 bobFirst = counter.quoteFee(bob, 8);
        require(bobFirst == 8 * 0.01 ether);
        vm.prank(bob);
        counter.bump{value: bobFirst}(8);

        uint256 aliceSecond = counter.quoteFee(alice, 5);
        require(aliceSecond == 2 * 0.01 ether + 3 * 0.02 ether);
        vm.prank(alice);
        counter.bump{value: aliceSecond}(5);

        require(counter.volumeOf(alice) == 13);
        require(counter.volumeOf(bob) == 8);
        require(counter.counter() == 21);
    }

    function testIncorrectFeeRevertsWithExactErrorData() external {
        MicaTierCounter counter = new MicaTierCounter();
        vm.deal(address(this), 2 ether);

        uint256 required = counter.quoteFee(address(this), 4);
        try counter.bump{value: required - 1}(4) {
            revert("expected IncorrectFee");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectFee.selector, required, required - 1))
            );
        }

        require(counter.counter() == 0);
        require(counter.volumeOf(address(this)) == 0);
    }

    function testZeroAmountAndInvalidTierConfigRevert() external {
        MicaTierCounter counter = new MicaTierCounter();

        try counter.bump{value: 0}(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }

        try counter.installVersion(2, 0, 5, 1, 2, 3) {
            revert("expected InvalidTierConfig");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.InvalidTierConfig.selector)));
        }

        try counter.installVersion(2, 7, 7, 1, 2, 3) {
            revert("expected InvalidTierConfig");
        } catch (bytes memory reason3) {
            require(keccak256(reason3) == keccak256(abi.encodeWithSelector(IContract.InvalidTierConfig.selector)));
        }
    }

    function testWithdrawFeesByAdminEmitsAndTransfers() external {
        MicaTierCounter counter = new MicaTierCounter();
        vm.deal(address(this), 5 ether);
        address payable treasurySink = payable(address(0xCAFE));

        uint256 fee = counter.quoteFee(address(this), 6);
        counter.bump{value: fee}(6);
        require(counter.collectedFees() == fee);

        vm.expectEmit(true, false, false, true, address(counter));
        emit FeesWithdrawn(treasurySink, fee);
        counter.withdrawFees(treasurySink, fee);

        require(treasurySink.balance == fee);
        require(counter.collectedFees() == 0);
    }

    function testInvalidVersionAndInsufficientBalanceRevert() external {
        MicaTierCounter counter = new MicaTierCounter();
        vm.deal(address(this), 5 ether);

        try counter.installVersion(1, 11, 30, 1, 2, 3) {
            revert("expected InvalidVersion");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidVersion.selector)));
        }

        uint256 fee = counter.quoteFee(address(this), 2);
        counter.bump{value: fee}(2);

        try counter.withdrawFees(payable(address(0xBEEF)), fee + 1) {
            revert("expected InsufficientBalance");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
    }
}
