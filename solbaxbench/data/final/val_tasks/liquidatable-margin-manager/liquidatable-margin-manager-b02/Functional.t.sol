// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {KestrelMarginDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
    function expectRevert(bytes4) external;
    function expectEmit(bool, bool, bool, bool, address) external;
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
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    int256 private price;
    uint256 private time;
    function set(int256 p, uint256 t) external { price = p; time = t; }
    function latestPrice() external view returns (int256, uint256) { return (price, time); }
}

contract KestrelFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event SettlementRequested(address indexed account, address indexed requester, uint256 time, uint256 price);
    event SettlementCancelled(address indexed account, address indexed requester);
    event Settled(address indexed account, address indexed requester, uint256 debt, uint256 collateral);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    KestrelMarginDesk private desk;
    FunctionalToken private asset;
    FunctionalFeed private oracle;

    function setUp() public {
        vm.warp(10000);
        asset = new FunctionalToken();
        oracle = new FunctionalFeed();
        oracle.set(1e18, block.timestamp);
        desk = new KestrelMarginDesk(address(asset), address(oracle));
        asset.mint(ALICE, 1000);
        asset.mint(BOB, 1000);
        asset.mint(address(desk), 1000);
    }
    function openAlice() private {
        vm.prank(ALICE); desk.deposit(100);
        vm.prank(ALICE); desk.borrow(80);
    }
    function requestAlice() private {
        openAlice();
        oracle.set(5e17, block.timestamp);
        vm.prank(BOB); desk.requestSettlement(ALICE);
    }
    function testDepositBorrowRepayAndActors() external {
        require(desk.token() == address(asset) && desk.feed() == address(oracle));
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(ALICE, 100);
        vm.prank(ALICE); desk.deposit(100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Borrowed(ALICE, 80);
        vm.prank(ALICE); desk.borrow(80);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Repaid(ALICE, 30);
        vm.prank(ALICE); desk.repay(30);
        vm.prank(BOB); desk.deposit(40);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 100 && d == 50);
        (c, d) = desk.position(BOB);
        require(c == 40 && d == 0);
        require(asset.balanceOf(ALICE) == 950);
    }
    function testRequestAndExecute() external {
        openAlice();
        oracle.set(5e17, block.timestamp);
        vm.expectEmit(true, true, false, true, address(desk));
        emit SettlementRequested(ALICE, BOB, block.timestamp, 5e17);
        vm.prank(BOB); desk.requestSettlement(ALICE);
        (address who, uint256 time, uint256 price) = desk.pending(ALICE);
        require(who == BOB && time == block.timestamp && price == 5e17);
        vm.warp(block.timestamp + 60);
        vm.expectEmit(true, true, false, true, address(desk));
        emit Settled(ALICE, BOB, 80, 100);
        vm.prank(BOB); desk.executeSettlement(ALICE);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 0 && d == 0 && asset.balanceOf(BOB) == 1020);
        (who, time, price) = desk.pending(ALICE);
        require(who == address(0) && time == 0 && price == 0);
    }
    function testCancelAndRequestAgain() external {
        requestAlice();
        vm.expectEmit(true, true, false, true, address(desk));
        emit SettlementCancelled(ALICE, BOB);
        vm.prank(BOB); desk.cancelSettlement(ALICE);
        (address who,,) = desk.pending(ALICE);
        require(who == address(0));
        vm.prank(ALICE); desk.requestSettlement(ALICE);
        (who,,) = desk.pending(ALICE);
        require(who == ALICE);
    }
    function testAmountAndMarginErrors() external {
        vm.expectRevert(IContract.ZeroAmount.selector); desk.deposit(0);
        vm.expectRevert(IContract.ZeroAmount.selector); desk.borrow(0);
        vm.expectRevert(IContract.ZeroAmount.selector); desk.repay(0);
        vm.prank(ALICE); desk.deposit(100);
        vm.expectRevert(IContract.InsufficientMargin.selector);
        vm.prank(ALICE); desk.borrow(81);
        vm.expectRevert(IContract.ExcessRepayment.selector);
        vm.prank(ALICE); desk.repay(1);
    }
    function testRequestAuthorizationAndTimingErrors() external {
        vm.expectRevert(IContract.MissingRequest.selector); desk.executeSettlement(ALICE);
        vm.expectRevert(IContract.MissingRequest.selector); desk.cancelSettlement(ALICE);
        openAlice();
        vm.expectRevert(IContract.HealthyPosition.selector); desk.requestSettlement(ALICE);
        oracle.set(5e17, block.timestamp);
        vm.prank(BOB); desk.requestSettlement(ALICE);
        vm.expectRevert(IContract.PendingRequest.selector); desk.requestSettlement(ALICE);
        vm.expectRevert(IContract.NotRequester.selector); desk.executeSettlement(ALICE);
        vm.expectRevert(IContract.NotRequester.selector); desk.cancelSettlement(ALICE);
        vm.expectRevert(IContract.TooEarly.selector);
        vm.prank(BOB); desk.executeSettlement(ALICE);
    }
    function testRecoveryByRepaymentKeepsRequest() external {
        requestAlice();
        vm.prank(ALICE); desk.repay(40);
        vm.warp(block.timestamp + 60);
        vm.expectRevert(IContract.HealthyPosition.selector);
        vm.prank(BOB); desk.executeSettlement(ALICE);
        (address who,,) = desk.pending(ALICE);
        require(who == BOB);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 100 && d == 40);
    }
    function testInvalidPriceAndFailedTransfer() external {
        vm.prank(ALICE); desk.deposit(100);
        oracle.set(0, block.timestamp);
        vm.expectRevert(IContract.InvalidPrice.selector);
        vm.prank(ALICE); desk.borrow(1);
        oracle.set(1e18, block.timestamp);
        asset.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE); desk.borrow(1);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 100 && d == 0);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(BOB); desk.deposit(1);
    }
}
