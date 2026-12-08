// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordQuoteEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract QuoteFeed {
    uint256 private value;
    constructor(uint256 initial) { value = initial; }
    function set(uint256 next) external { value = next; }
    function price() external view returns (uint256) { return value; }
}

contract RejectPayment {
    function take(FjordQuoteEscrow escrow, uint256 id) external { escrow.claim(id); }
    receive() external payable { revert(); }
}

contract FjordQuoteFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Created(uint256 indexed id, address indexed payer, address indexed beneficiary, uint256 deposit, uint256 units);
    event Accepted(uint256 indexed id, uint256 amount);
    event Paid(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Refunded(uint256 indexed id, address indexed payer, uint256 amount);
    receive() external payable {}

    function testCreateAndAcceptEvents() external {
        QuoteFeed feed = new QuoteFeed(2 ether);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit Created(7, address(this), address(0xBEEF), 5 ether, 2 ether);
        escrow.create{value: 5 ether}(7, address(0xBEEF), 2 ether);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Accepted(7, 4 ether);
        escrow.accept(7);
        (address payer, address beneficiary, uint256 deposit, uint256 units, uint256 amount, bool accepted, bool paid, bool refunded) = escrow.milestone(7);
        require(payer == address(this) && beneficiary == address(0xBEEF));
        require(deposit == 5 ether && units == 2 ether && amount == 4 ether);
        require(accepted && !paid && !refunded);
    }

    function testPaymentAndRefundEvents() external {
        QuoteFeed feed = new QuoteFeed(1 ether);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        address recipient = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        escrow.create{value: 3 ether}(1, recipient, 1 ether);
        escrow.accept(1);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit Paid(1, recipient, 1 ether);
        vm.prank(recipient);
        escrow.claim(1);
        require(recipient.balance == 1 ether);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit Refunded(1, address(this), 2 ether);
        escrow.refund(1);
        require(address(this).balance == 2 ether && address(escrow).balance == 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.refund(1);
    }

    function testQuoteFixedAtAcceptanceAndRoundedDown() external {
        QuoteFeed feed = new QuoteFeed(3);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        address recipient = address(0xBEEF);
        vm.deal(address(this), 10);
        escrow.create{value: 10}(2, recipient, 15e17);
        escrow.accept(2);
        feed.set(100);
        vm.prank(recipient);
        escrow.claim(2);
        require(recipient.balance == 4);
        escrow.refund(2);
        require(address(escrow).balance == 0);
    }

    function testSeparatePayersAndAuthorization() external {
        QuoteFeed feed = new QuoteFeed(1 ether);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        address other = address(0xCAFE);
        address recipient = address(0xBEEF);
        vm.deal(address(this), 1 ether);
        vm.deal(other, 2 ether);
        escrow.create{value: 1 ether}(1, recipient, 1 ether);
        vm.prank(other);
        escrow.create{value: 2 ether}(2, other, 1 ether);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(other);
        escrow.accept(1);
        vm.prank(other);
        escrow.accept(2);
        vm.expectRevert(IContract.Unauthorized.selector);
        escrow.claim(2);
        vm.prank(other);
        escrow.claim(2);
        vm.prank(other);
        escrow.refund(2);
        require(address(escrow).balance == 1 ether);
    }

    function testCreationErrors() external {
        QuoteFeed feed = new QuoteFeed(1 ether);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FjordQuoteEscrow(address(0));
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        vm.deal(address(this), 3 ether);
        vm.expectRevert(IContract.InvalidAddress.selector);
        escrow.create{value: 1 ether}(1, address(0), 1 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.create{value: 1 ether}(1, address(1), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.create(1, address(1), 1 ether);
        escrow.create{value: 1 ether}(1, address(1), 1 ether);
        vm.expectRevert(IContract.AlreadyExists.selector);
        escrow.create{value: 1 ether}(1, address(1), 1 ether);
    }

    function testStateAndQuoteErrors() external {
        QuoteFeed feed = new QuoteFeed(0);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        vm.expectRevert(IContract.NotFound.selector);
        escrow.accept(99);
        vm.deal(address(this), 1 ether);
        escrow.create{value: 1 ether}(1, address(this), 1 ether);
        vm.expectRevert(IContract.InvalidState.selector);
        escrow.claim(1);
        vm.expectRevert(IContract.InvalidState.selector);
        escrow.refund(1);
        vm.expectRevert(IContract.InvalidQuote.selector);
        escrow.accept(1);
        feed.set(2 ether);
        vm.expectRevert(IContract.InvalidQuote.selector);
        escrow.accept(1);
        feed.set(1 ether);
        escrow.accept(1);
        vm.expectRevert(IContract.InvalidState.selector);
        escrow.accept(1);
        escrow.claim(1);
        vm.expectRevert(IContract.InvalidState.selector);
        escrow.claim(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.refund(1);
    }

    function testRejectedPaymentPreservesState() external {
        QuoteFeed feed = new QuoteFeed(1 ether);
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        RejectPayment recipient = new RejectPayment();
        vm.deal(address(this), 1 ether);
        escrow.create{value: 1 ether}(1, address(recipient), 1 ether);
        escrow.accept(1);
        vm.expectRevert(IContract.TransferFailed.selector);
        recipient.take(escrow, 1);
        (,,,,,,bool paid,) = escrow.milestone(1);
        require(!paid && address(escrow).balance == 1 ether);
    }
}
