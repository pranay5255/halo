// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MorrowRequestFeeVault} from "../src/Submission.sol";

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

contract MorrowRequestFeeVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant FEE_RECIPIENT = address(0xFEE5);

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);
    event RedeemExecuted(uint256 indexed requestId, address indexed account, uint256 assets);
    event FeesCollected(address indexed recipient, uint256 amount);

    function testDepositMintsSharesAndEmits() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 1000);
        uint256 expectedShares = _depositQuote(vault, 400);

        require(expectedShares > 0, "empty quote");
        require(vault.convertToShares(400) == expectedShares, "preview mismatch");
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(ALICE, 400, 0, expectedShares);
        vm.prank(ALICE);
        require(vault.deposit(400) == expectedShares, "deposit shares");

        require(vault.balanceOf(ALICE) == expectedShares);
        require(vault.totalShares() == expectedShares);
        require(vault.totalAssets() == 400);
        require(vault.accruedFees() == 0);
        require(vault.pendingAssets() == 0);
        require(token.balanceOf(address(vault)) == 400);
        require(token.balanceOf(ALICE) == 600);
    }

    function testZeroFeeFullRequestAndExecuteRoundTrip() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 1000);

        vm.prank(ALICE);
        vault.deposit(400);
        uint256 requestId = _request(vault, ALICE, vault.balanceOf(ALICE));

        require(requestId == 1, "first request id");
        require(vault.balanceOf(ALICE) == 0);
        require(vault.totalShares() == 0);
        require(vault.pendingAssets() == 400);
        require(vault.totalAssets() == 0);
        require(_requestNet(vault, requestId) == 400);

        vm.expectEmit(true, true, false, true, address(vault));
        emit RedeemExecuted(requestId, ALICE, 400);
        vm.prank(BOB);
        require(vault.executeRedeem(requestId) == 400, "payout");

        require(token.balanceOf(ALICE) == 1000);
        require(token.balanceOf(address(vault)) == 0);
        require(vault.pendingAssets() == 0);
        require(_requestExecuted(vault, requestId));
    }

    function testEntryExitFeesAndFeeCollection() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 1000, 1000);
        token.mint(ALICE, 1000);

        vm.prank(ALICE);
        vault.deposit(1000);
        require(vault.accruedFees() == 100, "entry fee");
        require(vault.totalAssets() == 900, "net backing");

        _request(vault, ALICE, vault.balanceOf(ALICE));
        require(vault.accruedFees() == 190, "exit fee");
        require(vault.pendingAssets() == 810);
        require(vault.totalAssets() == 0);

        vm.prank(BOB);
        require(vault.executeRedeem(1) == 810, "net redemption");
        vm.expectEmit(true, false, false, true, address(vault));
        emit FeesCollected(FEE_RECIPIENT, 190);
        vm.prank(FEE_RECIPIENT);
        require(vault.collectFees() == 190, "collected fees");

        require(token.balanceOf(ALICE) == 810);
        require(token.balanceOf(FEE_RECIPIENT) == 190);
        require(token.balanceOf(address(vault)) == 0);
        require(vault.accruedFees() == 0);
    }

    function testFeeCollectionPreservesRemainingShareQuote() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 1000);
        token.mint(ALICE, 1000);

        vm.prank(ALICE);
        vault.deposit(1000);
        _request(vault, ALICE, vault.balanceOf(ALICE) / 10);

        require(vault.accruedFees() == 10);
        require(vault.pendingAssets() == 90);
        require(vault.totalAssets() == 900);
        require(_netQuote(vault, vault.balanceOf(ALICE)) == 810, "quote before collection");

        vm.prank(FEE_RECIPIENT);
        require(vault.collectFees() == 10);
        require(vault.totalAssets() == 900, "backing after collection");
        require(_netQuote(vault, vault.balanceOf(ALICE)) == 810, "quote after collection");

        require(vault.executeRedeem(1) == 90);
        require(vault.totalAssets() == 900, "backing after execution");
        require(_netQuote(vault, vault.balanceOf(ALICE)) == 810, "quote after execution");
    }

    function testMultipleDepositorsAndRecordedPayout() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 400);
        token.mint(BOB, 600);

        vm.prank(ALICE);
        vault.deposit(400);
        vm.prank(BOB);
        vault.deposit(600);
        require(vault.totalAssets() == 1000);

        _request(vault, ALICE, vault.balanceOf(ALICE) / 2);
        require(vault.pendingAssets() == 200);
        require(vault.totalAssets() == 800);
        require(_requestNet(vault, 1) == 200);

        token.mint(address(vault), 1234);
        require(vault.totalAssets() == 2034);
        require(_requestNet(vault, 1) == 200, "recorded amount changed");

        vm.prank(BOB);
        require(vault.executeRedeem(1) == 200);
        require(token.balanceOf(ALICE) == 200);
        require(vault.pendingAssets() == 0);
        require(vault.totalAssets() == 2034);
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);

        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "selector");
        }
        require(vault.totalShares() == 0);
    }

    function testZeroRedeemRequestReverts() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 100);
        vm.prank(ALICE);
        vault.deposit(100);

        vm.prank(ALICE);
        try vault.requestRedeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "selector");
        }
        require(vault.totalShares() > 0);
    }

    function testRequestAboveBalanceReverts() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 100);
        vm.prank(ALICE);
        vault.deposit(100);
        uint256 shares = vault.balanceOf(ALICE);

        vm.prank(ALICE);
        try vault.requestRedeem(shares + 1) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)), "selector");
        }
        require(vault.pendingAssets() == 0);
    }

    function testUnknownRequestReverts() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);

        try vault.executeRedeem(1) { revert("expected RequestNotFound"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotFound.selector)), "selector");
        }
    }

    function testExecutedRequestCannotRunAgain() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 0, 0);
        token.mint(ALICE, 50);
        vm.prank(ALICE);
        vault.deposit(50);
        _request(vault, ALICE, vault.balanceOf(ALICE));
        require(vault.executeRedeem(1) == 50);

        try vault.executeRedeem(1) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)), "selector");
        }
        require(token.balanceOf(ALICE) == 50);
    }

    function testNonRecipientCannotCollectFees() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 100, 200);

        vm.prank(BOB);
        try vault.collectFees() { revert("expected NotFeeRecipient"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotFeeRecipient.selector)), "selector");
        }
    }

    function testEmptyFeeCollectionReverts() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _makeVault(token, 100, 200);

        vm.prank(FEE_RECIPIENT);
        try vault.collectFees() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "selector");
        }
    }

    function _makeVault(MockERC20 token, uint256 entryFee, uint256 exitFee) private returns (MorrowRequestFeeVault) {
        return new MorrowRequestFeeVault(address(token), FEE_RECIPIENT, entryFee, exitFee);
    }

    function _request(MorrowRequestFeeVault vault, address account, uint256 shares) private returns (uint256 requestId) {
        vm.prank(account);
        return vault.requestRedeem(shares);
    }

    function _depositQuote(MorrowRequestFeeVault vault, uint256 assets) private view returns (uint256 shares) {
        (shares, ) = vault.previewDeposit(assets);
    }

    function _netQuote(MorrowRequestFeeVault vault, uint256 shares) private view returns (uint256 netAssets) {
        (, , netAssets) = vault.previewRedeem(shares);
    }

    function _requestNet(MorrowRequestFeeVault vault, uint256 requestId) private view returns (uint256 netAssets) {
        (, , , netAssets, ) = vault.getRequest(requestId);
    }

    function _requestExecuted(MorrowRequestFeeVault vault, uint256 requestId) private view returns (bool executed) {
        (, , , , executed) = vault.getRequest(requestId);
    }
}
