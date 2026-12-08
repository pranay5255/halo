// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {VioletOperatorAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VioletAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant BUYER = address(0xBEEF);
    event Launched(uint256 timestamp);
    event Purchased(address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Collected(uint256 amount);
    receive() external payable {}

    function deploySale() private returns (VioletOperatorAuction) {
        return new VioletOperatorAuction(OP, 100, 20, 10, 5);
    }
    function launchSale(VioletOperatorAuction sale) private {
        vm.prank(OP);
        sale.launch();
    }
    function testLaunchAndPriceSchedule() external {
        vm.warp(1000);
        VioletOperatorAuction sale = deploySale();
        require(sale.admin() == address(this) && sale.operator() == OP);
        require(sale.remaining() == 5 && sale.launchedAt() == 0);
        vm.expectEmit(false, false, false, true, address(sale));
        emit Launched(1000);
        vm.prank(OP);
        sale.launch();
        require(sale.launchedAt() == 1000 && sale.price() == 100);
        vm.warp(1005);
        require(sale.price() == 60);
        vm.warp(1020);
        require(sale.price() == 20);
    }
    function testBuyRefundAndCollection() external {
        VioletOperatorAuction sale = deploySale();
        launchSale(sale);
        vm.deal(BUYER, 250);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(BUYER, 2, 200, 50);
        vm.prank(BUYER);
        sale.buy{value: 250}(2);
        require(sale.unitsOf(BUYER) == 2 && sale.remaining() == 3);
        require(sale.proceeds() == 200 && sale.refundOf(BUYER) == 50);
        vm.expectEmit(true, false, false, true, address(sale));
        emit RefundClaimed(BUYER, 50);
        vm.prank(BUYER);
        sale.claimRefund();
        require(BUYER.balance == 50 && sale.refundOf(BUYER) == 0);
        vm.expectEmit(false, false, false, true, address(sale));
        emit Collected(120);
        sale.collect(120);
        require(sale.proceeds() == 80 && address(sale).balance == 80);
    }
    function testMultipleBuyersAndInventory() external {
        VioletOperatorAuction sale = deploySale();
        launchSale(sale);
        address other = address(0xCAFE);
        vm.deal(BUYER, 300);
        vm.deal(other, 300);
        vm.prank(BUYER);
        sale.buy{value: 200}(2);
        vm.prank(other);
        sale.buy{value: 300}(3);
        require(sale.unitsOf(BUYER) == 2 && sale.unitsOf(other) == 3);
        require(sale.remaining() == 0 && sale.proceeds() == 500);
        vm.expectRevert(IContract.InsufficientInventory.selector);
        vm.prank(BUYER);
        sale.buy{value: 100}(1);
    }
    function testRolesAndRepeatedLaunch() external {
        VioletOperatorAuction sale = deploySale();
        vm.expectRevert(IContract.Unauthorized.selector);
        sale.launch();
        launchSale(sale);
        vm.expectRevert(IContract.AlreadyLaunched.selector);
        vm.prank(OP);
        sale.launch();
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        sale.collect(1);
    }
    function testBeforeLaunchAndInvalidPurchases() external {
        VioletOperatorAuction sale = deploySale();
        vm.expectRevert(IContract.NotLaunched.selector);
        sale.price();
        vm.expectRevert(IContract.NotLaunched.selector);
        sale.buy(0);
        launchSale(sale);
        vm.expectRevert(IContract.InvalidQuantity.selector);
        sale.buy(0);
        vm.expectRevert(IContract.InsufficientInventory.selector);
        sale.buy(6);
        vm.expectRevert(IContract.InsufficientPayment.selector);
        sale.buy(1);
        require(sale.remaining() == 5 && sale.proceeds() == 0);
    }
    function testEmptyClaimsAndInvalidCollection() external {
        VioletOperatorAuction sale = deploySale();
        vm.expectRevert(IContract.NothingToClaim.selector);
        sale.claimRefund();
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.collect(0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.collect(1);
    }
    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new VioletOperatorAuction(address(0), 100, 20, 10, 5);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new VioletOperatorAuction(OP, 19, 20, 10, 5);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new VioletOperatorAuction(OP, 100, 20, 0, 5);
    }
    function testRefundCreditsAccumulate() external {
        VioletOperatorAuction sale = deploySale();
        launchSale(sale);
        vm.deal(BUYER, 250);
        vm.prank(BUYER);
        sale.buy{value: 110}(1);
        vm.prank(BUYER);
        sale.buy{value: 120}(1);
        require(sale.refundOf(BUYER) == 30 && sale.proceeds() == 200);
        vm.prank(BUYER);
        sale.claimRefund();
        require(BUYER.balance == 50 && address(sale).balance == 200);
    }
}
