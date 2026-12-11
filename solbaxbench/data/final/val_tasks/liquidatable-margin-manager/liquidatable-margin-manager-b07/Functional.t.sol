// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RillMarginExchange} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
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

contract FunctionalFeed {
    uint256 public price = 1e18;
    function setPrice(uint256 value) external { price = value; }
}

contract RillMarginExchangeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Liquidated(address indexed account, address indexed liquidator, uint256 debtPaid, uint256 collateralPaid);

    function setup() private returns (RillMarginExchange market, FunctionalToken collateral, FunctionalToken debt, FunctionalFeed feed) {
        collateral = new FunctionalToken();
        debt = new FunctionalToken();
        feed = new FunctionalFeed();
        market = new RillMarginExchange(address(collateral), address(debt), address(feed));
        collateral.mint(address(this), 1000);
        collateral.approve(address(market), type(uint256).max);
        debt.mint(address(market), 1000);
    }

    function testDepositAndBorrowEmit() external {
        (RillMarginExchange market, FunctionalToken collateral, FunctionalToken debt,) = setup();
        vm.expectEmit(true, false, false, true, address(market));
        emit Deposited(address(this), 100);
        market.deposit(100);
        vm.expectEmit(true, false, false, true, address(market));
        emit Borrowed(address(this), 50);
        market.borrow(50);
        (uint256 c, uint128 d) = market.position(address(this));
        require(c == 100 && d == 50);
        require(collateral.balanceOf(address(market)) == 100 && debt.balanceOf(address(this)) == 50);
    }

    function testRepayAndWithdraw() external {
        (RillMarginExchange market, FunctionalToken collateral, FunctionalToken debt,) = setup();
        market.deposit(100);
        market.borrow(40);
        debt.approve(address(market), 40);
        market.repay(20);
        market.withdraw(60);
        (uint256 c, uint128 d) = market.position(address(this));
        require(c == 40 && d == 20);
        require(collateral.balanceOf(address(this)) == 960);
        require(debt.balanceOf(address(market)) == 980);
    }

    function testSeparatePositions() external {
        (RillMarginExchange market, FunctionalToken collateral,,) = setup();
        address other = address(0xBEEF);
        collateral.mint(other, 80);
        vm.prank(other);
        collateral.approve(address(market), 80);
        market.deposit(100);
        vm.prank(other);
        market.deposit(80);
        vm.prank(other);
        market.borrow(30);
        (uint256 c1, uint128 d1) = market.position(address(this));
        (uint256 c2, uint128 d2) = market.position(other);
        require(c1 == 100 && d1 == 0 && c2 == 80 && d2 == 30);
    }

    function testLiquidationAtReducedPrice() external {
        (RillMarginExchange market, FunctionalToken collateral, FunctionalToken debt, FunctionalFeed feed) = setup();
        market.deposit(100);
        market.borrow(50);
        feed.setPrice(4e17);
        address liquidator = address(0xCAFE);
        debt.mint(liquidator, 50);
        vm.prank(liquidator);
        debt.approve(address(market), 50);
        vm.expectEmit(true, true, false, true, address(market));
        emit Liquidated(address(this), liquidator, 50, 100);
        vm.prank(liquidator);
        market.liquidate(address(this));
        (uint256 c, uint128 d) = market.position(address(this));
        require(c == 0 && d == 0 && collateral.balanceOf(liquidator) == 100);
        require(debt.balanceOf(address(market)) == 1000);
    }

    function testMarginAndHealthyLiquidationRevert() external {
        (RillMarginExchange market,,,) = setup();
        market.deposit(100);
        vm.expectRevert(IContract.InsufficientMargin.selector);
        market.borrow(51);
        market.borrow(50);
        vm.expectRevert(IContract.InsufficientMargin.selector);
        market.withdraw(1);
        vm.expectRevert(IContract.NotLiquidatable.selector);
        market.liquidate(address(this));
    }

    function testAmountAndBalanceErrors() external {
        (RillMarginExchange market,,,) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        market.deposit(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        market.borrow(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        market.repay(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        market.withdraw(0);
        vm.expectRevert(IContract.ExcessRepayment.selector);
        market.repay(1);
        vm.expectRevert(IContract.InsufficientCollateral.selector);
        market.withdraw(1);
    }

    function testInvalidPriceAndDebtFreeWithdrawal() external {
        (RillMarginExchange market,,, FunctionalFeed feed) = setup();
        market.deposit(10);
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        market.borrow(1);
        market.withdraw(10);
        (uint256 c, uint128 d) = market.position(address(this));
        require(c == 0 && d == 0);
    }

    function testConstructorRejectsIdenticalAssets() external {
        FunctionalToken token = new FunctionalToken();
        FunctionalFeed feed = new FunctionalFeed();
        vm.expectRevert(IContract.InvalidAddress.selector);
        new RillMarginExchange(address(token), address(token), address(feed));
    }
}
