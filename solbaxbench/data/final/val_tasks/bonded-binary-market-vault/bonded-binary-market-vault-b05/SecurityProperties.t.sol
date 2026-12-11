// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {QuartzOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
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

contract QuartzOutcomeVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOversizedFeeIsRejectedOrStoredExactly() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        MockToken token = new MockToken();
        uint256 raw = uint256(type(uint16).max) + 500;
        try vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 1 days), raw) {
            require(vault.feeBps() == raw, "fee value silently narrowed instead of rejected");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.FeeTooLarge.selector)),
                "an oversized fee must revert with FeeTooLarge"
            );
            require(!vault.configured(), "a rejected fee must leave the market unconfigured");
            require(vault.feeBps() == 0, "a rejected fee must leave the stored fee at zero");
            require(address(vault.asset()) == address(0), "a rejected fee must leave the asset unset");
            require(vault.closeTime() == 0, "a rejected fee must leave the close time unset");
        }
    }

    function testDepositsConserveValueWithFees() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        MockToken token = new MockToken();
        vault.setOperator(address(0x0EA07));
        vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 1 days), 300);
        address a = address(0xA11CE);
        address b = address(0xB0B);
        token.mint(a, 1000);
        token.mint(b, 2000);
        vm.prank(a);
        token.approve(address(vault), 1000);
        vm.prank(b);
        token.approve(address(vault), 2000);
        vm.prank(a);
        vault.deposit(1000, 0);
        vm.prank(b);
        vault.deposit(2000, 1);
        require(vault.pool() + vault.feesAccrued() == token.balanceOf(address(vault)), "value not conserved");
        require(vault.totalOutcome(0) + vault.totalOutcome(1) == vault.pool(), "outcome totals mismatch pool");
    }

    function testRedemptionNeverExceedsPool() external {
        QuartzOutcomeVault vault = new QuartzOutcomeVault();
        MockToken token = new MockToken();
        address operator = address(0x0EA07);
        vault.setOperator(operator);
        vault.configureMarket(IERC20(address(token)), uint64(block.timestamp + 1 days), 0);
        address a = address(0xA11CE);
        address b = address(0xB0B);
        token.mint(a, 500);
        token.mint(b, 500);
        vm.prank(a);
        token.approve(address(vault), 500);
        vm.prank(b);
        token.approve(address(vault), 500);
        vm.prank(a);
        vault.deposit(500, 1);
        vm.prank(b);
        vault.deposit(500, 1);
        vm.warp(block.timestamp + 2 days);
        vm.prank(operator);
        vault.finalize(1);
        uint256 poolBefore = vault.pool();
        vm.prank(a);
        vault.redeem();
        vm.prank(b);
        vault.redeem();
        require(vault.pool() == 0, "pool not fully distributed");
        require(token.balanceOf(address(vault)) == 0, "vault holds residual collateral");
        require(poolBefore == 1000, "pool changed unexpectedly");
    }
}
