// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TopazOperatorTokenSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SaleFunctionalToken {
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

contract TopazSaleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x1234);
    address private constant BUYER = address(0x5678);
    event OperatorSet(address indexed operator);
    event OpenSet(bool status);
    event Purchased(address indexed buyer, uint256 payment, uint256 units);
    event ProceedsWithdrawn(address indexed recipient, uint256 amount);

    function setupSale() private returns (TopazOperatorTokenSale sale, SaleFunctionalToken token) {
        token = new SaleFunctionalToken();
        sale = new TopazOperatorTokenSale(address(token), OPERATOR, 10, 3000);
        token.mint(address(sale), 3000);
    }

    function testInitialTermsAndQuote() external {
        (TopazOperatorTokenSale sale, SaleFunctionalToken token) = setupSale();
        (address asset, address admin, address operator, uint256 price, uint256 cap, bool open) = sale.terms();
        require(asset == address(token) && admin == address(this) && operator == OPERATOR);
        require(price == 10 && cap == 3000 && !open);
        require(sale.quote(0) == 0 && sale.quote(20) == 2000);
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 0 && proceeds == 0);
    }

    function testOperatorChangeAndOpenEvents() external {
        (TopazOperatorTokenSale sale,) = setupSale();
        address next = address(0x9876);
        vm.expectEmit(true, false, false, true, address(sale));
        emit OperatorSet(next);
        sale.setOperator(next);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        sale.setOpen(true);
        vm.expectEmit(false, false, false, true, address(sale));
        emit OpenSet(true);
        vm.prank(next);
        sale.setOpen(true);
        (,,,,, bool open) = sale.terms();
        require(open);
    }

    function testPurchaseEventAndMultipleBuyers() external {
        (TopazOperatorTokenSale sale, SaleFunctionalToken token) = setupSale();
        vm.prank(OPERATOR);
        sale.setOpen(true);
        vm.deal(BUYER, 10);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(BUYER, 10, 1000);
        vm.prank(BUYER);
        sale.buy{value: 10}();
        address second = address(0xABCD);
        vm.deal(second, 20);
        vm.prank(second);
        sale.buy{value: 20}();
        require(token.balanceOf(BUYER) == 1000 && token.balanceOf(second) == 2000);
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 3000 && proceeds == 30 && address(sale).balance == 30);
    }

    function testWithdrawProceedsAndEvent() external {
        (TopazOperatorTokenSale sale,) = setupSale();
        vm.prank(OPERATOR);
        sale.setOpen(true);
        vm.deal(BUYER, 20);
        vm.prank(BUYER);
        sale.buy{value: 20}();
        address payable recipient = payable(address(0xCAFE));
        vm.expectEmit(true, false, false, true, address(sale));
        emit ProceedsWithdrawn(recipient, 7);
        sale.withdraw(recipient, 7);
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 2000 && proceeds == 13);
        require(recipient.balance == 7 && address(sale).balance == 13);
    }

    function testRoleAndAddressReverts() external {
        (TopazOperatorTokenSale sale,) = setupSale();
        vm.prank(BUYER);
        vm.expectRevert(IContract.Unauthorized.selector);
        sale.setOperator(BUYER);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.Unauthorized.selector);
        sale.withdraw(payable(BUYER), 1);
        vm.expectRevert(IContract.InvalidAddress.selector);
        sale.setOperator(address(0));
        vm.expectRevert(IContract.InvalidAddress.selector);
        sale.withdraw(payable(address(0)), 1);
    }

    function testClosedZeroAndCapReverts() external {
        (TopazOperatorTokenSale sale,) = setupSale();
        vm.deal(BUYER, 100);
        vm.prank(BUYER);
        vm.expectRevert(IContract.Closed.selector);
        sale.buy{value: 10}();
        vm.prank(OPERATOR);
        sale.setOpen(true);
        vm.prank(BUYER);
        vm.expectRevert(IContract.ZeroAmount.selector);
        sale.buy();
        vm.prank(BUYER);
        vm.expectRevert(IContract.CapExceeded.selector);
        sale.buy{value: 40}();
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 0 && proceeds == 0);
    }

    function testTransferFailureRollsBack() external {
        (TopazOperatorTokenSale sale, SaleFunctionalToken token) = setupSale();
        vm.prank(OPERATOR);
        sale.setOpen(true);
        token.setFail(true);
        vm.deal(BUYER, 10);
        vm.prank(BUYER);
        vm.expectRevert(IContract.TransferFailed.selector);
        sale.buy{value: 10}();
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 0 && proceeds == 0 && address(sale).balance == 0);
    }

    function testWithdrawAndQuoteBoundaries() external {
        (TopazOperatorTokenSale sale,) = setupSale();
        vm.expectRevert(IContract.ZeroAmount.selector);
        sale.withdraw(payable(BUYER), 0);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        sale.withdraw(payable(BUYER), 1);
        vm.expectRevert(IContract.AmountTooLarge.selector);
        sale.quote(type(uint256).max / 1000 + 1);
    }

    function testConstructorRejectsInvalidInputs() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new TopazOperatorTokenSale(address(0), OPERATOR, 10, 1000);
        vm.expectRevert(IContract.InvalidTerms.selector);
        new TopazOperatorTokenSale(address(0x1111), OPERATOR, 0, 1000);
    }
}
