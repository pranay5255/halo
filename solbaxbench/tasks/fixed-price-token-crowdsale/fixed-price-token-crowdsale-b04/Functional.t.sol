// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinecrestTokenSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SaleTestToken {
    mapping(address => uint256) public balanceOf;
    bool public returnsFalse;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setReturnsFalse(bool value) external { returnsFalse = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (returnsFalse) return false;
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PinecrestFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed account);
    event SaleStateSet(bool open);
    event Purchased(address indexed buyer, uint256 amount, uint256 paid);
    event Withdrawn(address indexed to, uint256 amount);

    function testInitialConfiguration() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 3, 100, address(0x1234));
        require(s.admin() == address(this) && s.operator() == address(0x1234));
        require(s.token() == address(t) && s.price() == 3 && s.cap() == 100);
        require(s.sold() == 0 && !s.isOpen());
    }

    function testOperatorRotationAndOpening() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 3, 100, address(0x1234));
        address next = address(0x5678);
        vm.expectEmit(true, false, false, true, address(s));
        emit OperatorSet(next);
        s.setOperator(next);
        require(s.operator() == next);
        vm.expectEmit(false, false, false, true, address(s));
        emit SaleStateSet(true);
        vm.prank(next);
        s.setOpen(true);
        require(s.isOpen());
        vm.prank(next);
        s.setOpen(false);
        require(!s.isOpen());
    }

    function testMultipleBuyersAndExactCap() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 3, 10, address(this));
        t.mint(address(s), 10);
        s.setOpen(true);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 30);
        vm.deal(bob, 30);
        vm.expectEmit(true, false, false, true, address(s));
        emit Purchased(alice, 4, 12);
        vm.prank(alice);
        s.buy{value: 12}(4);
        vm.prank(bob);
        s.buy{value: 18}(6);
        require(t.balanceOf(alice) == 4 && t.balanceOf(bob) == 6);
        require(s.sold() == 10 && address(s).balance == 30);
        vm.expectRevert(IContract.CapExceeded.selector);
        vm.prank(bob);
        s.buy{value: 3}(1);
    }

    function testWithdrawProceeds() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 5, 10, address(this));
        t.mint(address(s), 10);
        s.setOpen(true);
        address buyer = address(0xABCD);
        address payable recipient = payable(address(0x9876));
        vm.deal(buyer, 10);
        vm.prank(buyer);
        s.buy{value: 10}(2);
        uint256 beforeBalance = recipient.balance;
        vm.expectEmit(true, false, false, true, address(s));
        emit Withdrawn(recipient, 10);
        s.withdraw(recipient);
        require(recipient.balance == beforeBalance + 10 && address(s).balance == 0);
        require(s.sold() == 2);
    }

    function testPurchaseValidation() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 3, 10, address(this));
        vm.expectRevert(IContract.SaleClosed.selector);
        s.buy(0);
        s.setOpen(true);
        vm.expectRevert(IContract.ZeroAmount.selector);
        s.buy(0);
        vm.expectRevert(IContract.CapExceeded.selector);
        s.buy(11);
        vm.deal(address(this), 10);
        vm.expectRevert(IContract.IncorrectPayment.selector);
        s.buy{value: 2}(1);
        require(s.sold() == 0);
    }

    function testFalseTokenTransferRollsBack() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 2, 10, address(this));
        t.mint(address(s), 10);
        t.setReturnsFalse(true);
        s.setOpen(true);
        vm.deal(address(this), 2);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        s.buy{value: 2}(1);
        require(s.sold() == 0 && address(s).balance == 0 && t.balanceOf(address(s)) == 10);
    }

    function testAdminValidation() external {
        SaleTestToken t = new SaleTestToken();
        PinecrestTokenSale s = new PinecrestTokenSale(address(t), 2, 10, address(this));
        vm.expectRevert(IContract.InvalidConfig.selector);
        s.setOperator(address(0));
        vm.expectRevert(IContract.InvalidRecipient.selector);
        s.withdraw(payable(address(0)));
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(address(0xBAD));
        s.withdraw(payable(address(0xBAD)));
    }

    function testInvalidConstructor() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new PinecrestTokenSale(address(0), 1, 1, address(this));
        vm.expectRevert(IContract.InvalidConfig.selector);
        new PinecrestTokenSale(address(0x1234), 2, type(uint256).max, address(this));
    }
}
