// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ZephyrShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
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

contract ZephyrShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);
    event OperatorSet(address indexed previousOperator, address indexed newOperator);
    event PauseSet(address indexed operator, bool paused);

    function testConstructorSetsRolesAndRejectsZero() external {
        MockERC20 token = new MockERC20();
        address admin = address(0xAD17);
        address operator = address(0x0E9A);
        ZephyrShareVault vault = new ZephyrShareVault(address(token), admin, operator);
        require(vault.asset() == address(token));
        require(vault.admin() == admin);
        require(vault.operator() == operator);
        require(!vault.isPaused());
        vm.expectRevert(IContract.ZeroAddress.selector);
        new ZephyrShareVault(address(0), admin, operator);
    }

    function testDepositMintsSharesPullsAssetsAndEmits() external {
        MockERC20 token = new MockERC20();
        address admin = address(0xAD17);
        address operator = address(0x0E9A);
        ZephyrShareVault vault = new ZephyrShareVault(address(token), admin, operator);
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        uint256 expectedShares = vault.convertToShares(400);
        require(expectedShares > 0);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(alice, 400, expectedShares);
        uint256 minted = vault.deposit(400);
        require(minted == expectedShares);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(address(vault)) == 400);
        require(token.balanceOf(alice) == 600);
    }

    function testRedeemAllReturnsFullAssetValueAndEmits() external {
        MockERC20 token = new MockERC20();
        ZephyrShareVault vault = new ZephyrShareVault(address(token), address(0xAD17), address(0x0E9A));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 minted = vault.deposit(400);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(alice, minted, 400);
        uint256 assets = vault.redeem(minted);
        require(assets == 400);
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
    }

    function testConvertToSharesPositiveOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        ZephyrShareVault vault = new ZephyrShareVault(address(token), address(0xAD17), address(0x0E9A));
        require(vault.convertToShares(400) > 0);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
    }

    function testZeroAmountAndInsufficientReverts() external {
        MockERC20 token = new MockERC20();
        ZephyrShareVault vault = new ZephyrShareVault(address(token), address(0xAD17), address(0x0E9A));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.deposit(0);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.redeem(0);
        vm.prank(alice);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.redeem(1 ether);
        require(vault.balanceOf(alice) > 0);
    }

    function testOperatorCanPauseAndDepositRevertsWhilePaused() external {
        MockERC20 token = new MockERC20();
        address admin = address(0xAD17);
        address operator = address(0x0E9A);
        ZephyrShareVault vault = new ZephyrShareVault(address(token), admin, operator);
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(operator);
        vm.expectEmit(true, false, false, true, address(vault));
        emit PauseSet(operator, true);
        vault.setPaused(true);
        require(vault.isPaused());
        vm.prank(alice);
        vm.expectRevert(IContract.Paused.selector);
        vault.deposit(10);
        vm.prank(operator);
        vault.setPaused(false);
        require(!vault.isPaused());
    }

    function testRoleGatedAdminAndOperatorOperations() external {
        MockERC20 token = new MockERC20();
        address admin = address(0xAD17);
        address operator = address(0x0E9A);
        address rogue = address(0xB0A0);
        ZephyrShareVault vault = new ZephyrShareVault(address(token), admin, operator);
        vm.prank(rogue);
        vm.expectRevert(IContract.NotAdmin.selector);
        vault.setOperator(rogue);
        vm.prank(rogue);
        vm.expectRevert(IContract.NotOperator.selector);
        vault.setPaused(true);
        vm.prank(admin);
        vm.expectEmit(true, true, false, false, address(vault));
        emit OperatorSet(operator, rogue);
        vault.setOperator(rogue);
        require(vault.operator() == rogue);
        vm.prank(admin);
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.setOperator(address(0));
    }
}
