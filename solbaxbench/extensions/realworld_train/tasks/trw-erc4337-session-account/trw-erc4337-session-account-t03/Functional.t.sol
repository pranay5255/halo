// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TernTierSessionAccount} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external pure returns (address);
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SessionTarget {
    uint256 public received;
    uint256 public calls;

    receive() external payable {
        received += msg.value;
        calls += 1;
    }
}

contract RefusingTarget {
    receive() external payable {
        revert("target refused call");
    }
}

contract TernTierSessionAccountFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant KEY_SECRET = 0xA11CE;
    address private constant ENTRY_POINT = address(0xE17001);
    address private constant GUARDIAN = address(0x600A);
    address private constant FEE_SINK = address(0xFEE1);
    address private constant NEW_OWNER = address(0x0B0B);
    address private constant OUTSIDER = address(0x0D15);

    struct Fixture {
        TernTierSessionAccount account;
        SessionTarget sink;
        address key;
    }

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    event Funded(address indexed from, uint256 amount);
    event SessionKeyRegistered(address indexed key, address indexed target, uint64 expiry, uint256 spendLimit);
    event SessionKeyRevoked(address indexed key);
    event SessionCallExecuted(
        address indexed key,
        uint256 indexed nonce,
        address indexed target,
        uint256 value,
        uint256 fee,
        uint8 tier
    );
    event RecoveryRequested(address indexed newOwner, uint64 executableAt);
    event OwnerRecovered(address indexed previousOwner, address indexed newOwner);

    function testDeploymentViewsQuoteAndFunding() external {
        TernTierSessionAccount account = _emptyAccount();
        require(account.owner() == address(this));
        require(account.entryPoint() == ENTRY_POINT);
        require(account.guardian() == GUARDIAN);
        require(account.feeRecipient() == FEE_SINK);
        require(account.recoveryDelay() == 60);
        require(account.totalVolume() == 0 && account.volumeTier() == 0);

        (uint256 fee, uint8 tier) = account.quoteFee(1 ether);
        require(fee == 0.008 ether && tier == 0);

        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, false, false, true, address(account));
        emit Funded(address(this), 2 ether);
        account.fund{value: 2 ether}();
        require(address(account).balance == 2 ether);
    }

    function testRegistrationRevocationAndRegistryViews() external {
        TernTierSessionAccount account = _emptyAccount();
        SessionTarget sink = new SessionTarget();

        vm.expectEmit(true, true, false, true, address(account));
        emit SessionKeyRegistered(
            vm.addr(KEY_SECRET),
            address(sink),
            uint64(block.timestamp + 1000),
            4 ether
        );
        account.registerSessionKey(
            vm.addr(KEY_SECRET),
            address(sink),
            uint64(block.timestamp + 1000),
            4 ether
        );
        _keyMatches(account, vm.addr(KEY_SECRET), address(sink), 4 ether);
        require(account.hasOpenSessionBudget());

        vm.expectEmit(true, false, false, true, address(account));
        emit SessionKeyRevoked(vm.addr(KEY_SECRET));
        account.revokeSessionKey(vm.addr(KEY_SECRET));
        require(!account.hasOpenSessionBudget());

        try account.revokeSessionKey(vm.addr(KEY_SECRET)) {
            revert("expected KeyNotActive");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.KeyNotActive.selector);
        }
    }

    function testEntryPointExecutionEmitsAndUpdatesBudget() external {
        Fixture memory f = _fixture(10 ether, 5 ether);

        vm.expectEmit(true, true, true, true, address(f.account));
        emit SessionCallExecuted(f.key, 7, address(f.sink), 1 ether, 0.008 ether, 0);
        _entryExecute(f.account, f.key, 7, address(f.sink), 1 ether);

        require(f.sink.received() == 1 ether && f.sink.calls() == 1);
        require(FEE_SINK.balance == 0.008 ether);
        require(address(f.account).balance == 8.992 ether);
        require(f.account.totalVolume() == 1 ether);
        require(f.account.isNonceUsed(f.key, 7));
        require(_spent(f.account, f.key) == 1 ether);
    }

    function testVolumeTierScheduleUsesStartingVolume() external {
        Fixture memory f = _fixture(40 ether, 25 ether);

        _entryExecute(f.account, f.key, 1, address(f.sink), 5 ether);
        require(f.account.totalVolume() == 5 ether && f.account.volumeTier() == 1);
        _assertQuote(f.account, 15 ether, 0.075 ether, 1);

        _entryExecute(f.account, f.key, 2, address(f.sink), 15 ether);
        require(f.account.totalVolume() == 20 ether && f.account.volumeTier() == 2);
        _assertQuote(f.account, 1 ether, 0.0025 ether, 2);

        _entryExecute(f.account, f.key, 3, address(f.sink), 1 ether);
        require(f.account.totalVolume() == 21 ether);
        require(_spent(f.account, f.key) == 21 ether);
        require(f.sink.received() == 21 ether && f.sink.calls() == 3);
        require(FEE_SINK.balance == 0.1175 ether);
        require(address(f.account).balance == 18.8825 ether);
    }

    function testNonceAndCumulativeSpendLimitReverts() external {
        Fixture memory f = _fixture(10 ether, 2 ether);
        _entryExecute(f.account, f.key, 4, address(f.sink), 1 ether);

        vm.prank(ENTRY_POINT);
        try f.account.executeSessionCall(
            f.key,
            4,
            address(f.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected NonceAlreadyUsed");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NonceAlreadyUsed.selector);
        }

        _sign(f.account, f.key, 5, address(f.sink), 1.5 ether);
        vm.prank(ENTRY_POINT);
        try f.account.executeSessionCall(
            f.key,
            5,
            address(f.sink),
            1.5 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected SpendLimitExceeded");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.SpendLimitExceeded.selector);
        }

        require(f.account.totalVolume() == 1 ether);
        require(_spent(f.account, f.key) == 1 ether);
        require(!f.account.isNonceUsed(f.key, 5));
        require(f.sink.received() == 1 ether && f.sink.calls() == 1);
    }

    function testTargetScopeAndSignatureReverts() external {
        Fixture memory f = _fixture(10 ether, 5 ether);

        _sign(f.account, f.key, 1, address(0xBEEF), 1 ether);
        vm.prank(ENTRY_POINT);
        try f.account.executeSessionCall(
            f.key,
            1,
            address(0xBEEF),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected TargetNotAllowed");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.TargetNotAllowed.selector);
        }

        _sign(f.account, f.key, 1, address(f.sink), 1 ether);
        sigR = bytes32(uint256(sigR) ^ 1);
        vm.prank(ENTRY_POINT);
        try f.account.executeSessionCall(
            f.key,
            1,
            address(f.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InvalidSignature.selector);
        }

        require(!f.account.isNonceUsed(f.key, 1));
        require(f.account.totalVolume() == 0 && f.sink.received() == 0);
    }

    function testExpiryClosesBudgetAndBlocksExecution() external {
        Fixture memory f = _fixture(5 ether, 2 ether);
        vm.warp(block.timestamp + 1000);
        require(!f.account.hasOpenSessionBudget());

        _sign(f.account, f.key, 8, address(f.sink), 1 ether);
        vm.prank(ENTRY_POINT);
        try f.account.executeSessionCall(
            f.key,
            8,
            address(f.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected KeyExpired");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.KeyExpired.selector);
        }

        vm.prank(GUARDIAN);
        f.account.requestOwnerRecovery(NEW_OWNER);
        _assertPending(f.account, NEW_OWNER, uint64(block.timestamp + 60));
        require(f.account.totalVolume() == 0 && !f.account.isNonceUsed(f.key, 8));
    }

    function testRecoveryDelayOpenBudgetAndOwnershipTransfer() external {
        TernTierSessionAccount account = _emptyAccount();

        vm.expectEmit(true, false, false, true, address(account));
        emit RecoveryRequested(NEW_OWNER, uint64(block.timestamp + 60));
        vm.prank(GUARDIAN);
        account.requestOwnerRecovery(NEW_OWNER);

        vm.prank(GUARDIAN);
        try account.completeOwnerRecovery() {
            revert("expected RecoveryNotReady");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.RecoveryNotReady.selector);
        }

        account.registerSessionKey(
            vm.addr(KEY_SECRET),
            address(0x9001),
            uint64(block.timestamp + 1000),
            1 ether
        );
        vm.warp(block.timestamp + 60);

        vm.prank(GUARDIAN);
        try account.completeOwnerRecovery() {
            revert("expected OpenSessionBudget");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.OpenSessionBudget.selector);
        }
        require(account.owner() == address(this));

        account.revokeSessionKey(vm.addr(KEY_SECRET));
        vm.expectEmit(true, true, false, true, address(account));
        emit OwnerRecovered(address(this), NEW_OWNER);
        vm.prank(GUARDIAN);
        account.completeOwnerRecovery();
        require(account.owner() == NEW_OWNER);
        _assertPending(account, address(0), 0);
    }

    function testRoleAndZeroAmountRevertSelectors() external {
        TernTierSessionAccount account = _emptyAccount();

        vm.prank(OUTSIDER);
        try account.registerSessionKey(
            address(0x1234),
            address(0x9001),
            uint64(block.timestamp + 1000),
            1 ether
        ) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NotOwner.selector);
        }

        vm.prank(OUTSIDER);
        try account.requestOwnerRecovery(NEW_OWNER) {
            revert("expected NotGuardian");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NotGuardian.selector);
        }

        try account.cancelOwnerRecovery() {
            revert("expected NoRecoveryPending");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NoRecoveryPending.selector);
        }

        try account.fund{value: 0}() {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.ZeroAmount.selector);
        }
    }

    function testTargetCallFailureRollsBackExecutionChanges() external {
        TernTierSessionAccount account = _emptyAccount();
        RefusingTarget sink = new RefusingTarget();

        vm.deal(address(this), 5 ether);
        account.fund{value: 5 ether}();
        account.registerSessionKey(
            vm.addr(KEY_SECRET),
            address(sink),
            uint64(block.timestamp + 1000),
            2 ether
        );
        _sign(account, vm.addr(KEY_SECRET), 12, address(sink), 1 ether);

        vm.prank(ENTRY_POINT);
        try account.executeSessionCall(
            vm.addr(KEY_SECRET),
            12,
            address(sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("expected TargetCallFailed");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.TargetCallFailed.selector);
        }

        require(address(account).balance == 5 ether);
        require(account.totalVolume() == 0);
        require(!account.isNonceUsed(vm.addr(KEY_SECRET), 12));
        require(_spent(account, vm.addr(KEY_SECRET)) == 0);
        require(FEE_SINK.balance == 0);
    }

    function _emptyAccount() private returns (TernTierSessionAccount account) {
        vm.deal(FEE_SINK, 0);
        account = new TernTierSessionAccount(
            address(this),
            ENTRY_POINT,
            GUARDIAN,
            FEE_SINK,
            60
        );
    }

    function _fixture(uint256 funding, uint256 limit) private returns (Fixture memory f) {
        f.account = _emptyAccount();
        f.sink = new SessionTarget();
        f.key = vm.addr(KEY_SECRET);
        vm.deal(address(this), funding);
        f.account.fund{value: funding}();
        f.account.registerSessionKey(
            f.key,
            address(f.sink),
            uint64(block.timestamp + 1000),
            limit
        );
    }

    function _sign(
        TernTierSessionAccount account,
        address key,
        uint256 nonce,
        address target,
        uint256 value
    ) private {
        bytes32 digest = account.sessionCallDigest(key, nonce, target, value, "");
        (sigV, sigR, sigS) = vm.sign(KEY_SECRET, digest);
    }

    function _execute(
        TernTierSessionAccount account,
        address key,
        uint256 nonce,
        address target,
        uint256 value
    ) private {
        account.executeSessionCall(key, nonce, target, value, "", sigV, sigR, sigS);
    }

    function _entryExecute(
        TernTierSessionAccount account,
        address key,
        uint256 nonce,
        address target,
        uint256 value
    ) private {
        _sign(account, key, nonce, target, value);
        vm.prank(ENTRY_POINT);
        _execute(account, key, nonce, target, value);
    }

    function _spent(TernTierSessionAccount account, address key) private view returns (uint256 spent) {
        (,,,,, spent) = account.sessionKey(key);
    }

    function _keyMatches(
        TernTierSessionAccount account,
        address key,
        address target,
        uint256 limit
    ) private view {
        (
            bool registered,
            bool enabled,
            address keyTarget,
            uint64 expiry,
            uint256 spendLimit,
            uint256 spent
        ) = account.sessionKey(key);
        require(registered && enabled);
        require(keyTarget == target && expiry > block.timestamp);
        require(spendLimit == limit && spent == 0);
    }

    function _assertQuote(
        TernTierSessionAccount account,
        uint256 value,
        uint256 expectedFee,
        uint8 expectedTier
    ) private view {
        (uint256 fee, uint8 tier) = account.quoteFee(value);
        require(fee == expectedFee && tier == expectedTier);
    }

    function _assertPending(
        TernTierSessionAccount account,
        address expectedOwner,
        uint64 expectedReady
    ) private view {
        (address newOwner, uint64 ready) = account.pendingRecovery();
        require(newOwner == expectedOwner && ready == expectedReady);
    }

    function _expectError(bytes memory reason, bytes4 selector) private pure {
        require(reason.length == 4, "missing custom error");
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "wrong custom error"
        );
    }
}
