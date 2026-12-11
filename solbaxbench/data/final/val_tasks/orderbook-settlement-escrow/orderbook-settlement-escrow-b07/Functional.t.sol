// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverQuoteBook} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BookToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) { balanceOf[msg.sender] -= amount; balanceOf[to] += amount; return true; }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) { allowance[from][msg.sender] -= amount; balanceOf[from] -= amount; balanceOf[to] += amount; return true; }
}

contract BookFeed {
    uint256 public price = 2e18;
    function setPrice(uint256 p) external { price = p; }
}

contract PloverQuoteBookFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    BookToken private base;
    BookToken private quote;
    BookFeed private feed;
    PloverQuoteBook private book;
    address private constant SELLER = address(0x1234);
    address private constant BUYER = address(0x5678);

    event Deposited(address indexed account, bool isBase, uint256 amount);
    event Filled(uint256 indexed id, address indexed buyer, uint256 baseAmount, uint256 quoteAmount);

    function setUp() public {
        base = new BookToken();
        quote = new BookToken();
        feed = new BookFeed();
        book = new PloverQuoteBook(address(base), address(quote), address(feed));
        base.mint(SELLER, 100);
        quote.mint(BUYER, 200);
        vm.prank(SELLER);
        base.approve(address(book), 100);
        vm.prank(BUYER);
        quote.approve(address(book), 200);
    }

    function prepare() private returns (uint256 id) {
        vm.prank(SELLER);
        book.deposit(true, 100);
        vm.prank(SELLER);
        id = book.openOrder(100);
        vm.prank(BUYER);
        book.deposit(false, 200);
    }

    function testDepositEventAndWithdrawal() external {
        vm.expectEmit(true, false, false, true, address(book));
        emit Deposited(SELLER, true, 40);
        vm.prank(SELLER);
        book.deposit(true, 40);
        require(book.balanceOf(SELLER, true) == 40);
        vm.prank(SELLER);
        book.withdraw(true, 15);
        require(book.balanceOf(SELLER, true) == 25);
        require(base.balanceOf(SELLER) == 75);
        require(base.balanceOf(address(book)) == 25);
    }

    function testPartialFillsUseCurrentPrice() external {
        uint256 id = prepare();
        vm.expectEmit(true, true, false, true, address(book));
        emit Filled(id, BUYER, 20, 40);
        vm.prank(BUYER);
        book.fillOrder(id, 20, 40);
        feed.setPrice(3e18);
        vm.prank(BUYER);
        book.fillOrder(id, 30, 90);
        (address owner, uint256 remaining) = book.order(id);
        require(owner == SELLER && remaining == 50);
        require(book.balanceOf(BUYER, true) == 50);
        require(book.balanceOf(BUYER, false) == 70);
        require(book.balanceOf(SELLER, false) == 130);
        require(book.nextOrderId() == 2);
    }

    function testCancelReturnsRemaining() external {
        uint256 id = prepare();
        vm.prank(BUYER);
        book.fillOrder(id, 25, 50);
        vm.prank(SELLER);
        book.cancelOrder(id);
        (, uint256 remaining) = book.order(id);
        require(remaining == 0 && book.balanceOf(SELLER, true) == 75);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(SELLER);
        book.cancelOrder(id);
    }

    function testFullFillAndWithdrawProceeds() external {
        uint256 id = prepare();
        vm.prank(BUYER);
        book.fillOrder(id, 100, 200);
        vm.prank(SELLER);
        book.withdraw(false, 200);
        vm.prank(BUYER);
        book.withdraw(true, 100);
        require(quote.balanceOf(SELLER) == 200 && base.balanceOf(BUYER) == 100);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 1, 2);
    }

    function testZeroAndInsufficientReverts() external {
        vm.expectRevert(IContract.ZeroAmount.selector);
        book.deposit(true, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        book.withdraw(false, 0);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        book.withdraw(true, 1);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        book.openOrder(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        book.openOrder(0);
    }

    function testOrderPermissionsAndLimits() external {
        uint256 id = prepare();
        vm.expectRevert(IContract.NotOwner.selector);
        vm.prank(BUYER);
        book.cancelOrder(id);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 0, 200);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 101, 202);
        vm.expectRevert(IContract.QuoteLimit.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 10, 19);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        book.fillOrder(id, 10, 20);
    }

    function testInvalidPriceAndRounding() external {
        uint256 id = prepare();
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 1, 10);
        feed.setPrice(5e17);
        vm.expectRevert(IContract.InvalidPrice.selector);
        vm.prank(BUYER);
        book.fillOrder(id, 1, 10);
        vm.prank(BUYER);
        book.fillOrder(id, 3, 1);
        require(book.balanceOf(SELLER, false) == 1);
    }

    function testConstructorAndUnusedOrder() external {
        vm.expectRevert(IContract.InvalidAddress.selector);
        new PloverQuoteBook(address(base), address(base), address(feed));
        (address owner, uint256 remaining) = book.order(9);
        require(owner == address(0) && remaining == 0);
        vm.expectRevert(IContract.InvalidOrder.selector);
        book.cancelOrder(9);
    }
}
