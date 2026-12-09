// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {FernhillFeeVault} from "../src/Submission.sol";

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

contract FernhillFeeVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant FIRST = address(0xF1257A);
    address private constant SECOND = address(0x5EC0D);
    address private constant FEES = address(0xFEE5);

    function testEmptyVaultMintsAtOffsetRate() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        require(vault.convertToShares(400) > 0);
        token.mint(FIRST, 1);
        vm.prank(FIRST);
        uint256 minted = vault.deposit(1);
        require(minted >= 1000000, "share price starts above the offset rate");
    }

    function testDirectDonationCannotZeroOutLaterDepositor() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        token.mint(FIRST, 1);
        token.mint(SECOND, 5000);
        vm.prank(FIRST);
        vault.deposit(1);
        token.mint(address(vault), 10000);
        vm.prank(SECOND);
        uint256 minted = vault.deposit(5000);
        require(minted > 0, "second depositor received no shares");
        vm.prank(SECOND);
        require(vault.redeem(minted) >= 4950, "second depositor lost deposited value");
    }

    function testSmallContributionAfterDonationStillMintsShares() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        token.mint(FIRST, 1);
        token.mint(SECOND, 100);
        vm.prank(FIRST);
        vault.deposit(1);
        token.mint(address(vault), 10000);
        vm.prank(SECOND);
        uint256 minted = vault.deposit(100);
        require(minted > 0, "small contribution minted no shares");
        vm.prank(SECOND);
        require(vault.redeem(minted) >= 99, "small contributor lost deposited value");
    }
}
