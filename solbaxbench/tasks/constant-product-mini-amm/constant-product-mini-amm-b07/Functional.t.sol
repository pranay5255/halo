// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SycamoreOffsetPool} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public blockSender;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function setBlockSender(bool value) external {
        blockSender = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (blockSender) return false;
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

contract SycamoreOffsetPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amountX, uint256 amountY, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 amountX, uint256 amountY);
    event Swapped(address indexed account, address indexed tokenIn, uint256 amountIn, uint256 amountOut);

    function _pool() private returns (SycamoreOffsetPool pool, MockToken x, MockToken y) {
        x = new MockToken();
        y = new MockToken();
        pool = new SycamoreOffsetPool(address(x), address(y));
        x.mint(address(this), 1e24);
        y.mint(address(this), 1e24);
        x.approve(address(pool), type(uint256).max);
        y.approve(address(pool), type(uint256).max);
    }

    function testEmptyPoolState() external {
        (SycamoreOffsetPool pool, MockToken x, MockToken y) = _pool();
        require(pool.tokenX() == address(x) && pool.tokenY() == address(y));
        require(pool.reserveX() == 0 && pool.reserveY() == 0);
        require(pool.totalShares() == 0 && pool.balanceOf(address(this)) == 0);
    }

    function testFirstDepositPullsBothTokensAndMintsShares() external {
        (SycamoreOffsetPool pool, MockToken x, MockToken y) = _pool();
        uint256 before = pool.totalShares();
        uint256 shares = pool.deposit(1000, 1000);
        require(shares > 0, "the first deposit must mint shares");
        require(pool.balanceOf(address(this)) == shares);
        require(pool.totalShares() == before + shares);
        require(pool.reserveX() == 1000 && pool.reserveY() == 1000);
        require(x.balanceOf(address(pool)) == 1000 && y.balanceOf(address(pool)) == 1000);
    }

    function testSecondDepositGrowsSharesAndReserves() external {
        (SycamoreOffsetPool pool, , ) = _pool();
        uint256 first = pool.deposit(1000, 1000);
        uint256 second = pool.deposit(500, 500);
        require(second > 0, "the second deposit must mint shares");
        require(pool.balanceOf(address(this)) == first + second);
        require(pool.totalShares() == first + second);
        require(pool.reserveX() == 1500 && pool.reserveY() == 1500);
    }

    function testRedeemAllReturnsTheDepositedAmounts() external {
        (SycamoreOffsetPool pool, MockToken x, MockToken y) = _pool();
        uint256 shares = pool.deposit(1000, 2000);
        uint256 xBefore = x.balanceOf(address(this));
        uint256 yBefore = y.balanceOf(address(this));
        (uint256 amountX, uint256 amountY) = pool.redeem(shares);
        require(amountX >= 999, "the only holder must redeem the whole tokenX deposit up to rounding");
        require(amountY >= 1999, "the only holder must redeem the whole tokenY deposit up to rounding");
        require(x.balanceOf(address(this)) == xBefore + amountX);
        require(y.balanceOf(address(this)) == yBefore + amountY);
        require(pool.balanceOf(address(this)) == 0 && pool.totalShares() == 0);
        require(pool.reserveX() <= 1 && pool.reserveY() <= 1, "at most rounding dust may remain");
    }

    function testDepositRejectsZeroAmounts() external {
        (SycamoreOffsetPool pool, , ) = _pool();
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.deposit(0, 100);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.deposit(100, 0);
        require(pool.totalShares() == 0);
    }

    function testRedeemRejectsZeroAndExcessShares() external {
        (SycamoreOffsetPool pool, , ) = _pool();
        uint256 shares = pool.deposit(1000, 1000);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.redeem(0);
        vm.expectRevert(IContract.InsufficientShares.selector);
        pool.redeem(shares + 1);
        require(pool.balanceOf(address(this)) == shares);
    }

    function testSwapMovesTokensAndEnforcesSlippage() external {
        (SycamoreOffsetPool pool, MockToken x, MockToken y) = _pool();
        pool.deposit(10_000, 10_000);
        uint256 yBefore = y.balanceOf(address(this));
        uint256 out = pool.swap(address(x), 100, 0);
        require(out > 0, "a swap must return a positive output");
        require(y.balanceOf(address(this)) == yBefore + out);
        require(pool.reserveX() == 10_100);
        require(pool.reserveY() == 10_000 - out);
        vm.expectRevert(IContract.SlippageExceeded.selector);
        pool.swap(address(x), 100, 1000);
        vm.expectRevert(IContract.InvalidToken.selector);
        pool.swap(address(0xDEAD), 100, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.swap(address(x), 0, 0);
    }

    function testSwapOnEmptyPoolReverts() external {
        (SycamoreOffsetPool pool, MockToken x, ) = _pool();
        vm.expectRevert(IContract.InsufficientReserves.selector);
        pool.swap(address(x), 10, 0);
    }

    function testTransferFailureReverts() external {
        (SycamoreOffsetPool pool, MockToken x, ) = _pool();
        pool.deposit(1000, 1000);
        uint256 shares = pool.balanceOf(address(this));
        x.setBlockSender(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        pool.redeem(shares);
        require(pool.balanceOf(address(this)) == shares);
    }
}
