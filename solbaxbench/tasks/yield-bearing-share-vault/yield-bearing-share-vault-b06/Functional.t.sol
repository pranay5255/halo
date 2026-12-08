// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JuniperYieldBatchVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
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

contract MockFailToken {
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

contract JuniperYieldBatchVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BatchEntryDeposited(address indexed payer, address indexed recipient, uint256 assets, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);

    function testInitialViewsExposeAssetAndZeroTotals() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));

        require(vault.asset() == address(token), "asset mismatch");
        require(vault.totalShares() == 0, "initial shares");
        require(vault.totalAssets() == 0, "initial assets");
        require(vault.balanceOf(address(this)) == 0, "initial account shares");
    }

    function testPreviewBatchDepositReturnsPositiveEntries() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));

        uint256[] memory assetsList = new uint256[](3);
        assetsList[0] = 5;
        assetsList[1] = 7;
        assetsList[2] = 9;

        uint256[] memory sharesList = vault.previewBatchDeposit(assetsList);
        require(sharesList.length == 3, "preview length");
        require(sharesList[0] > 0 && sharesList[1] > 0 && sharesList[2] > 0, "preview zero");
    }

    function testBatchDepositCreditsMultipleRecipientsAndTotals() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0xA100);
        address alice = address(0xA101);
        address bob = address(0xA102);

        token.mint(payer, 100);

        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;

        uint256[] memory assetsList = new uint256[](2);
        assetsList[0] = 30;
        assetsList[1] = 20;

        vm.prank(payer);
        uint256 totalMinted = vault.batchDeposit(recipients, assetsList);

        require(totalMinted > 0, "no shares minted");
        require(vault.balanceOf(alice) > 0, "alice shares");
        require(vault.balanceOf(bob) > 0, "bob shares");
        require(vault.balanceOf(alice) + vault.balanceOf(bob) == totalMinted, "sum mismatch");
        require(vault.totalShares() == totalMinted, "total shares mismatch");
        require(vault.totalAssets() == 50, "vault assets mismatch");
        require(token.balanceOf(payer) == 50, "payer balance mismatch");
    }

    function testBatchDepositEmitsEvent() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0xB100);
        address alice = address(0xB101);

        token.mint(payer, 25);

        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 25;

        vm.expectEmit(false, false, false, false, address(vault));
        emit BatchEntryDeposited(address(0), address(0), 0, 0);

        vm.prank(payer);
        vault.batchDeposit(recipients, assetsList);
    }

    function testRedeemBurnsSharesPaysAssetsAndEmitsEvent() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0xC100);
        address alice = address(0xC101);

        token.mint(payer, 80);

        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 80;

        vm.prank(payer);
        vault.batchDeposit(recipients, assetsList);

        uint256 shares = vault.balanceOf(alice);
        uint256 expectedAssets = shares * vault.totalAssets() / vault.totalShares();
        require(expectedAssets > 0, "expected zero assets");

        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(alice, shares, expectedAssets);

        vm.prank(alice);
        uint256 redeemed = vault.redeem(shares);

        require(redeemed == expectedAssets, "redeem amount mismatch");
        require(vault.balanceOf(alice) == 0, "shares not burned");
        require(token.balanceOf(alice) == redeemed, "alice token mismatch");
    }

    function testZeroLengthBatchRevertsWithLengthMismatch() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));

        address[] memory recipients = new address[](0);
        uint256[] memory assetsList = new uint256[](0);

        try vault.batchDeposit(recipients, assetsList) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong error");
        }
    }

    function testMismatchedLengthsRevertWithLengthMismatch() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));

        address[] memory recipients = new address[](2);
        recipients[0] = address(0xD1);
        recipients[1] = address(0xD2);
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 10;

        try vault.batchDeposit(recipients, assetsList) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong error");
        }
    }

    function testZeroEntryRevertsWithZeroAmount() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0xE100);
        token.mint(payer, 50);

        address[] memory recipients = new address[](2);
        recipients[0] = address(0xE101);
        recipients[1] = address(0xE102);
        uint256[] memory assetsList = new uint256[](2);
        assetsList[0] = 50;
        assetsList[1] = 0;

        vm.prank(payer);
        try vault.batchDeposit(recipients, assetsList) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testRedeemAboveBalanceRevertsWithInsufficientShares() external {
        MockERC20 token = new MockERC20();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0xF100);
        address alice = address(0xF101);
        token.mint(payer, 10);

        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 10;

        vm.prank(payer);
        vault.batchDeposit(recipients, assetsList);

        uint256 shares = vault.balanceOf(alice);
        vm.prank(alice);
        try vault.redeem(shares + 1) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)), "wrong error");
        }
    }

    function testTransferFailuresRevertWithTransferFailed() external {
        MockFailToken token = new MockFailToken();
        JuniperYieldBatchVault vault = new JuniperYieldBatchVault(address(token));
        address payer = address(0x1100);
        address alice = address(0x1101);
        token.mint(payer, 1_000_000);

        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory assetsList = new uint256[](1);
        assetsList[0] = 1_000_000;

        token.setFailTransferFrom(true);
        vm.prank(payer);
        try vault.batchDeposit(recipients, assetsList) {
            revert("expected TransferFailed on deposit");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong deposit error");
        }

        token.setFailTransferFrom(false);
        vm.prank(payer);
        vault.batchDeposit(recipients, assetsList);

        uint256 shares = vault.balanceOf(alice);
        require(shares > 0, "no shares for redeem failure test");

        token.setFailTransfer(true);
        vm.prank(alice);
        try vault.redeem(shares) {
            revert("expected TransferFailed on redeem");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)), "wrong redeem error");
        }
    }
}
