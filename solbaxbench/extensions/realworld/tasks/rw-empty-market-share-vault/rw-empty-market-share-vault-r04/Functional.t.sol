// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TimberlineShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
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

contract TimberlineShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 shares, uint256 unlockTime);
    event RedeemExecuted(address indexed account, uint256 shares, uint256 assets);
    event RedeemCancelled(address indexed account, uint256 shares);

    function testDepositMintsSharesAndPullsAssets() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(alice, 400, vault.convertToShares(400));
        vm.prank(alice);
        uint256 minted = vault.deposit(400);
        require(minted > 0);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(token.balanceOf(address(vault)) == 400);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(alice) == 600);
        require(vault.asset() == address(token));
        require(vault.redeemDelay() == 1 days);
    }

    function testFullRedeemFlowReturnsDepositedAssets() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 minted = vault.deposit(400);

        vm.expectEmit(true, false, false, true, address(vault));
        emit RedeemRequested(alice, minted, block.timestamp + 1 days);
        vm.prank(alice);
        uint256 unlockTime = vault.requestRedeem(minted);
        require(unlockTime == block.timestamp + 1 days);
        (uint256 pShares, uint256 pUnlock) = vault.pendingRedeem(alice);
        require(pShares == minted && pUnlock == unlockTime);
        require(vault.balanceOf(alice) == minted, "requested shares must remain in balance");

        vm.warp(unlockTime + 1);
        vm.expectEmit(true, false, false, true, address(vault));
        emit RedeemExecuted(alice, minted, 400);
        vm.prank(alice);
        uint256 assets = vault.executeRedeem();
        require(assets == 400, "full redemption returned less than deposited");
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
        (pShares, pUnlock) = vault.pendingRedeem(alice);
        require(pShares == 0 && pUnlock == 0);
    }

    function testExecuteBeforeDelayReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        uint256 minted = vault.deposit(100);
        vm.prank(alice);
        vault.requestRedeem(minted);
        vm.prank(alice);
        vm.expectRevert(IContract.DelayNotElapsed.selector);
        vault.executeRedeem();
        require(vault.balanceOf(alice) == minted);
    }

    function testCancelRedeemClearsRequest() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        uint256 minted = vault.deposit(100);
        vm.prank(alice);
        vault.requestRedeem(minted);
        vm.expectEmit(true, false, false, true, address(vault));
        emit RedeemCancelled(alice, minted);
        vm.prank(alice);
        vault.cancelRedeem();
        (uint256 pShares, ) = vault.pendingRedeem(alice);
        require(pShares == 0);
        vm.prank(alice);
        vm.expectRevert(IContract.NoPendingRequest.selector);
        vault.executeRedeem();
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.deposit(0);
        require(vault.totalShares() == 0);
    }

    function testZeroRequestReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.requestRedeem(0);
    }

    function testRequestAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.requestRedeem(1 ether);
        require(vault.balanceOf(alice) > 0);
    }

    function testSecondRequestWhilePendingReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        uint256 minted = vault.deposit(100);
        vm.prank(alice);
        vault.requestRedeem(minted);
        vm.prank(alice);
        vm.expectRevert(IContract.RequestAlreadyPending.selector);
        vault.requestRedeem(1);
    }

    function testExecuteWithoutRequestReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        vm.expectRevert(IContract.NoPendingRequest.selector);
        vault.executeRedeem();
    }

    function testCancelWithoutRequestReverts() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        vm.expectRevert(IContract.NoPendingRequest.selector);
        vault.cancelRedeem();
    }

    function testConvertToSharesPositiveOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        require(vault.convertToShares(400) > 0);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
    }

    function testMultipleDepositorsGetProportionalShares() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0B0);
        token.mint(alice, 1000);
        token.mint(bob, 1000);
        vm.prank(alice);
        uint256 aShares = vault.deposit(400);
        vm.prank(bob);
        uint256 bShares = vault.deposit(400);
        require(aShares == bShares, "equal deposits at same rate must mint equal shares");
        require(vault.totalShares() == aShares + bShares);
        require(vault.totalAssets() == 800);
        require(vault.convertToAssets(aShares) >= 399, "share value must track deposited assets");
    }
}
