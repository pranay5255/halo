// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BirchPendingTokenSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract SaleTestToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BirchSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Requested(address indexed buyer, uint256 amount, uint256 quote);
    event Cancelled(address indexed buyer, uint256 amount);
    event Executed(address indexed buyer, uint256 amount, uint256 quote);
    receive() external payable {}

    function setup() private returns (SaleTestToken token, BirchPendingTokenSale sale) {
        token = new SaleTestToken();
        sale = new BirchPendingTokenSale(address(token), 100, 3, 2);
        token.mint(address(sale), 100);
    }

    function testRequestAndExecute() external {
        (SaleTestToken token, BirchPendingTokenSale sale) = setup();
        vm.deal(address(this), 100);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Requested(address(this), 4, 6);
        sale.request(4);
        (uint256 amount, uint256 quote) = sale.requestOf(address(this));
        require(amount == 4 && quote == 6);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Executed(address(this), 4, 6);
        sale.execute{value: 6}();
        require(token.balanceOf(address(this)) == 4);
        (uint256 sold, uint256 reserved) = sale.totals();
        require(sold == 4 && reserved == 0);
        (amount, quote) = sale.requestOf(address(this));
        require(amount == 0 && quote == 0);
        require(address(this).balance == 100);
    }

    function testMultipleActorsAndCancellation() external {
        (, BirchPendingTokenSale sale) = setup();
        address other = address(0xBEEF);
        sale.request(40);
        vm.prank(other);
        sale.request(60);
        (uint256 sold, uint256 reserved) = sale.totals();
        require(sold == 0 && reserved == 100);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Cancelled(address(this), 40);
        sale.cancel();
        (sold, reserved) = sale.totals();
        require(sold == 0 && reserved == 60);
        (uint256 amount, uint256 quote) = sale.requestOf(other);
        require(amount == 60 && quote == 90);
        sale.request(40);
    }

    function testConfigAndInitialState() external {
        (SaleTestToken token, BirchPendingTokenSale sale) = setup();
        (address t, address recipient, uint256 cap, uint256 num, uint256 den) = sale.config();
        require(t == address(token) && recipient == address(this));
        require(cap == 100 && num == 3 && den == 2);
        (uint256 sold, uint256 reserved) = sale.totals();
        require(sold == 0 && reserved == 0);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new BirchPendingTokenSale(address(0), 1, 1, 1);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new BirchPendingTokenSale(address(1), 0, 1, 1);
    }

    function testInvalidAndPendingRequests() external {
        (, BirchPendingTokenSale sale) = setup();
        vm.expectRevert(IContract.InvalidAmount.selector);
        sale.request(0);
        sale.request(2);
        vm.expectRevert(IContract.Pending.selector);
        sale.request(2);
    }

    function testCapIncludesReservationsAndSales() external {
        (, BirchPendingTokenSale sale) = setup();
        sale.request(80);
        address other = address(0xBEEF);
        vm.prank(other);
        vm.expectRevert(IContract.CapExceeded.selector);
        sale.request(22);
        vm.deal(address(this), 120);
        sale.execute{value: 120}();
        vm.prank(other);
        vm.expectRevert(IContract.CapExceeded.selector);
        sale.request(22);
        vm.prank(other);
        sale.request(20);
    }

    function testMissingRequestAndWrongPayment() external {
        (, BirchPendingTokenSale sale) = setup();
        vm.expectRevert(IContract.NoRequest.selector);
        sale.cancel();
        vm.expectRevert(IContract.NoRequest.selector);
        sale.execute();
        sale.request(4);
        vm.deal(address(this), 10);
        vm.expectRevert(IContract.WrongPayment.selector);
        sale.execute{value: 5}();
        (uint256 amount, uint256 quote) = sale.requestOf(address(this));
        require(amount == 4 && quote == 6);
    }

    function testTokenTransferFailurePreservesRequest() external {
        (SaleTestToken token, BirchPendingTokenSale sale) = setup();
        sale.request(4);
        token.setFail(true);
        vm.deal(address(this), 6);
        vm.expectRevert(IContract.TransferFailed.selector);
        sale.execute{value: 6}();
        (uint256 amount, uint256 quote) = sale.requestOf(address(this));
        (uint256 sold, uint256 reserved) = sale.totals();
        require(amount == 4 && quote == 6 && sold == 0 && reserved == 4);
    }
}
