// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {NectarTierShareVault} from "../src/Submission.sol";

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

contract DonationHelper {
    function donate(address token, address vault, uint256 amount) external {
        MockERC20(token).mint(vault, amount);
    }
}

contract NectarTierShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationCannotDiluteSecondDepositor() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        token.mint(first, 1);
        token.mint(second, 500);

        vm.prank(first);
        uint256 mintedFirst = vault.deposit(1);
        require(mintedFirst > 0, "first depositor minted zero shares");

        DonationHelper helper = new DonationHelper();
        helper.donate(address(token), address(vault), 10000);

        vm.prank(second);
        uint256 minted = vault.deposit(500);
        require(minted > 0, "second depositor minted zero shares after direct donation");

        vm.prank(second);
        uint256 assets = vault.redeem(minted);
        require(assets >= 500 * 98 / 100, "second depositor lost more than 2 percent of deposited value");
    }

    function testSoleDepositorFullRedemptionLeavesNoValueBehind() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address solo = address(0x501C0);
        token.mint(solo, 400);
        vm.prank(solo);
        uint256 minted = vault.deposit(400);
        vm.prank(solo);
        uint256 assets = vault.redeem(minted);
        require(assets == 400, "sole depositor full redemption must return exact deposit");
        require(vault.totalShares() == 0);
        require(vault.totalAssets() == 0);
    }
}
