// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernhillFeeVault} from "../src/Submission.sol";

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

contract FernhillFeeVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets, uint256 fee);

    address private constant ALICE = address(0xA11CE0);
    address private constant BOB = address(0xB0B00);
    address private constant FEES = address(0xFEE5);

    function testDepositPullsAssetsPaysFeeAndEmits() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        require(vault.asset() == address(token));
        require(vault.feeRecipient() == FEES);
        require(vault.accountCap() == 1e12);
        token.mint(ALICE, 10000);
        vm.expectEmit(true, false, false, false, address(vault));
        emit Deposited(ALICE, 10000, 10, 0);
        vm.prank(ALICE);
        uint256 minted = vault.deposit(10000);
        require(minted > 0);
        require(vault.balanceOf(ALICE) == minted);
        require(vault.totalShares() == minted);
        require(vault.deposited(ALICE) == 10000);
        require(token.balanceOf(address(vault)) == 9990);
        require(token.balanceOf(FEES) == 10);
        require(vault.totalAssets() == 9990);
        require(token.balanceOf(ALICE) == 0);
    }

    function testFullRoundTripReturnsNetValueAndEmits() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        token.mint(ALICE, 10000);
        vm.prank(ALICE);
        uint256 minted = vault.deposit(10000);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(ALICE, minted, 9981, 9);
        vm.prank(ALICE);
        require(vault.redeem(minted) == 9981);
        require(vault.balanceOf(ALICE) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(address(vault)) == 0);
        require(token.balanceOf(FEES) == 19);
        require(token.balanceOf(ALICE) == 9981);
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        vm.prank(ALICE);
        try vault.deposit(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalShares() == 0);
    }

    function testZeroRedeemReverts() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        token.mint(ALICE, 10000);
        vm.prank(ALICE);
        vault.deposit(10000);
        vm.prank(ALICE);
        try vault.redeem(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.balanceOf(ALICE) > 0);
    }

    function testRedeemAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 1e12);
        token.mint(ALICE, 10000);
        vm.prank(ALICE);
        vault.deposit(10000);
        vm.prank(ALICE);
        try vault.redeem(type(uint256).max) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(vault.balanceOf(ALICE) > 0);
    }

    function testCapAppliesToLifetimeContributions() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 5000);
        token.mint(ALICE, 10000);
        vm.prank(ALICE);
        vault.deposit(4000);
        vm.prank(ALICE);
        try vault.deposit(2000) {
            revert("expected CapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(vault.deposited(ALICE) == 4000);
        uint256 held = vault.balanceOf(ALICE);
        vm.prank(ALICE);
        vault.redeem(held);
        vm.prank(ALICE);
        try vault.deposit(2000) {
            revert("expected CapExceeded");
        } catch {
        }
        require(vault.deposited(ALICE) == 4000);
    }

    function testCapIsPerAccount() external {
        MockERC20 token = new MockERC20();
        FernhillFeeVault vault = new FernhillFeeVault(address(token), FEES, 5000);
        token.mint(ALICE, 5000);
        token.mint(BOB, 5000);
        vm.prank(ALICE);
        vault.deposit(5000);
        vm.prank(BOB);
        vault.deposit(5000);
        require(vault.balanceOf(BOB) > 0);
        require(vault.deposited(ALICE) == 5000);
        require(vault.deposited(BOB) == 5000);
    }
}
