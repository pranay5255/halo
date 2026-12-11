// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HearthFillEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FillTestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract HearthFillFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant SELLER = address(0xA11CE);
    address private constant BUYER = address(0xB0B);
    address private constant OTHER = address(0xCAFE);
    event OrderCreated(uint256 indexed orderId, address indexed seller, address indexed token, uint256 units, uint256 price);
    event FillRequested(uint256 indexed requestId, uint256 indexed orderId, address indexed buyer, uint256 units);
    event FillExecuted(uint256 indexed requestId);
    event FillCancelled(uint256 indexed requestId);
    event CreditWithdrawn(address indexed account, uint256 amount);

    function setupOrder() private returns (HearthFillEscrow escrow, FillTestToken token) {
        escrow = new HearthFillEscrow();
        token = new FillTestToken();
        token.mint(SELLER, 10);
        vm.prank(SELLER);
        token.approve(address(escrow), 10);
        vm.prank(SELLER);
        escrow.createOrder(address(token), 10, 3);
    }

    function testCreateOrderEventAndView() external {
        HearthFillEscrow escrow = new HearthFillEscrow();
        FillTestToken token = new FillTestToken();
        token.mint(SELLER, 10);
        vm.prank(SELLER);
        token.approve(address(escrow), 10);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit OrderCreated(1, SELLER, address(token), 10, 3);
        vm.prank(SELLER);
        require(escrow.createOrder(address(token), 10, 3) == 1);
        (address seller, address asset, uint256 available, uint256 price) = escrow.order(1);
        require(seller == SELLER && asset == address(token) && available == 10 && price == 3);
        require(token.balanceOf(address(escrow)) == 10);
    }

    function testPartialFillAndSellerWithdrawal() external {
        (HearthFillEscrow escrow, FillTestToken token) = setupOrder();
        vm.deal(BUYER, 6);
        vm.expectEmit(true, true, true, true, address(escrow));
        emit FillRequested(1, 1, BUYER, 2);
        vm.prank(BUYER);
        require(escrow.requestFill{value: 6}(1, 2) == 1);
        (address buyer, uint256 orderId, uint256 units, bool pending) = escrow.request(1);
        require(buyer == BUYER && orderId == 1 && units == 2 && pending);
        (,, uint256 available,) = escrow.order(1);
        require(available == 8);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit FillExecuted(1);
        vm.prank(OTHER);
        escrow.executeFill(1);
        (,,, pending) = escrow.request(1);
        require(!pending && token.balanceOf(BUYER) == 2 && escrow.creditOf(SELLER) == 6);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit CreditWithdrawn(SELLER, 6);
        vm.prank(SELLER);
        escrow.withdrawCredit(6);
        require(SELLER.balance == 6 && escrow.creditOf(SELLER) == 0);
    }

    function testCancelRestoresUnitsAndRefundCredit() external {
        (HearthFillEscrow escrow,) = setupOrder();
        vm.deal(BUYER, 9);
        vm.prank(BUYER);
        escrow.requestFill{value: 9}(1, 3);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit FillCancelled(1);
        vm.prank(BUYER);
        escrow.cancelFill(1);
        (,, uint256 available,) = escrow.order(1);
        (,,, bool pending) = escrow.request(1);
        require(available == 10 && !pending && escrow.creditOf(BUYER) == 9);
        vm.prank(BUYER);
        escrow.withdrawCredit(4);
        require(BUYER.balance == 4 && escrow.creditOf(BUYER) == 5);
    }

    function testMultipleBuyersAndSequentialIds() external {
        (HearthFillEscrow escrow, FillTestToken token) = setupOrder();
        vm.deal(BUYER, 6);
        vm.deal(OTHER, 9);
        vm.prank(BUYER);
        require(escrow.requestFill{value: 6}(1, 2) == 1);
        vm.prank(OTHER);
        require(escrow.requestFill{value: 9}(1, 3) == 2);
        escrow.executeFill(2);
        escrow.executeFill(1);
        require(token.balanceOf(BUYER) == 2 && token.balanceOf(OTHER) == 3);
        require(escrow.creditOf(SELLER) == 15);
        (,, uint256 available,) = escrow.order(1);
        require(available == 5);
        token.mint(SELLER, 1);
        vm.prank(SELLER);
        token.approve(address(escrow), 1);
        vm.prank(SELLER);
        require(escrow.createOrder(address(token), 1, 1) == 2);
    }

    function testInvalidOrderAndAmounts() external {
        (HearthFillEscrow escrow,) = setupOrder();
        vm.expectRevert(IContract.InvalidOrder.selector);
        escrow.requestFill(99, 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        escrow.requestFill(1, 0);
        vm.expectRevert(IContract.InsufficientUnits.selector);
        escrow.requestFill(1, 11);
        vm.expectRevert(IContract.IncorrectPayment.selector);
        escrow.requestFill(1, 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        escrow.withdrawCredit(0);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        escrow.withdrawCredit(1);
    }

    function testCreationValidation() external {
        HearthFillEscrow escrow = new HearthFillEscrow();
        FillTestToken token = new FillTestToken();
        vm.expectRevert(IContract.InvalidAmount.selector);
        escrow.createOrder(address(token), 0, 1);
        vm.expectRevert(IContract.InvalidAmount.selector);
        escrow.createOrder(address(token), 1, 0);
        vm.expectRevert(IContract.InvalidToken.selector);
        escrow.createOrder(address(0x1234), 1, 1);
    }

    function testRequestAuthorizationAndFinality() external {
        (HearthFillEscrow escrow,) = setupOrder();
        vm.expectRevert(IContract.InvalidRequest.selector);
        escrow.executeFill(99);
        vm.deal(BUYER, 3);
        vm.prank(BUYER);
        escrow.requestFill{value: 3}(1, 1);
        vm.expectRevert(IContract.NotBuyer.selector);
        vm.prank(OTHER);
        escrow.cancelFill(1);
        escrow.executeFill(1);
        vm.expectRevert(IContract.InvalidRequest.selector);
        vm.prank(BUYER);
        escrow.cancelFill(1);
        vm.expectRevert(IContract.InvalidRequest.selector);
        escrow.executeFill(1);
    }

    function testUnknownViewsAreZero() external {
        HearthFillEscrow escrow = new HearthFillEscrow();
        (address seller, address token, uint256 available, uint256 price) = escrow.order(42);
        require(seller == address(0) && token == address(0) && available == 0 && price == 0);
        (address buyer, uint256 orderId, uint256 units, bool pending) = escrow.request(42);
        require(buyer == address(0) && orderId == 0 && units == 0 && !pending);
    }
}
