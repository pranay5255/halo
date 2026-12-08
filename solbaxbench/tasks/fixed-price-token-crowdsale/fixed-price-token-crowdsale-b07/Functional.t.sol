// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SeabrightFeedSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SaleTestToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SaleTestFeed {
    uint256 public price;
    constructor(uint256 value) { price = value; }
    function setPrice(uint256 value) external { price = value; }
}

contract SeabrightFeedSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Purchased(address indexed buyer, uint256 payment, uint256 amount);
    event FeedUpdated(address indexed feed);
    event Withdrawn(address indexed recipient, uint256 amount);

    function makeSale() private returns (SeabrightFeedSale sale, SaleTestToken coin, SaleTestFeed oracle) {
        coin = new SaleTestToken();
        oracle = new SaleTestFeed(2000 ether);
        sale = new SeabrightFeedSale(address(coin), address(oracle), 10000 ether, 2 ether);
        coin.mint(address(sale), 10000 ether);
    }

    function testConfiguration() external {
        (SeabrightFeedSale sale, SaleTestToken coin, SaleTestFeed oracle) = makeSale();
        require(sale.admin() == address(this));
        require(sale.token() == address(coin) && sale.feed() == address(oracle));
        require(sale.cap() == 10000 ether && sale.tokenPrice() == 2 ether && sale.sold() == 0);
    }

    function testPurchaseAndEvent() external {
        (SeabrightFeedSale sale, SaleTestToken coin,) = makeSale();
        address buyer = address(0xB01);
        vm.deal(buyer, 1 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(buyer, 1 ether, 1000 ether);
        vm.prank(buyer);
        sale.buy{value: 1 ether}();
        require(coin.balanceOf(buyer) == 1000 ether && sale.sold() == 1000 ether);
        require(address(sale).balance == 1 ether);
    }

    function testMultipleBuyersAndFeedUpdate() external {
        (SeabrightFeedSale sale, SaleTestToken coin,) = makeSale();
        address first = address(0xB01);
        address second = address(0xB02);
        vm.deal(first, 1 ether);
        vm.deal(second, 1 ether);
        vm.prank(first);
        sale.buy{value: 1 ether}();
        SaleTestFeed next = new SaleTestFeed(1000 ether);
        vm.expectEmit(true, false, false, true, address(sale));
        emit FeedUpdated(address(next));
        sale.setFeed(address(next));
        vm.prank(second);
        sale.buy{value: 1 ether}();
        require(sale.feed() == address(next));
        require(coin.balanceOf(first) == 1000 ether && coin.balanceOf(second) == 500 ether);
        require(sale.sold() == 1500 ether);
    }

    function testCapBoundary() external {
        (SeabrightFeedSale sale, SaleTestToken coin,) = makeSale();
        vm.deal(address(this), 11 ether);
        sale.buy{value: 10 ether}();
        require(sale.sold() == sale.cap() && coin.balanceOf(address(this)) == 10000 ether);
        vm.expectRevert(IContract.CapExceeded.selector);
        sale.buy{value: 1 ether}();
    }

    function testInvalidAmounts() external {
        (SeabrightFeedSale sale,, SaleTestFeed oracle) = makeSale();
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.buy();
        vm.deal(address(this), 1 ether);
        oracle.setPrice(0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.buy{value: 1 wei}();
        oracle.setPrice(1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.buy{value: 1 wei}();
        require(sale.sold() == 0);
    }

    function testTokenTransferFailureRollsBack() external {
        (SeabrightFeedSale sale, SaleTestToken coin,) = makeSale();
        coin.setFail(true);
        vm.deal(address(this), 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        sale.buy{value: 1 ether}();
        require(sale.sold() == 0 && address(sale).balance == 0);
    }

    function testWithdrawalAndEvent() external {
        (SeabrightFeedSale sale,,) = makeSale();
        vm.deal(address(this), 1 ether);
        sale.buy{value: 1 ether}();
        address payable recipient = payable(address(0xCAFE));
        vm.expectEmit(true, false, false, true, address(sale));
        emit Withdrawn(recipient, 0.4 ether);
        sale.withdraw(recipient, 0.4 ether);
        require(recipient.balance == 0.4 ether && address(sale).balance == 0.6 ether);
    }

    function testInvalidConfigurationAndWithdrawal() external {
        (SeabrightFeedSale sale,,) = makeSale();
        vm.expectRevert(IContract.InvalidConfig.selector);
        sale.setFeed(address(0));
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SeabrightFeedSale(address(0), address(1), 1, 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.withdraw(payable(address(0)), 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.withdraw(payable(address(0xCAFE)), 0);
        vm.expectRevert(IContract.TransferFailed.selector);
        sale.withdraw(payable(address(0xCAFE)), 1);
    }
}
