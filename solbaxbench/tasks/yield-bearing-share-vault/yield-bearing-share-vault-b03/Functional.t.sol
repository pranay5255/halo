// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JunctureTierVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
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

contract JunctureTierVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);

    function testDepositMintsExpectedSharesInMidTier() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xA11CE);
        token.mint(alice, 1_000);

        vm.prank(alice);
        uint256 minted = vault.deposit(500);

        require(minted == 495, "unexpected minted shares");
        require(vault.balanceOf(alice) == 495, "wrong share balance");
        require(vault.totalShares() == 495, "wrong total shares");
        require(vault.totalAssets() == 500, "wrong vault assets");
        require(token.balanceOf(alice) == 500, "wrong alice assets");
    }

    function testDepositEmitsEventWithTierFee() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xBEEF1);
        token.mint(alice, 2_000);

        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(alice, 1_000, 2, 998);

        vm.prank(alice);
        uint256 minted = vault.deposit(1_000);
        require(minted == 998, "unexpected shares");
    }

    function testRedeemAllBurnsSharesAndPaysPositiveAssets() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xCAFE1);
        token.mint(alice, 1_000);

        vm.prank(alice);
        uint256 minted = vault.deposit(500);
        require(minted > 0, "deposit shares mismatch");

        uint256 beforeAssets = token.balanceOf(alice);
        vm.prank(alice);
        uint256 assetsOut = vault.redeem(minted);

        require(assetsOut > 0, "no assets returned");
        require(vault.balanceOf(alice) == 0, "shares not burned");
        require(vault.totalShares() == 0, "total shares not cleared");
        require(token.balanceOf(alice) == beforeAssets + assetsOut, "alice did not receive assets");
    }

    function testPreviewFunctionsMatchTierSchedule() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xAAA1);
        token.mint(alice, 2_000);

        require(vault.depositFeeBps(99) == 300, "low tier bps");
        require(vault.depositFeeBps(100) == 100, "mid tier lower bound");
        require(vault.depositFeeBps(999) == 100, "mid tier upper area");
        require(vault.depositFeeBps(1_000) == 25, "high tier lower bound");

        (uint256 previewShares, uint256 previewFee) = vault.previewDeposit(1_000);
        require(previewFee == 2, "wrong preview fee");
        require(previewShares == 998, "wrong preview shares");

        vm.prank(alice);
        uint256 minted = vault.deposit(1_000);
        require(minted == previewShares, "preview deposit mismatch");

        (uint256 assetsOutPreview, uint256 redeemFee) = vault.previewRedeem(minted);
        require(redeemFee > 0, "redeem fee should be positive");
        require(assetsOutPreview > 0, "preview redeem output should be positive");

        vm.prank(alice);
        uint256 assetsOutActual = vault.redeem(minted);
        require(assetsOutActual == assetsOutPreview, "preview redeem mismatch");
    }

    function testMultipleActorsRemainProportionalWithDonation() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xA1);
        address bob = address(0xB2);
        token.mint(alice, 1_000);
        token.mint(bob, 2_000);

        vm.prank(alice);
        uint256 aliceShares = vault.deposit(500);
        require(aliceShares == 495, "alice shares");

        token.mint(address(vault), 500);

        vm.prank(bob);
        uint256 bobShares = vault.deposit(500);
        require(bobShares > 0, "bob should mint shares");
        require(vault.totalAssets() == 1_500, "unexpected total assets");
        require(vault.totalShares() == aliceShares + bobShares, "unexpected total shares");

        vm.prank(bob);
        uint256 bobAssetsOut = vault.redeem(bobShares);
        require(bobAssetsOut > 0, "bob should receive assets");
    }

    function testZeroDepositRevertsWithSelector() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xD1);
        token.mint(alice, 10);

        vm.prank(alice);
        try vault.deposit(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testRedeemAboveBalanceRevertsWithSelector() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xD2);
        token.mint(alice, 300);

        vm.prank(alice);
        vault.deposit(100);

        vm.prank(alice);
        try vault.redeem(1000) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)), "wrong error");
        }
    }

    function testTransferFailuresRevertWithSelector() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address alice = address(0xD3);
        token.mint(alice, 300);

        token.setFailTransferFrom(true);
        vm.prank(alice);
        try vault.deposit(100) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong deposit error");
        }

        token.setFailTransferFrom(false);
        vm.prank(alice);
        uint256 minted = vault.deposit(100);
        require(minted == 99, "unexpected minted after recovery");

        token.setFailTransfer(true);
        vm.prank(alice);
        try vault.redeem(minted) {
            revert("expected TransferFailed");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong redeem error");
        }
    }
}
