// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookReceiver} from "../src/IContract.sol";
import {TundraHookPool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract HookToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "insufficient");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (to.code.length > 0) {
            IHookReceiver(to).tokensReceived(msg.sender, msg.sender, to, amount, "", "");
        }
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "insufficient");
        require(allowance[from][msg.sender] >= amount, "not allowed");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        if (to.code.length > 0) {
            IHookReceiver(to).tokensReceived(msg.sender, from, to, amount, "", "");
        }
        return true;
    }
}

contract TundraHookPoolFunctionalTest is IHookReceiver {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Supplied(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event PauseSet(bool paused);

    address private constant ADMIN = address(0xA11CE);
    address private constant OPERATOR = address(0x0FE1);
    address private constant OPERATOR2 = address(0x0FE2);

    function tokensReceived(
        address,
        address,
        address,
        uint256,
        bytes calldata,
        bytes calldata
    ) external override {}

    function _deploy() internal returns (TundraHookPool pool, HookToken token) {
        token = new HookToken();
        pool = new TundraHookPool(ADMIN, OPERATOR, address(token));
    }

    function testSupplyCreditsCallerAndEmits() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Supplied(address(this), 40);
        pool.supply(40);
        require(pool.balanceOf(address(this)) == 40);
        require(pool.totalDeposited() == 40);
        require(token.balanceOf(address(pool)) == 40);
        require(token.balanceOf(address(this)) == 60);
    }

    function testWithdrawDebitsCallerAndEmits() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        token.mint(address(this), 100);
        token.approve(address(pool), 100);
        pool.supply(100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 30);
        pool.withdraw(30);
        require(pool.balanceOf(address(this)) == 70);
        require(pool.totalDeposited() == 70);
        require(token.balanceOf(address(this)) == 30);
        require(token.balanceOf(address(pool)) == 70);
    }

    function testMultipleDepositorsTrackedSeparately() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        address other = address(0xBEEF);
        token.mint(address(this), 50);
        token.mint(other, 80);
        token.approve(address(pool), 50);
        pool.supply(50);
        vm.prank(other);
        token.approve(address(pool), 80);
        vm.prank(other);
        pool.supply(80);
        require(pool.balanceOf(address(this)) == 50);
        require(pool.balanceOf(other) == 80);
        require(pool.totalDeposited() == 130);
        vm.prank(other);
        pool.withdraw(80);
        require(pool.balanceOf(other) == 0);
        require(pool.totalDeposited() == 50);
    }

    function testSetOperatorByAdminEmitsAndUpdates() external {
        (TundraHookPool pool,) = _deploy();
        require(pool.admin() == ADMIN);
        require(pool.operator() == OPERATOR);
        vm.expectEmit(true, true, false, false, address(pool));
        emit OperatorSet(OPERATOR, OPERATOR2);
        vm.prank(ADMIN);
        pool.setOperator(OPERATOR2);
        require(pool.operator() == OPERATOR2);
    }

    function testSetOperatorNonAdminReverts() external {
        (TundraHookPool pool,) = _deploy();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NotAdmin.selector);
        pool.setOperator(OPERATOR2);
        vm.prank(address(this));
        vm.expectRevert(IContract.NotAdmin.selector);
        pool.setOperator(OPERATOR2);
        require(pool.operator() == OPERATOR);
    }

    function testSetOperatorZeroAddressReverts() external {
        (TundraHookPool pool,) = _deploy();
        vm.prank(ADMIN);
        vm.expectRevert(IContract.InvalidAddress.selector);
        pool.setOperator(address(0));
    }

    function testOperatorCanPauseAndUnpause() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        require(pool.paused() == false);
        vm.expectEmit(false, false, false, true, address(pool));
        emit PauseSet(true);
        vm.prank(OPERATOR);
        pool.setPaused(true);
        require(pool.paused() == true);
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        vm.expectRevert(IContract.PoolPaused.selector);
        pool.supply(10);
        vm.prank(OPERATOR);
        pool.setPaused(false);
        require(pool.paused() == false);
        pool.supply(10);
        require(pool.balanceOf(address(this)) == 10);
    }

    function testSetPausedNonOperatorReverts() external {
        (TundraHookPool pool,) = _deploy();
        vm.prank(ADMIN);
        vm.expectRevert(IContract.NotOperator.selector);
        pool.setPaused(true);
        vm.prank(address(this));
        vm.expectRevert(IContract.NotOperator.selector);
        pool.setPaused(true);
        require(pool.paused() == false);
    }

    function testPausedWithdrawReverts() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        pool.supply(10);
        vm.prank(OPERATOR);
        pool.setPaused(true);
        vm.expectRevert(IContract.PoolPaused.selector);
        pool.withdraw(5);
    }

    function testZeroSupplyReverts() external {
        (TundraHookPool pool,) = _deploy();
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.supply(0);
        require(pool.totalDeposited() == 0);
    }

    function testZeroWithdrawReverts() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        pool.supply(10);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.withdraw(0);
        require(pool.balanceOf(address(this)) == 10);
    }

    function testWithdrawAboveBalanceReverts() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        token.mint(address(this), 10);
        token.approve(address(pool), 10);
        pool.supply(10);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        pool.withdraw(11);
        require(pool.balanceOf(address(this)) == 10);
        require(token.balanceOf(address(pool)) == 10);
    }

    function testTokensReceivedFromNonTokenReverts() external {
        (TundraHookPool pool,) = _deploy();
        vm.expectRevert(IContract.NotToken.selector);
        pool.tokensReceived(address(this), address(this), address(pool), 1, "", "");
    }

    function testConstructorZeroAddressReverts() external {
        HookToken token = new HookToken();
        vm.expectRevert(IContract.InvalidAddress.selector);
        new TundraHookPool(address(0), OPERATOR, address(token));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new TundraHookPool(ADMIN, address(0), address(token));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new TundraHookPool(ADMIN, OPERATOR, address(0));
    }

    function testTokenViewReturnsConfiguredToken() external {
        (TundraHookPool pool, HookToken token) = _deploy();
        require(pool.token() == address(token));
    }
}
