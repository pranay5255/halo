// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GraniteDelayTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GraniteDelayTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Funded(address indexed sender, uint256 amount);
    event Requested(uint256 indexed id, address indexed recipient, uint256 amount, uint256 readyAt);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function testFundingFromMultipleActors() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        address other = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(other, 3 ether);
        vm.expectEmit(true, false, false, true, address(treasury));
        emit Funded(address(this), 2 ether);
        treasury.fund{value: 2 ether}();
        vm.prank(other);
        treasury.fund{value: 3 ether}();
        require(treasury.admin() == address(this));
        require(treasury.available() == 5 ether);
    }

    function testRequestRecordsReservationAndEvent() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        vm.deal(address(this), 3 ether);
        treasury.fund{value: 3 ether}();
        address recipient = address(0xCAFE);
        uint256 ready = block.timestamp + 1 days;
        vm.expectEmit(true, true, false, true, address(treasury));
        emit Requested(1, recipient, 2 ether, ready);
        require(treasury.request(recipient, 2 ether) == 1);
        require(treasury.available() == 1 ether && treasury.requestCount() == 1);
        (address r, uint256 amount, uint256 at, bool done) = treasury.requestInfo(1);
        require(r == recipient && amount == 2 ether && at == ready && !done);
        (r, amount, at, done) = treasury.requestInfo(2);
        require(r == address(0) && amount == 0 && at == 0 && !done);
    }

    function testExecuteAndWithdrawByRecipient() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        address recipient = address(0xCAFE);
        address executor = address(0xBEEF);
        vm.deal(address(this), 2 ether);
        vm.deal(recipient, 0);
        treasury.fund{value: 2 ether}();
        uint256 id = treasury.request(recipient, 2 ether);
        vm.warp(block.timestamp + 1 days);
        vm.expectEmit(true, true, false, true, address(treasury));
        emit Executed(id, recipient, 2 ether);
        vm.prank(executor);
        treasury.execute(id);
        require(treasury.creditOf(recipient) == 2 ether);
        (,,, bool done) = treasury.requestInfo(id);
        require(done);
        vm.expectEmit(true, false, false, true, address(treasury));
        emit Withdrawn(recipient, 1 ether);
        vm.prank(recipient);
        treasury.withdraw(1 ether);
        require(recipient.balance == 1 ether);
        require(treasury.creditOf(recipient) == 1 ether);
    }

    function testIndependentRequests() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        vm.deal(address(this), 3 ether);
        treasury.fund{value: 3 ether}();
        address first = address(0xA11CE);
        address second = address(0xB0B);
        require(treasury.request(first, 1 ether) == 1);
        require(treasury.request(second, 2 ether) == 2);
        vm.warp(block.timestamp + 1 days);
        treasury.execute(2);
        treasury.execute(1);
        require(treasury.creditOf(first) == 1 ether);
        require(treasury.creditOf(second) == 2 ether);
        require(treasury.available() == 0);
    }

    function testRequestValidation() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.Unauthorized.selector);
        treasury.request(address(0), 0);
        vm.expectRevert(IContract.InvalidRecipient.selector);
        treasury.request(address(0), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        treasury.request(address(0xCAFE), 0);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        treasury.request(address(0xCAFE), 1);
    }

    function testExecutionValidation() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        vm.expectRevert(IContract.UnknownRequest.selector);
        treasury.execute(0);
        vm.expectRevert(IContract.UnknownRequest.selector);
        treasury.execute(1);
        vm.deal(address(this), 1 ether);
        treasury.fund{value: 1 ether}();
        treasury.request(address(0xCAFE), 1 ether);
        vm.expectRevert(IContract.NotReady.selector);
        treasury.execute(1);
        vm.warp(block.timestamp + 1 days);
        treasury.execute(1);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        treasury.execute(1);
    }

    function testFundingAndWithdrawalValidation() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        vm.expectRevert(IContract.ZeroAmount.selector);
        treasury.fund();
        vm.expectRevert(IContract.ZeroAmount.selector);
        treasury.withdraw(0);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        treasury.withdraw(1);
    }

    function testExecuteBatchSettlesEveryOperation() external {
        GraniteDelayTreasury treasury = new GraniteDelayTreasury();
        address first = address(0xCAFE);
        address second = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        treasury.fund{value: 3 ether}();
        uint256 idA = treasury.request(first, 1 ether);
        uint256 idB = treasury.request(second, 2 ether);
        uint256[] memory ids = new uint256[](2);
        ids[0] = idA;
        ids[1] = idB;
        vm.warp(block.timestamp + 1 days);
        vm.expectEmit(true, false, false, true, address(treasury));
        emit Executed(idA, first, 1 ether);
        treasury.executeBatch(ids);
        (,,, bool doneA) = treasury.requestInfo(idA);
        (,,, bool doneB) = treasury.requestInfo(idB);
        require(doneA && doneB, "every batch entry must be executed");
        require(treasury.available() == 0, "reservations must be unchanged by execution");
        require(treasury.requestCount() == 2);
    }
}
