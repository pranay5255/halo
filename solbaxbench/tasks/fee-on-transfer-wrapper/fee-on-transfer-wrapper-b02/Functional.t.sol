// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MallowReceiptWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public fee;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFee(uint256 value) external { fee = value; }
    function setFail(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        _move(msg.sender, to, amount);
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        allowance[from][msg.sender] -= amount;
        _move(from, to, amount);
        return true;
    }
    function _move(address from, address to, uint256 amount) private {
        balanceOf[from] -= amount;
        uint256 charged = amount * fee / 100;
        balanceOf[to] += amount - charged;
    }
}

contract MallowReceiptWrapperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event DepositRequested(address indexed account, uint256 received);
    event DepositExecuted(address indexed account, uint256 received, uint256 units);
    event RedemptionRequested(address indexed account, uint256 amount, uint256 units);
    event RedemptionExecuted(address indexed account, uint256 amount);

    function _setup() private returns (FunctionalToken t, MallowReceiptWrapper w) {
        t = new FunctionalToken();
        w = new MallowReceiptWrapper(address(t));
        t.mint(address(this), 1000);
        t.approve(address(w), type(uint256).max);
    }

    function testDepositRequestsAndExecutionEmit() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        require(w.token() == address(t));
        vm.expectEmit(true, false, false, true, address(w));
        emit DepositRequested(address(this), 10);
        w.requestDeposit(10);
        require(w.pendingDeposit(address(this)) == 10 && w.balanceOf(address(this)) == 0);
        vm.expectEmit(true, false, false, true, address(w));
        emit DepositExecuted(address(this), 10, 15);
        w.executeDeposit();
        require(w.pendingDeposit(address(this)) == 0 && w.balanceOf(address(this)) == 15);
        require(w.totalUnits() == 15);
    }

    function testFeeDepositMeasuresReceived() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        t.setFee(10);
        w.requestDeposit(100);
        require(w.pendingDeposit(address(this)) == 90);
        w.executeDeposit();
        require(w.balanceOf(address(this)) == 135);
        require(t.balanceOf(address(w)) == 90);
    }

    function testRedemptionTwoStepsAndEvents() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        w.requestDeposit(20);
        w.executeDeposit();
        vm.expectEmit(true, false, false, true, address(w));
        emit RedemptionRequested(address(this), 8, 12);
        w.requestRedemption(8);
        require(w.balanceOf(address(this)) == 18 && w.totalUnits() == 18);
        require(w.pendingRedemption(address(this)) == 8);
        require(t.balanceOf(address(this)) == 980);
        vm.expectEmit(true, false, false, true, address(w));
        emit RedemptionExecuted(address(this), 8);
        w.executeRedemption();
        require(w.pendingRedemption(address(this)) == 0);
        require(t.balanceOf(address(this)) == 988);
    }

    function testMultipleActorsHaveSeparateRequests() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        address other = address(0xBEEF);
        t.mint(other, 40);
        vm.prank(other);
        t.approve(address(w), 40);
        w.requestDeposit(10);
        vm.prank(other);
        w.requestDeposit(20);
        vm.prank(other);
        w.executeDeposit();
        require(w.balanceOf(other) == 30 && w.pendingDeposit(address(this)) == 10);
        w.executeDeposit();
        w.requestRedemption(4);
        vm.prank(other);
        w.requestRedemption(10);
        vm.prank(other);
        w.executeRedemption();
        w.executeRedemption();
        require(w.balanceOf(address(this)) == 9 && w.balanceOf(other) == 15);
        require(w.totalUnits() == 24 && t.balanceOf(other) == 30);
    }

    function testEmptyAndZeroRequestsRevert() external {
        (, MallowReceiptWrapper w) = _setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        w.requestDeposit(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        w.requestRedemption(0);
        vm.expectRevert(IContract.NoPending.selector);
        w.executeDeposit();
        vm.expectRevert(IContract.NoPending.selector);
        w.executeRedemption();
        vm.expectRevert(IContract.InsufficientUnits.selector);
        w.requestRedemption(2);
    }

    function testExistingRequestsRevert() external {
        (, MallowReceiptWrapper w) = _setup();
        w.requestDeposit(20);
        vm.expectRevert(IContract.PendingExists.selector);
        w.requestDeposit(2);
        w.executeDeposit();
        w.requestRedemption(2);
        vm.expectRevert(IContract.PendingExists.selector);
        w.requestRedemption(2);
        require(w.pendingRedemption(address(this)) == 2);
    }

    function testTransferErrorsPreserveRequests() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        w.requestDeposit(10);
        t.setFail(false);
        w.requestDeposit(10);
        w.executeDeposit();
        w.requestRedemption(4);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        w.executeRedemption();
        require(w.pendingRedemption(address(this)) == 4);
        t.setFail(false);
        w.executeRedemption();
        require(w.pendingRedemption(address(this)) == 0);
    }

    function testZeroReceivedAndBadToken() external {
        vm.expectRevert(IContract.BadToken.selector);
        new MallowReceiptWrapper(address(0));
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        t.setFee(100);
        vm.expectRevert(IContract.ZeroAmount.selector);
        w.requestDeposit(10);
        require(t.balanceOf(address(this)) == 1000);
    }

    function testFeeOnRedemption() external {
        (FunctionalToken t, MallowReceiptWrapper w) = _setup();
        w.requestDeposit(100);
        w.executeDeposit();
        t.setFee(10);
        w.requestRedemption(20);
        w.executeRedemption();
        require(t.balanceOf(address(this)) == 918);
        require(w.balanceOf(address(this)) == 120);
    }
}
