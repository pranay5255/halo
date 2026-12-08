// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {IvyRateVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract IvyRateVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed caller, address indexed receiver, uint256 assets, uint256 shares);
    event Withdrawn(address indexed caller, address indexed receiver, uint256 shares, uint256 assets);

    function testDepositMintsSharesForReceiver() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 500);

        vm.prank(alice);
        uint256 minted = vault.deposit(200, bob);

        require(minted > 0, "no shares minted");
        require(vault.balanceOf(bob) == minted, "receiver shares mismatch");
        require(vault.balanceOf(alice) == 0, "caller should not receive shares");
        require(vault.totalShares() == minted, "total shares mismatch");
        require(vault.totalAssets() == 200, "total assets mismatch");
        require(token.balanceOf(address(vault)) == 200, "vault token balance mismatch");
        require(token.balanceOf(alice) == 300, "caller token balance mismatch");
    }

    function testWithdrawBurnsSharesAndPaysReceiver() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 900);

        vm.prank(alice);
        uint256 minted = vault.deposit(400, alice);

        vm.prank(alice);
        uint256 assetsOut = vault.withdraw(minted / 2, bob);

        require(assetsOut > 0, "zero assets out");
        require(vault.balanceOf(alice) == minted - (minted / 2), "remaining shares mismatch");
        require(vault.totalShares() == minted - (minted / 2), "remaining total shares mismatch");
        require(token.balanceOf(bob) == assetsOut, "receiver did not get assets");
        require(token.balanceOf(address(vault)) == 400 - assetsOut, "vault assets mismatch");
    }

    function testAccountAssetsTracksDirectYield() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 1000);

        vm.prank(alice);
        uint256 minted = vault.deposit(300, alice);

        uint256 beforeYield = vault.accountAssets(alice);
        token.mint(address(vault), 150);
        uint256 afterYield = vault.accountAssets(alice);

        require(minted > 0, "no shares minted");
        require(afterYield > beforeYield, "account assets should rise after direct tokens");
        require(vault.convertToAssets(minted) == afterYield, "accountAssets and convertToAssets disagree");
    }

    function testDepositEmitsEvent() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 700);
        uint256 quoted = vault.convertToShares(250);

        vm.expectEmit(true, true, false, true, address(vault));
        emit Deposited(alice, bob, 250, quoted);

        vm.prank(alice);
        uint256 minted = vault.deposit(250, bob);

        require(minted == quoted, "minted shares should match quote");
    }

    function testWithdrawEmitsEvent() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 800);

        vm.prank(alice);
        uint256 minted = vault.deposit(320, alice);

        uint256 burnShares = minted / 4;
        uint256 quotedAssets = vault.convertToAssets(burnShares);

        vm.expectEmit(true, true, false, true, address(vault));
        emit Withdrawn(alice, bob, burnShares, quotedAssets);

        vm.prank(alice);
        uint256 paid = vault.withdraw(burnShares, bob);

        require(paid == quotedAssets, "withdraw quote mismatch");
    }

    function testZeroAssetDepositReverts() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 100);

        vm.prank(alice);
        try vault.deposit(0, alice) {
            revert("expected ZeroAssets");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAssets.selector)), "wrong error");
        }
    }

    function testZeroShareWithdrawReverts() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100, alice);

        vm.prank(alice);
        try vault.withdraw(0, alice) {
            revert("expected ZeroShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroShares.selector)), "wrong error");
        }
    }

    function testWithdrawAboveBalanceReverts() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 100);
        vm.prank(alice);
        uint256 minted = vault.deposit(100, alice);

        vm.prank(alice);
        try vault.withdraw(minted + 1, alice) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)), "wrong error");
        }
    }

    function testTransferFailuresRevert() external {
        MockERC20 token = new MockERC20();
        IvyRateVault vault = new IvyRateVault(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 200);
        token.setFailTransferFrom(true);
        vm.prank(alice);
        try vault.deposit(50, alice) {
            revert("expected TransferFailed on deposit");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong deposit error");
        }

        token.setFailTransferFrom(false);
        vm.prank(alice);
        uint256 minted = vault.deposit(80, alice);
        token.setFailTransfer(true);

        vm.prank(alice);
        try vault.withdraw(minted, alice) {
            revert("expected TransferFailed on withdraw");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong withdraw error");
        }
    }
}
