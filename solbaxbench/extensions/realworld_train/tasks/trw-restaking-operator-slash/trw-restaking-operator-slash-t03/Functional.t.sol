// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelTierRestakePool} from "../src/Submission.sol";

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

contract SorrelTierRestakePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant OPERATOR = address(0xCAFE);
    address private constant RECIPIENT = address(0xDEAD);

    event Delegated(address indexed account, uint256 assets, uint256 shares);
    event ExitQueued(uint256 indexed exitId, address indexed account, uint256 shares);
    event ExitSettled(
        uint256 indexed exitId,
        address indexed account,
        uint256 shares,
        uint256 grossAssets,
        uint256 feeAssets,
        uint256 netAssets
    );
    event Slashed(uint256 indexed slashId, uint256 assets, uint256 stakeAfter);
    event CommissionClaimed(address indexed account, uint256 assets);

    function _delegateAndSettle(
        SorrelTierRestakePool pool,
        address account,
        uint256 assets
    ) private returns (uint256 netAssets) {
        vm.prank(account);
        pool.delegate(assets);
        uint256 shareAmount = pool.balanceOf(account);
        vm.prank(account);
        uint256 exitId = pool.requestExit(shareAmount);
        netAssets = pool.settleExit(exitId);
    }

    function _checkSlash(
        SorrelTierRestakePool pool,
        uint256 slashId,
        uint256 expectedAssets,
        uint256 expectedStake
    ) private view {
        (uint256 assets, uint256 stakeAfter) = pool.slashAt(slashId);
        require(assets == expectedAssets, "slash assets");
        require(stakeAfter == expectedStake, "slash stake");
    }

    function _checkError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected error"
        );
    }

    function testDelegationAndExitQueueEvents() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 1000);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Delegated(ALICE, 400, 400000);
        vm.prank(ALICE);
        require(pool.delegate(400) == 400000);
        require(pool.balanceOf(ALICE) == 400000);
        require(pool.totalShares() == 400000);
        require(pool.totalStake() == 400);
        require(token.balanceOf(address(pool)) == 400);

        vm.expectEmit(true, true, false, true, address(pool));
        emit ExitQueued(0, ALICE, 100000);
        vm.prank(ALICE);
        require(pool.requestExit(100000) == 0);
        require(pool.balanceOf(ALICE) == 300000);
        require(pool.queuedShares() == 100000);
        require(pool.totalShares() == 400000);
        require(pool.exitCount() == 1);
    }

    function testSettlementPaysOwnerAndAccruesCommission() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 400);
        token.mint(BOB, 600);

        vm.prank(ALICE);
        pool.delegate(400);
        vm.prank(BOB);
        pool.delegate(600);
        vm.prank(ALICE);
        pool.requestExit(400000);

        vm.expectEmit(true, true, false, true, address(pool));
        emit ExitSettled(0, ALICE, 400000, 400, 4, 396);
        vm.prank(BOB);
        require(pool.settleExit(0) == 396);
        require(token.balanceOf(ALICE) == 396);
        require(pool.commission() == 4);
        require(pool.totalStake() == 600);
        require(pool.totalShares() == 600000);
        require(pool.lifetimeVolume(ALICE) == 400);
        require(pool.feeBps(ALICE) == 100);

        vm.expectEmit(true, false, false, true, address(pool));
        emit CommissionClaimed(OPERATOR, 4);
        vm.prank(OPERATOR);
        pool.claimCommission(4);
        require(token.balanceOf(OPERATOR) == 4);
        require(pool.commission() == 0);
        require(token.balanceOf(address(pool)) == 600);
    }

    function testSlashUpdatesLedgerAndQueuedQuote() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 500);

        vm.prank(ALICE);
        pool.delegate(500);
        vm.prank(ALICE);
        pool.requestExit(500000);
        require(pool.convertToAssets(500000) == 500);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Slashed(0, 100, 400);
        vm.prank(OPERATOR);
        pool.reportSlash(100);
        require(pool.totalStake() == 400);
        require(pool.totalShares() == 500000);
        require(pool.queuedShares() == 500000);
        require(pool.convertToAssets(500000) == 400);
        require(token.balanceOf(RECIPIENT) == 100);
        _checkSlash(pool, 0, 100, 400);

        require(pool.settleExit(0) == 396);
        require(pool.totalStake() == 0);
        require(pool.totalShares() == 0);
        require(pool.commission() == 4);
    }

    function testVolumeTiersAndFeeRounding() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 100000);

        require(pool.feeBps(ALICE) == 100);
        require(_delegateAndSettle(pool, ALICE, 199) == 198);
        require(pool.lifetimeVolume(ALICE) == 199);
        require(pool.commission() == 1);

        require(_delegateAndSettle(pool, ALICE, 10000) == 9900);
        require(pool.lifetimeVolume(ALICE) == 10199);
        require(pool.feeBps(ALICE) == 50);

        require(_delegateAndSettle(pool, ALICE, 199) == 199);
        require(pool.commission() == 101);
        require(_delegateAndSettle(pool, ALICE, 40000) == 39800);
        require(pool.lifetimeVolume(ALICE) == 50398);
        require(pool.feeBps(ALICE) == 25);

        require(_delegateAndSettle(pool, ALICE, 199) == 199);
        require(pool.commission() == 301);
    }

    function testZeroDelegationReverts() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        vm.prank(ALICE);
        try pool.delegate(0) returns (uint256) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }
        require(pool.totalShares() == 0);
    }

    function testInsufficientExitReverts() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 100);
        vm.prank(ALICE);
        pool.delegate(100);

        vm.prank(ALICE);
        try pool.requestExit(100001) returns (uint256) {
            revert("expected InsufficientShares");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientShares.selector);
        }
        require(pool.balanceOf(ALICE) == 100000);
        require(pool.queuedShares() == 0);
    }

    function testSlashAuthorizationAndBoundsRevert() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 100);
        vm.prank(ALICE);
        pool.delegate(100);

        vm.prank(ALICE);
        try pool.reportSlash(1) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.NotOperator.selector);
        }

        vm.prank(OPERATOR);
        try pool.reportSlash(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }

        vm.prank(OPERATOR);
        try pool.reportSlash(100) {
            revert("expected SlashTooLarge");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.SlashTooLarge.selector);
        }
        require(pool.totalStake() == 100);
        require(pool.slashCount() == 0);
    }

    function testExitLifecycleReverts() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);

        try pool.settleExit(0) returns (uint256) {
            revert("expected UnknownExit");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.UnknownExit.selector);
        }

        token.mint(ALICE, 100);
        vm.prank(ALICE);
        pool.delegate(100);
        vm.prank(ALICE);
        pool.requestExit(100000);
        require(pool.settleExit(0) == 99);

        try pool.settleExit(0) returns (uint256) {
            revert("expected ExitAlreadySettled");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ExitAlreadySettled.selector);
        }
    }

    function testCommissionErrorsAndRegistryViews() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        require(pool.asset() == address(token));
        require(pool.operator() == OPERATOR);
        require(pool.slashRecipient() == RECIPIENT);
        require(pool.isOperator(OPERATOR));
        require(!pool.isOperator(ALICE));

        vm.prank(ALICE);
        try pool.claimCommission(1) {
            revert("expected NotOperator");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.NotOperator.selector);
        }

        vm.prank(OPERATOR);
        try pool.claimCommission(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.ZeroAmount.selector);
        }

        vm.prank(OPERATOR);
        try pool.claimCommission(1) {
            revert("expected InsufficientCommission");
        } catch (bytes memory reason) {
            _checkError(reason, IContract.InsufficientCommission.selector);
        }
    }
}
