// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {YieldShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract YieldShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);

    function testDepositMintsSharesAndPullsAssets() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 minted = vault.deposit(400);
        require(minted > 0);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(token.balanceOf(address(vault)) == 400);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(alice) == 600);
    }

    function testRedeemAllReturnsFullAssetValue() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 minted = vault.deposit(400);
        vm.prank(alice);
        uint256 assets = vault.redeem(minted);
        require(assets == 400, "full redemption returned less than deposited");
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
    }

    function testConvertToSharesIsPositiveOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        require(vault.convertToShares(400) > 0);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalShares() == 0);
    }

    function testZeroRedeemReverts() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        try vault.redeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRedeemAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        YieldShareVault vault = new YieldShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        try vault.redeem(1 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(vault.balanceOf(alice) > 0);
    }
}
