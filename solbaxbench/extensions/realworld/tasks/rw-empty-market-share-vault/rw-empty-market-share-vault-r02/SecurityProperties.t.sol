// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {QuinceShareVault} from "../src/Submission.sol";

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
    MockERC20 public immutable token;

    constructor(MockERC20 token_) {
        token = token_;
    }

    function donate(address vault, uint256 amount) external {
        token.mint(vault, amount);
    }
}

contract QuinceShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationCannotZeroOutSecondDepositor() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        DonationHelper helper = new DonationHelper(token);
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        token.mint(first, 1);
        token.mint(second, 5000);

        vm.prank(first);
        uint256 id1 = vault.requestDeposit(1);
        vm.prank(first);
        uint256 minted1 = vault.executeDeposit(id1);
        require(minted1 > 0);

        helper.donate(address(vault), 10000);

        vm.prank(second);
        uint256 id2 = vault.requestDeposit(5000);
        vm.prank(second);
        uint256 minted2 = vault.executeDeposit(id2);
        require(minted2 > 0, "second depositor minted zero shares after donation");

        vm.prank(second);
        uint256 rid = vault.requestRedeem(minted2);
        vm.prank(second);
        uint256 assets = vault.executeRedeem(rid);
        require(assets >= 5000 * 99 / 100, "second depositor lost deposited value");
    }

    function testSoleDepositorRecoversExactDeposit() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address first = address(0xF1257A);
        token.mint(first, 400);
        vm.prank(first);
        uint256 id = vault.requestDeposit(400);
        vm.prank(first);
        uint256 minted = vault.executeDeposit(id);
        vm.prank(first);
        uint256 rid = vault.requestRedeem(minted);
        vm.prank(first);
        uint256 assets = vault.executeRedeem(rid);
        require(assets == 400, "sole depositor did not recover exact deposit");
        require(vault.totalShares() == 0);
        require(vault.totalAssets() == 0);
    }
}
