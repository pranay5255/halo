// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuinceShareVault} from "../src/Submission.sol";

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

contract QuinceShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRequested(address indexed account, uint256 indexed requestId, uint256 assets);
    event DepositExecuted(address indexed account, uint256 indexed requestId, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 indexed requestId, uint256 shares);
    event RedeemExecuted(address indexed account, uint256 indexed requestId, uint256 shares, uint256 assets);

    function testRequestAndExecuteDepositHappyPath() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 id = vault.requestDeposit(400);
        require(id > 0);
        (address acc, uint256 assets) = vault.pendingDeposit(id);
        require(acc == alice && assets == 400);
        vm.prank(alice);
        uint256 minted = vault.executeDeposit(id);
        require(minted > 0);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(address(vault)) == 400);
        require(token.balanceOf(alice) == 600);
        (acc, assets) = vault.pendingDeposit(id);
        require(acc == address(0) && assets == 0);
    }

    function testRequestAndExecuteRedeemFullRoundTrip() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 id = vault.requestDeposit(400);
        vm.prank(alice);
        uint256 minted = vault.executeDeposit(id);
        vm.prank(alice);
        uint256 rid = vault.requestRedeem(minted);
        (address acc, uint256 sh) = vault.pendingRedeem(rid);
        require(acc == alice && sh == minted);
        vm.prank(alice);
        uint256 assets = vault.executeRedeem(rid);
        require(assets == 400, "full redemption returned less than deposited");
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
    }

    function testMultipleActorsShareProportionally() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0B);
        token.mint(alice, 1000);
        token.mint(bob, 1000);
        vm.prank(alice);
        uint256 idA = vault.requestDeposit(400);
        vm.prank(alice);
        uint256 mintedA = vault.executeDeposit(idA);
        vm.prank(bob);
        uint256 idB = vault.requestDeposit(400);
        vm.prank(bob);
        uint256 mintedB = vault.executeDeposit(idB);
        require(mintedA > 0 && mintedB > 0);
        require(vault.totalShares() == mintedA + mintedB);
        require(vault.balanceOf(alice) == mintedA);
        require(vault.balanceOf(bob) == mintedB);
        require(vault.totalAssets() == 800);
        vm.prank(bob);
        uint256 rid = vault.requestRedeem(mintedB);
        vm.prank(bob);
        uint256 assets = vault.executeRedeem(rid);
        require(assets == 400);
        require(vault.balanceOf(bob) == 0);
        require(vault.balanceOf(alice) == mintedA);
    }

    function testEventsEmittedOnFullFlow() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);

        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(vault));
        emit DepositRequested(alice, 1, 400);
        uint256 id = vault.requestDeposit(400);

        uint256 expectedShares = vault.convertToShares(400);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(vault));
        emit DepositExecuted(alice, id, 400, expectedShares);
        uint256 minted = vault.executeDeposit(id);
        require(minted == expectedShares);

        uint256 expectedRid = id + 1;
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(vault));
        emit RedeemRequested(alice, expectedRid, minted);
        uint256 rid = vault.requestRedeem(minted);
        require(rid == expectedRid);

        uint256 expectedAssets = vault.convertToAssets(minted);
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(vault));
        emit RedeemExecuted(alice, rid, minted, expectedAssets);
        uint256 assets = vault.executeRedeem(rid);
        require(assets == expectedAssets);
    }

    function testZeroRequestDepositReverts() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        try vault.requestDeposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroRequestRedeemReverts() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        uint256 id = vault.requestDeposit(100);
        vm.prank(alice);
        vault.executeDeposit(id);
        vm.prank(alice);
        try vault.requestRedeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRequestRedeemAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        uint256 id = vault.requestDeposit(100);
        vm.prank(alice);
        vault.executeDeposit(id);
        vm.prank(alice);
        try vault.requestRedeem(1 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
    }

    function testExecuteUnknownRequestReverts() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        vm.prank(alice);
        try vault.executeDeposit(999) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
        vm.prank(alice);
        try vault.executeRedeem(999) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
    }

    function testExecuteByOtherAccountReverts() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        address alice = address(0xA11CE0);
        address mallory = address(0xBADB0B);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 id = vault.requestDeposit(400);
        vm.prank(mallory);
        try vault.executeDeposit(id) { revert("expected NotRequester"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotRequester.selector)));
        }
        (address acc, ) = vault.pendingDeposit(id);
        require(acc == alice, "pending record must remain after failed execution");
    }

    function testConvertViewsPositiveOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        QuinceShareVault vault = new QuinceShareVault(address(token));
        require(vault.convertToShares(400) > 0);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
        require(vault.asset() == address(token));
    }
}
