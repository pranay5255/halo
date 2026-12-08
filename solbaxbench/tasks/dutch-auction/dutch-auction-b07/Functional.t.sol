// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LumenFeedAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price = 1 ether;
    function setPrice(uint256 value) external { price = value; }
}

contract LumenFeedAuctionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Bought(address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event ProceedsWithdrawn(uint256 amount);
    receive() external payable {}

    function setup() private returns (LumenFeedAuction sale, FunctionalToken token, FunctionalFeed feed) {
        token = new FunctionalToken();
        feed = new FunctionalFeed();
        sale = new LumenFeedAuction(address(token), address(feed), 3, 100);
        token.mint(address(sale), 3);
    }

    function testPurchaseRefundAndEvent() external {
        (LumenFeedAuction sale, FunctionalToken token,) = setup();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Bought(address(this), 2, 2 ether, 0.5 ether);
        sale.buy{value: 2.5 ether}(2);
        require(token.balanceOf(address(this)) == 2);
        require(sale.remaining() == 1 && sale.proceeds() == 2 ether);
        require(address(this).balance == 1 ether);
    }

    function testMultipleBuyers() external {
        (LumenFeedAuction sale, FunctionalToken token,) = setup();
        address a = address(0xA11);
        address b = address(0xB22);
        vm.deal(a, 1 ether);
        vm.deal(b, 2 ether);
        vm.prank(a);
        sale.buy{value: 1 ether}(1);
        vm.prank(b);
        sale.buy{value: 2 ether}(2);
        require(token.balanceOf(a) == 1 && token.balanceOf(b) == 2);
        require(sale.remaining() == 0 && sale.proceeds() == 3 ether);
    }

    function testPriceScheduleAndFeed() external {
        (LumenFeedAuction sale,, FunctionalFeed feed) = setup();
        uint256 start = block.timestamp;
        require(sale.unitPrice() == 1 ether);
        vm.warp(start + 50);
        require(sale.unitPrice() == 0.75 ether);
        feed.setPrice(3);
        require(sale.unitPrice() == 3);
        vm.warp(start + 100);
        require(sale.unitPrice() == 2);
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        sale.unitPrice();
    }

    function testWithdrawProceedsAndEvent() external {
        (LumenFeedAuction sale,,) = setup();
        vm.deal(address(this), 1 ether);
        sale.buy{value: 1 ether}(1);
        vm.expectEmit(false, false, false, true, address(sale));
        emit ProceedsWithdrawn(1 ether);
        sale.withdrawProceeds();
        require(sale.proceeds() == 0 && address(this).balance == 1 ether);
        vm.expectRevert(IContract.NothingToWithdraw.selector);
        sale.withdrawProceeds();
    }

    function testQuantityAndPaymentErrors() external {
        (LumenFeedAuction sale,,) = setup();
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.InvalidQuantity.selector);
        sale.buy(0);
        vm.expectRevert(IContract.InvalidQuantity.selector);
        sale.buy(4);
        vm.expectRevert(IContract.InsufficientPayment.selector);
        sale.buy{value: 1 ether}(2);
        require(sale.remaining() == 3 && sale.proceeds() == 0);
    }

    function testClosedAndUnauthorized() external {
        (LumenFeedAuction sale,,) = setup();
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.NotSeller.selector);
        sale.withdrawProceeds();
        vm.warp(block.timestamp + 100);
        vm.expectRevert(IContract.SaleClosed.selector);
        sale.buy(1);
    }

    function testTokenFailureRollsBack() external {
        (LumenFeedAuction sale, FunctionalToken token,) = setup();
        token.setFail(true);
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        sale.buy{value: 1 ether}(1);
        require(sale.remaining() == 3 && sale.proceeds() == 0);
    }

    function testInvalidConfiguration() external {
        FunctionalFeed feed = new FunctionalFeed();
        vm.expectRevert(IContract.InvalidConfig.selector);
        new LumenFeedAuction(address(0), address(feed), 1, 100);
        FunctionalToken token = new FunctionalToken();
        vm.expectRevert(IContract.InvalidConfig.selector);
        new LumenFeedAuction(address(token), address(feed), 0, 100);
    }
}
