// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HazelShareVault} from "../src/Submission.sol";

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

contract HazelShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRequested(address indexed account, uint256 assets);
    event DepositExecuted(address indexed account, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 shares);
    event RedeemExecuted(address indexed account, uint256 shares, uint256 assets);

    function testRequestThenExecuteDeposit() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        vault.requestDeposit(400);
        require(vault.pendingDepositOf(alice) == 400);
        require(vault.pendingRedeemOf(alice) == 0);
        vm.prank(alice);
        uint256 minted = vault.executeDeposit();
        require(minted == 400, "first deposit should mint 1:1 shares");
        require(vault.pendingDepositOf(alice) == 0);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(token.balanceOf(address(vault)) == 400);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(alice) == 600);
    }

    function testRequestThenExecuteRedeemReturnsFullValue() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        vault.requestDeposit(400);
        vm.prank(alice);
        uint256 minted = vault.executeDeposit();
        vm.prank(alice);
        vault.requestRedeem(minted);
        require(vault.pendingRedeemOf(alice) == minted);
        vm.prank(alice);
        uint256 assets = vault.executeRedeem();
        require(assets == 400, "full redemption returned less than deposited");
        require(vault.pendingRedeemOf(alice) == 0);
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
    }

    function testMultipleActorsShareProportionally() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0B0);
        token.mint(alice, 1000);
        token.mint(bob, 1000);
        vm.prank(alice);
        vault.requestDeposit(300);
        vm.prank(alice);
        uint256 aliceShares = vault.executeDeposit();
        vm.prank(bob);
        vault.requestDeposit(600);
        vm.prank(bob);
        uint256 bobShares = vault.executeDeposit();
        require(aliceShares == 300);
        require(bobShares == 600, "second deposit should mint at the same rate");
        require(vault.totalShares() == 900);
        require(vault.convertToAssets(aliceShares) == 300);
        require(vault.convertToAssets(bobShares) == 600);
    }

    function testEventsEmittedOnRequestAndExecute() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(vault));
        emit DepositRequested(alice, 250);
        vault.requestDeposit(250);
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(vault));
        emit DepositExecuted(alice, 250, 250);
        vault.executeDeposit();
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(vault));
        emit RedeemRequested(alice, 250);
        vault.requestRedeem(250);
        vm.prank(alice);
        vm.expectEmit(true, true, true, true, address(vault));
        emit RedeemExecuted(alice, 250, 250);
        vault.executeRedeem();
    }

    function testZeroRequestDepositReverts() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        try vault.requestDeposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.pendingDepositOf(alice) == 0);
    }

    function testZeroRequestRedeemReverts() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.requestDeposit(100);
        vm.prank(alice);
        vault.executeDeposit();
        vm.prank(alice);
        try vault.requestRedeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testExecuteWithoutPendingRequestReverts() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        try vault.executeDeposit() { revert("expected NoPendingDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingDeposit.selector)));
        }
        vm.prank(alice);
        try vault.executeRedeem() { revert("expected NoPendingRedeem"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingRedeem.selector)));
        }
    }

    function testSecondRequestWhilePendingReverts() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        vault.requestDeposit(100);
        vm.prank(alice);
        try vault.requestDeposit(50) { revert("expected PendingRequestExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingRequestExists.selector)));
        }
        require(vault.pendingDepositOf(alice) == 100);

        vm.prank(alice);
        vault.executeDeposit();
        vm.prank(alice);
        vault.requestRedeem(50);
        vm.prank(alice);
        try vault.requestRedeem(60) { revert("expected PendingRequestExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingRequestExists.selector)));
        }
        vm.prank(alice);
        try vault.requestDeposit(25) { revert("expected PendingRequestExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingRequestExists.selector)));
        }
        require(vault.pendingRedeemOf(alice) == 50);
        require(vault.pendingDepositOf(alice) == 0);
    }

    function testRedeemAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.requestDeposit(100);
        vm.prank(alice);
        vault.executeDeposit();
        vm.prank(alice);
        try vault.requestRedeem(1 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(vault.balanceOf(alice) == 100);
    }

    function testConvertViewsOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        require(vault.convertToShares(400) == 400);
        require(vault.convertToShares(1) == 1);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
        require(vault.asset() == address(token));
    }
}
