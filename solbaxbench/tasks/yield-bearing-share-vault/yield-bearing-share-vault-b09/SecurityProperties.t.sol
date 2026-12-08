// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {IvyRateVault} from "../src/Submission.sol";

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

contract IvyRateVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDonationBeforeSecondDepositStillMintsShares() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address first = address(0xF1A57);
        address second = address(0x5EC0D);

        token.mint(first, 1);
        token.mint(second, 100);

        vm.prank(first);
        vault.deposit(1, first);

        token.mint(address(vault), 10_000);

        uint256 quoted = vault.convertToShares(100);
        require(quoted > 0, "second quote should stay positive");

        vm.prank(second);
        uint256 minted = vault.deposit(100, second);

        require(minted == quoted, "deposit should mint quoted shares");
        require(vault.balanceOf(second) == minted && minted > 0, "second depositor should receive shares");
    }

    function testSecondDepositorCanRecoverNearlyAllOfOwnDepositAfterDonation() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address first = address(0xF1A57);
        address second = address(0x5EC0D);
        address sink = address(0x5151);

        token.mint(first, 1);
        token.mint(second, 1_000);

        vm.prank(first);
        vault.deposit(1, first);

        token.mint(address(vault), 10_000);

        vm.prank(second);
        uint256 minted = vault.deposit(1_000, second);

        require(minted > 0, "second depositor minted zero shares");

        vm.prank(second);
        uint256 assetsOut = vault.withdraw(minted, sink);

        require(assetsOut >= 990, "second depositor should recover almost all deposited assets");
        require(token.balanceOf(sink) == assetsOut, "receiver balance mismatch");
    }

    function testDepositAfterLargeDonationDoesNotRevertWithZeroShares() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address seed = address(0x5EED);
        address later = address(0x1A73);

        token.mint(seed, 2);
        token.mint(later, 50);

        vm.prank(seed);
        vault.deposit(2, seed);

        token.mint(address(vault), 1_000_000);

        vm.prank(later);
        try vault.deposit(50, later) returns (uint256 minted) {
            require(minted > 0, "minted should be positive");
        } catch (bytes memory reason) {
            require(keccak256(reason) != keccak256(abi.encodeWithSelector(IContract.ZeroShares.selector)), "should not become zero-share deposit");
            revert("unexpected revert");
        }
    }
}
