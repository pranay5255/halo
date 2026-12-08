// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CedarOperatorAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract CedarOperatorAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x1234);
    address private constant BENEFICIARY = address(0x5678);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event OperatorSet(address indexed operator);
    event BidPlaced(address indexed bidder, uint256 amount);
    event Settled(address indexed winner, uint256 amount);
    event RefundWithdrawn(address indexed bidder, uint256 amount);

    function deployAuction() private returns (CedarOperatorAuction) {
        return new CedarOperatorAuction(OPERATOR, payable(BENEFICIARY));
    }

    function testInitialConfiguration() external {
        CedarOperatorAuction a = deployAuction();
        require(a.admin() == address(this));
        require(a.operator() == OPERATOR);
        require(a.beneficiary() == BENEFICIARY);
        require(a.highestBidder() == address(0));
        require(a.highestBid() == 0 && !a.closed());
        require(a.refundOf(ALICE) == 0);
    }

    function testBidAndSettlementEmitAndPay() external {
        CedarOperatorAuction a = deployAuction();
        vm.deal(ALICE, 3 ether);
        vm.expectEmit(true, false, false, true, address(a));
        emit BidPlaced(ALICE, 2 ether);
        vm.prank(ALICE);
        a.bid{value: 2 ether}();
        require(a.highestBidder() == ALICE && a.highestBid() == 2 ether);
        uint256 beforeBalance = BENEFICIARY.balance;
        vm.expectEmit(true, false, false, true, address(a));
        emit Settled(ALICE, 2 ether);
        vm.prank(OPERATOR);
        a.settle();
        require(a.closed());
        require(BENEFICIARY.balance == beforeBalance + 2 ether);
        require(address(a).balance == 0);
    }

    function testMultipleBiddersAndRefundAfterSettlement() external {
        CedarOperatorAuction a = deployAuction();
        vm.deal(ALICE, 1 ether);
        vm.deal(BOB, 2 ether);
        vm.prank(ALICE);
        a.bid{value: 1 ether}();
        vm.prank(BOB);
        a.bid{value: 2 ether}();
        require(a.refundOf(ALICE) == 1 ether);
        require(a.highestBidder() == BOB);
        vm.prank(OPERATOR);
        a.settle();
        vm.expectEmit(true, false, false, true, address(a));
        emit RefundWithdrawn(ALICE, 1 ether);
        vm.prank(ALICE);
        a.withdrawRefund();
        require(ALICE.balance == 1 ether && a.refundOf(ALICE) == 0);
        require(address(a).balance == 0);
    }

    function testSelfOutbidAccumulatesRefunds() external {
        CedarOperatorAuction a = deployAuction();
        vm.deal(ALICE, 6 ether);
        vm.prank(ALICE);
        a.bid{value: 1 ether}();
        vm.prank(ALICE);
        a.bid{value: 2 ether}();
        vm.prank(ALICE);
        a.bid{value: 3 ether}();
        require(a.refundOf(ALICE) == 3 ether);
        vm.prank(ALICE);
        a.withdrawRefund();
        require(ALICE.balance == 3 ether && a.refundOf(ALICE) == 0);
        require(address(a).balance == 3 ether);
    }

    function testAdminChangesOperator() external {
        CedarOperatorAuction a = deployAuction();
        vm.expectEmit(true, false, false, true, address(a));
        emit OperatorSet(BOB);
        a.setOperator(BOB);
        require(a.operator() == BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OPERATOR);
        a.settle();
        vm.expectRevert(IContract.NoBid.selector);
        vm.prank(BOB);
        a.settle();
    }

    function testRoleAndAddressReverts() external {
        CedarOperatorAuction a = deployAuction();
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OPERATOR);
        a.setOperator(BOB);
        vm.expectRevert(IContract.ZeroAddress.selector);
        a.setOperator(address(0));
        vm.expectRevert(IContract.Unauthorized.selector);
        a.settle();
        vm.expectRevert(IContract.ZeroAddress.selector);
        new CedarOperatorAuction(address(0), payable(BENEFICIARY));
        vm.expectRevert(IContract.ZeroAddress.selector);
        new CedarOperatorAuction(OPERATOR, payable(address(0)));
    }

    function testBidBoundariesAndClosed() external {
        CedarOperatorAuction a = deployAuction();
        vm.expectRevert(IContract.BidTooLow.selector);
        a.bid();
        vm.deal(ALICE, 2 ether);
        vm.prank(ALICE);
        a.bid{value: 1 ether}();
        vm.deal(BOB, 1 ether);
        vm.expectRevert(IContract.BidTooLow.selector);
        vm.prank(BOB);
        a.bid{value: 1 ether}();
        vm.prank(OPERATOR);
        a.settle();
        vm.expectRevert(IContract.Closed.selector);
        vm.prank(ALICE);
        a.bid{value: 1 ether}();
        vm.expectRevert(IContract.Closed.selector);
        vm.prank(OPERATOR);
        a.settle();
    }

    function testNoRefundReverts() external {
        CedarOperatorAuction a = deployAuction();
        vm.expectRevert(IContract.NoRefund.selector);
        vm.prank(ALICE);
        a.withdrawRefund();
    }
}
