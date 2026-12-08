// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzExchangeReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract QuoteFeedMock {
    uint256 private price;
    constructor(uint256 initial) { price = initial; }
    function setPrice(uint256 value) external { price = value; }
    function latestPrice() external view returns (uint256) { return price; }
}

contract RejectingQuoteHolder {
    function deposit(QuartzExchangeReserve reserve) external payable {
        reserve.depositQuote{value: msg.value}();
    }
    function redeem(QuartzExchangeReserve reserve, uint256 units) external {
        reserve.redeemQuote(units);
    }
    receive() external payable { revert(); }
}

contract QuartzExchangeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed account, uint256 ethAmount, uint256 units, uint256 price);
    event Redeemed(address indexed account, uint256 units, uint256 ethAmount, uint256 price);
    receive() external payable {}

    function testDepositAndEvent() external {
        QuoteFeedMock feed = new QuoteFeedMock(2e18);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        vm.deal(address(this), 1 ether);
        vm.expectEmit(true, false, false, true, address(reserve));
        emit Deposited(address(this), 1 ether, 2 ether, 2e18);
        reserve.depositQuote{value: 1 ether}();
        require(reserve.priceFeed() == address(feed));
        require(reserve.creditOf(address(this)) == 2 ether);
        require(reserve.totalCredit() == 2 ether);
    }

    function testRedeemAtChangedPriceAndEvent() external {
        QuoteFeedMock feed = new QuoteFeedMock(2e18);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        vm.deal(address(this), 1 ether);
        reserve.depositQuote{value: 1 ether}();
        feed.setPrice(4e18);
        vm.expectEmit(true, false, false, true, address(reserve));
        emit Redeemed(address(this), 1 ether, 0.25 ether, 4e18);
        reserve.redeemQuote(1 ether);
        require(address(this).balance == 0.25 ether);
        require(reserve.creditOf(address(this)) == 1 ether);
        require(reserve.totalCredit() == 1 ether);
        require(address(reserve).balance == 0.75 ether);
    }

    function testMultipleActorsAndRounding() external {
        QuoteFeedMock feed = new QuoteFeedMock(15e17);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        address other = address(0xBEEF);
        vm.deal(address(this), 3);
        vm.deal(other, 2);
        reserve.depositQuote{value: 3}();
        vm.prank(other);
        reserve.depositQuote{value: 2}();
        require(reserve.creditOf(address(this)) == 4);
        require(reserve.creditOf(other) == 3);
        require(reserve.totalCredit() == 7);
        vm.prank(other);
        reserve.redeemQuote(2);
        require(other.balance == 1);
        require(reserve.creditOf(other) == 1);
        require(reserve.totalCredit() == 5);
    }

    function testInvalidConstructorAndZeroAmounts() external {
        vm.expectRevert(IContract.InvalidFeed.selector);
        new QuartzExchangeReserve(address(0));
        QuoteFeedMock feed = new QuoteFeedMock(1e18);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        vm.expectRevert(IContract.ZeroAmount.selector);
        reserve.depositQuote();
        vm.expectRevert(IContract.ZeroAmount.selector);
        reserve.redeemQuote(0);
    }

    function testInvalidPriceAndZeroDepositOutput() external {
        QuoteFeedMock feed = new QuoteFeedMock(0);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        vm.deal(address(this), 2);
        vm.expectRevert(IContract.InvalidPrice.selector);
        reserve.depositQuote{value: 1}();
        feed.setPrice(1);
        vm.expectRevert(IContract.ZeroOutput.selector);
        reserve.depositQuote{value: 1}();
        require(reserve.totalCredit() == 0);
    }

    function testRedeemErrors() external {
        QuoteFeedMock feed = new QuoteFeedMock(1e18);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        vm.deal(address(this), 1 ether);
        reserve.depositQuote{value: 1 ether}();
        vm.expectRevert(IContract.InsufficientCredit.selector);
        reserve.redeemQuote(2 ether);
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        reserve.redeemQuote(1);
        feed.setPrice(2e18);
        vm.expectRevert(IContract.ZeroOutput.selector);
        reserve.redeemQuote(1);
        feed.setPrice(5e17);
        vm.expectRevert(IContract.InsufficientLiquidity.selector);
        reserve.redeemQuote(1 ether);
        require(reserve.creditOf(address(this)) == 1 ether);
        require(reserve.totalCredit() == 1 ether);
    }

    function testPaymentRevertRestoresCredit() external {
        QuoteFeedMock feed = new QuoteFeedMock(1e18);
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        RejectingQuoteHolder holder = new RejectingQuoteHolder();
        vm.deal(address(this), 1 ether);
        holder.deposit{value: 1 ether}(reserve);
        vm.expectRevert(IContract.TransferFailed.selector);
        holder.redeem(reserve, 1 ether);
        require(reserve.creditOf(address(holder)) == 1 ether);
        require(reserve.totalCredit() == 1 ether);
        require(address(reserve).balance == 1 ether);
    }
}
