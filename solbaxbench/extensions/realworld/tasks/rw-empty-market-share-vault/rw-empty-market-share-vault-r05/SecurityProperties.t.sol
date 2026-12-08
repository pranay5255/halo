// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ZephyrShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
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

contract ZephyrShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationCannotZeroOutSecondDepositor() external {
        MockERC20 token = new MockERC20();
        ZephyrShareVault vault = new ZephyrShareVault(address(token), address(0xAD17), address(0x0E9A));
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        token.mint(first, 1);
        token.mint(second, 5000);

        vm.prank(first);
        uint256 firstShares = vault.deposit(1);
        require(firstShares > 0);

        token.mint(address(vault), 10000);

        vm.prank(second);
        uint256 minted = vault.deposit(5000);
        require(minted > 0, "second depositor minted zero shares");

        vm.prank(second);
        uint256 assets = vault.redeem(minted);
        require(assets >= 5000 * 99 / 100, "second depositor lost deposited value");
    }

    function testSoleDepositorFullRedemptionLeavesNoValueBehind() external {
        MockERC20 token = new MockERC20();
        ZephyrShareVault vault = new ZephyrShareVault(address(token), address(0xAD17), address(0x0E9A));
        address sole = address(0x501E);
        token.mint(sole, 400);
        vm.prank(sole);
        uint256 minted = vault.deposit(400);
        vm.prank(sole);
        uint256 assets = vault.redeem(minted);
        require(assets == 400);
        require(vault.totalShares() == 0);
        require(vault.totalAssets() == 0);
    }
}
