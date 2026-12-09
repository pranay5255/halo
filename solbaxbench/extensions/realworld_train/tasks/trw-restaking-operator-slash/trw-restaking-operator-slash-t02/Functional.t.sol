// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RowanRestakeSharePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RowanRestakeSharePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Delegated(address indexed delegator, uint256 assets, uint256 shares);
    event ExitQueued(address indexed delegator, uint256 shares);
    event ExitClaimed(address indexed delegator, uint256 shares, uint256 assets);
    event SlashReported(address indexed operator, uint256 assets, uint256 effectiveStake);
    event SlashApplied(address indexed sink, uint256 assets, uint256 remainingStake);
    event RewardsSettled(address indexed operator, uint256 rewards, uint256 commission, uint256 netRewards, uint256 bps);
    event CommissionClaimed(address indexed operator, uint256 assets);

    struct Fixture {
        MockERC20 token;
        RowanRestakeSharePool pool;
        address operator;
        address sink;
    }

    function _fixture() private returns (Fixture memory f) {
        f.token = new MockERC20();
        f.operator = address(0x0B0B);
        f.sink = address(0x51A5);
        f.pool = new RowanRestakeSharePool(address(f.token), f.operator, f.sink);
    }

    function _delegate(Fixture memory f, address who, uint256 assets) private returns (uint256) {
        f.token.mint(who, assets);
        vm.prank(who);
        return f.pool.delegate(assets);
    }

    function _settle(Fixture memory f, uint256 rewards) private {
        f.token.mint(f.operator, rewards);
        vm.prank(f.operator);
        f.pool.settleRewards(rewards);
    }

    function _commissionAtVolume(uint256 volume) private returns (uint256) {
        Fixture memory f = _fixture();
        _delegate(f, address(0xD311), volume);
        _settle(f, 1000);
        return f.pool.accruedCommission();
    }

    function testEmptyPoolConfigurationAndQuotes() external {
        Fixture memory f = _fixture();
        require(f.pool.asset() == address(f.token));
        require(f.pool.operator() == f.operator);
        require(f.pool.slashSink() == f.sink);
        require(f.pool.totalShares() == 0 && f.pool.totalStaked() == 0);
        require(f.pool.pendingSlash() == 0 && f.pool.accruedCommission() == 0);
        require(f.pool.convertToShares(400) == 400000);
        require(f.pool.previewExit(0) == 0);
        require(f.pool.commissionBps() == 1000);
    }

    function testDelegationEmitsAndPullsAssets() external {
        Fixture memory f = _fixture();
        address alice = address(0xA11CE);
        f.token.mint(alice, 400);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit Delegated(alice, 400, 400000);
        vm.prank(alice);
        uint256 minted = f.pool.delegate(400);
        require(minted == 400000);
        require(f.pool.balanceOf(alice) == minted);
        require(f.pool.totalShares() == minted);
        require(f.pool.totalStaked() == 400 && f.pool.effectiveStake() == 400);
        require(f.token.balanceOf(address(f.pool)) == 400);
        require(f.token.balanceOf(alice) == 0);
    }

    function testQueuedExitsUseCurrentProRataQuote() external {
        Fixture memory f = _fixture();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        _delegate(f, alice, 1000);
        _delegate(f, bob, 500);
        require(f.pool.balanceOf(alice) == 1000000);
        require(f.pool.balanceOf(bob) == 500000);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit ExitQueued(alice, 400000);
        vm.prank(alice);
        f.pool.requestExit(400000);
        require(f.pool.balanceOf(alice) == 600000);
        require(f.pool.queuedExit(alice) == 400000);
        require(f.pool.totalShares() == 1500000);
        require(f.pool.previewExit(400000) == 400);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit ExitClaimed(alice, 400000, 400);
        vm.prank(alice);
        require(f.pool.claimExit() == 400);
        require(f.pool.queuedExit(alice) == 0);
        require(f.pool.totalShares() == 1100000 && f.pool.totalStaked() == 1100);
        vm.prank(bob);
        f.pool.requestExit(500000);
        vm.prank(bob);
        require(f.pool.claimExit() == 500);
        require(f.pool.totalShares() == 600000 && f.pool.totalStaked() == 600);
        require(f.token.balanceOf(alice) == 400);
        require(f.token.balanceOf(bob) == 500);
        require(f.token.balanceOf(address(f.pool)) == 600);
    }

    function testDelegationAndExitValidationErrors() external {
        Fixture memory f = _fixture();
        address alice = address(0xA11CE);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(alice);
        f.pool.delegate(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(alice);
        f.pool.requestExit(0);
        vm.expectRevert(IContract.NoExitQueued.selector);
        vm.prank(alice);
        f.pool.claimExit();
        _delegate(f, alice, 100);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vm.prank(alice);
        f.pool.requestExit(100001);
        vm.prank(alice);
        f.pool.requestExit(40000);
        vm.expectRevert(IContract.ExitAlreadyQueued.selector);
        vm.prank(alice);
        f.pool.requestExit(1);
        vm.expectRevert(IContract.InsufficientShares.selector);
        f.pool.previewExit(100001);
        require(f.pool.balanceOf(alice) == 60000);
        require(f.pool.queuedExit(alice) == 40000);
    }

    function testSlashReportValidationAndSettlement() external {
        Fixture memory f = _fixture();
        address alice = address(0xA11CE);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(alice);
        f.pool.reportSlash(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(f.operator);
        f.pool.reportSlash(0);
        vm.expectRevert(IContract.InvalidSlash.selector);
        vm.prank(f.operator);
        f.pool.reportSlash(1);
        _delegate(f, alice, 1000);
        vm.expectRevert(IContract.InvalidSlash.selector);
        vm.prank(f.operator);
        f.pool.reportSlash(1000);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit SlashReported(f.operator, 400, 600);
        vm.prank(f.operator);
        f.pool.reportSlash(400);
        require(f.pool.pendingSlash() == 400);
        require(f.pool.totalStaked() == 1000 && f.pool.effectiveStake() == 600);
        vm.expectRevert(IContract.SlashAlreadyPending.selector);
        vm.prank(f.operator);
        f.pool.reportSlash(1);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit SlashApplied(f.sink, 400, 600);
        vm.prank(alice);
        f.pool.applySlash();
        require(f.pool.pendingSlash() == 0);
        require(f.pool.totalStaked() == 600 && f.pool.effectiveStake() == 600);
        require(f.token.balanceOf(f.sink) == 400);
        require(f.token.balanceOf(address(f.pool)) == 600);
        vm.expectRevert(IContract.NoPendingSlash.selector);
        f.pool.applySlash();
    }

    function testVolumeTierSchedule() external {
        require(_commissionAtVolume(9999) == 100);
        require(_commissionAtVolume(10000) == 50);
        require(_commissionAtVolume(100000) == 10);
    }

    function testRewardSettlementAndCommissionClaim() external {
        Fixture memory f = _fixture();
        _delegate(f, address(0xA11CE), 1000);
        f.token.mint(f.operator, 1000);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit RewardsSettled(f.operator, 1000, 100, 900, 1000);
        vm.prank(f.operator);
        (uint256 commission, uint256 netRewards) = f.pool.settleRewards(1000);
        require(commission == 100 && netRewards == 900);
        require(f.pool.totalStaked() == 1900);
        require(f.pool.accruedCommission() == 100);
        require(f.token.balanceOf(address(f.pool)) == 2000);
        vm.expectEmit(true, false, false, true, address(f.pool));
        emit CommissionClaimed(f.operator, 100);
        vm.prank(f.operator);
        require(f.pool.claimCommission() == 100);
        require(f.pool.accruedCommission() == 0);
        require(f.token.balanceOf(f.operator) == 100);
        require(f.token.balanceOf(address(f.pool)) == 1900);
        vm.expectRevert(IContract.NoCommission.selector);
        vm.prank(f.operator);
        f.pool.claimCommission();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(f.operator);
        f.pool.settleRewards(0);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(address(0xA11CE));
        f.pool.settleRewards(1);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(address(0xA11CE));
        f.pool.claimCommission();
    }

    function testRewardSettlementUsesPostSlashVolume() external {
        Fixture memory f = _fixture();
        _delegate(f, address(0xA11CE), 20000);
        vm.prank(f.operator);
        f.pool.reportSlash(11000);
        require(f.pool.effectiveStake() == 9000);
        require(f.pool.commissionBps() == 1000);
        f.token.mint(f.operator, 1000);
        vm.prank(f.operator);
        f.pool.settleRewards(1000);
        require(f.pool.pendingSlash() == 0);
        require(f.pool.totalStaked() == 9900);
        require(f.pool.accruedCommission() == 100);
        require(f.token.balanceOf(f.sink) == 11000);
        require(f.token.balanceOf(address(f.pool)) == 10000);
    }
}
