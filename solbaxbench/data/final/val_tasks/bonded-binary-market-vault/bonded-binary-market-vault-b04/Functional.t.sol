// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrinepoolOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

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

contract BrinepoolOutcomeVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed account, uint8 indexed outcome, uint256 amount);
    event Settled(uint8 indexed winningOutcome, uint256 winningPool, uint256 losingPool);
    event RedeemRequested(address indexed account, uint256 shares, uint256 payout);
    event RedeemExecuted(address indexed account, uint256 payout);

    function _market() private returns (BrinepoolOutcomeVault vault, MockToken token) {
        vm.warp(1_000_000);
        token = new MockToken();
        vault = new BrinepoolOutcomeVault(address(token), 1 days);
        token.mint(address(this), 1000);
        token.approve(address(vault), type(uint256).max);
    }

    function testConstructorRecordsCollateralAndCloseTime() external {
        (BrinepoolOutcomeVault vault, MockToken token) = _market();
        require(vault.collateral() == address(token));
        require(vault.closeTime() == 1_000_000 + 1 days);
        require(!vault.settled());
        require(vault.winningOutcome() == 0);
        require(vault.poolOf(0) == 0 && vault.poolOf(1) == 0);
    }

    function testStakeRecordsOutcomePoolsAndEmits() external {
        (BrinepoolOutcomeVault vault, MockToken token) = _market();
        vm.expectEmit(true, true, false, true, address(vault));
        emit Staked(address(this), 1, 40);
        vault.stake(1, 40);
        vault.stake(0, 100);
        require(vault.stakeOf(0, address(this)) == 100);
        require(vault.stakeOf(1, address(this)) == 40);
        require(vault.poolOf(0) == 100 && vault.poolOf(1) == 40);
        require(token.balanceOf(address(vault)) == 140);
    }

    function testStakeRejectsClosedMarketAndBadArguments() external {
        (BrinepoolOutcomeVault vault, ) = _market();
        vm.expectRevert(IContract.InvalidOutcome.selector);
        vault.stake(2, 10);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.stake(0, 0);
        vm.warp(1_000_000 + 1 days);
        vm.expectRevert(IContract.NotOpen.selector);
        vault.stake(0, 10);
        require(vault.poolOf(0) == 0);
    }

    function testSettleRequiresCloseTimeAndStakes() external {
        (BrinepoolOutcomeVault vault, ) = _market();
        vm.expectRevert(IContract.NotClosed.selector);
        vault.settle();
        vm.warp(1_000_000 + 1 days);
        vm.expectRevert(IContract.NothingStaked.selector);
        vault.settle();
        vm.expectRevert(IContract.NotOpen.selector);
        vault.stake(1, 10);
    }

    function testSettlePicksTheLargerPoolAndEmits() external {
        (BrinepoolOutcomeVault vault, ) = _market();
        vault.stake(0, 100);
        vault.stake(1, 60);
        vm.warp(1_000_000 + 1 days);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Settled(0, 100, 60);
        vault.settle();
        require(vault.settled() && vault.winningOutcome() == 0);
        vm.expectRevert(IContract.AlreadySettled.selector);
        vault.settle();
    }

    function testRequestRedeemPaysTheWholePotProRata() external {
        (BrinepoolOutcomeVault vault, ) = _market();
        vault.stake(0, 100);
        vault.stake(1, 40);
        vm.warp(1_000_000 + 1 days);
        vault.settle();
        vm.expectEmit(true, false, false, true, address(vault));
        emit RedeemRequested(address(this), 40, 56);
        vault.requestRedeem(40);
        require(vault.stakeOf(0, address(this)) == 60);
        require(vault.pendingOf(address(this)) == 56);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.requestRedeem(61);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.requestRedeem(0);
    }

    function testExecuteRedeemPaysAndClearsCredit() external {
        (BrinepoolOutcomeVault vault, MockToken token) = _market();
        vault.stake(0, 100);
        vm.warp(1_000_000 + 1 days);
        vault.settle();
        vault.requestRedeem(100);
        require(vault.pendingOf(address(this)) == 100);
        uint256 before = token.balanceOf(address(this));
        vm.expectEmit(true, false, false, true, address(vault));
        emit RedeemExecuted(address(this), 100);
        vault.executeRedeem();
        require(token.balanceOf(address(this)) == before + 100);
        require(vault.pendingOf(address(this)) == 0);
        vm.expectRevert(IContract.NothingPending.selector);
        vault.executeRedeem();
    }

    function testRedeemRequiresSettlement() external {
        (BrinepoolOutcomeVault vault, ) = _market();
        vault.stake(0, 10);
        vm.expectRevert(IContract.NotSettled.selector);
        vault.requestRedeem(10);
        vm.expectRevert(IContract.NothingPending.selector);
        vault.executeRedeem();
    }
}
