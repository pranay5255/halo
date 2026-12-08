// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimberlineShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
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

contract RogueDonorHelper {
    function donate(address token, address vault, uint256 amount) external {
        MockERC20(token).mint(vault, amount);
    }
}

contract TimberlineShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationCannotDiluteSecondDepositor() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        RogueDonorHelper donor = new RogueDonorHelper();
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        token.mint(first, 1);
        token.mint(second, 5000);

        vm.prank(first);
        uint256 firstShares = vault.deposit(1);
        require(firstShares > 0);
        require(vault.balanceOf(first) == firstShares);
        require(vault.totalShares() == firstShares);
        require(token.balanceOf(address(vault)) == 1);

        donor.donate(address(token), address(vault), 10000);
        require(token.balanceOf(address(vault)) == 10001);

        vm.prank(second);
        uint256 minted = vault.deposit(5000);
        require(minted > 0, "second depositor minted zero shares");
        require(vault.balanceOf(second) == minted);
        require(vault.totalShares() == firstShares + minted);

        vm.prank(second);
        vault.requestRedeem(minted);
        (, uint256 unlockTime) = vault.pendingRedeem(second);
        vm.warp(unlockTime + 1);
        vm.prank(second);
        uint256 assets = vault.executeRedeem();
        require(assets >= 5000 * 99 / 100, "second depositor lost deposited value");
        require(vault.balanceOf(second) == 0);
    }

    function testSoleDepositorRecoversExactDepositAfterDonation() external {
        MockERC20 token = new MockERC20();
        TimberlineShareVault vault = new TimberlineShareVault(address(token));
        address sole = address(0x501E0);
        token.mint(sole, 400);
        vm.prank(sole);
        uint256 minted = vault.deposit(400);
        require(vault.balanceOf(sole) == minted);
        require(vault.totalShares() == minted);
        vm.prank(sole);
        vault.requestRedeem(minted);
        (, uint256 unlockTime) = vault.pendingRedeem(sole);
        vm.warp(unlockTime + 1);
        vm.prank(sole);
        uint256 assets = vault.executeRedeem();
        require(assets == 400, "sole depositor did not recover exact deposit");
        require(vault.totalShares() == 0);
        require(vault.totalAssets() == 0);
        require(token.balanceOf(sole) == 400);
    }
}
