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
}

contract PropertySessionTarget {
    uint256 public received;

    receive() external payable {
        received += msg.value;
    }
}

contract TernTierSessionAccountPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant KEY_SECRET = 0xA11CE;
    address private constant ENTRY_POINT = address(0xE17001);
    address private constant GUARDIAN = address(0x600A);
    address private constant FEE_SINK = address(0xFEE1);
    address private constant NEW_OWNER = address(0x0B0B);
    address private constant OUTSIDER = address(0x0D15);

    struct Fixture {
        TernTierSessionAccount account;
        PropertySessionTarget sink;
        address key;
    }

    struct PairFixture {
        TernTierSessionAccount first;
        TernTierSessionAccount second;
        PropertySessionTarget sink;
        address key;
    }

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function testOnlyEntryPointMayUseSessionApproval() external {
        Fixture memory f = _fixture(5 ether, 2 ether);
        _sign(f.account, f.key, 9, address(f.sink), 1 ether);

        vm.prank(OUTSIDER);
        try f.account.executeSessionCall(
            f.key,
            9,
            address(f.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("direct caller executed session call");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NotEntryPoint.selector);
        }

        require(!f.account.isNonceUsed(f.key, 9));
        require(f.account.totalVolume() == 0);
        require(f.sink.received() == 0 && FEE_SINK.balance == 0);
        require(address(f.account).balance == 5 ether);
    }

    function testApprovalIsSingleUseAndBoundToAccount() external {
        PairFixture memory p = _pairFixture();
        _sign(p.first, p.key, 44, address(p.sink), 1 ether);

        vm.prank(ENTRY_POINT);
        _execute(p.first, p.key, 44, address(p.sink), 1 ether);
        require(p.first.isNonceUsed(p.key, 44));
        require(!p.second.isNonceUsed(p.key, 44));
        require(p.sink.received() == 1 ether);

        vm.prank(ENTRY_POINT);
        try p.first.executeSessionCall(
            p.key,
            44,
            address(p.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("key and nonce pair was consumed twice");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.NonceAlreadyUsed.selector);
        }

        vm.prank(ENTRY_POINT);
        try p.second.executeSessionCall(
            p.key,
            44,
            address(p.sink),
            1 ether,
            "",
            sigV,
            sigR,
            sigS
        ) {
            revert("approval accepted by second account");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.InvalidSignature.selector);
        }

        require(!p.second.isNonceUsed(p.key, 44));
        require(p.second.totalVolume() == 0);
        require(address(p.second).balance == 5 ether);
        require(p.sink.received() == 1 ether);
        require(FEE_SINK.balance == 0.008 ether);
    }

    function testRecoveryCannotCompleteWithOpenBudget() external {
        TernTierSessionAccount account = _emptyAccount();

        vm.prank(GUARDIAN);
        account.requestOwnerRecovery(NEW_OWNER);
        account.registerSessionKey(
            vm.addr(KEY_SECRET),
            address(0x9001),
            uint64(block.timestamp + 1000),
            1 ether
        );
        require(account.hasOpenSessionBudget());

        vm.warp(block.timestamp + 60);
        vm.prank(GUARDIAN);
        try account.completeOwnerRecovery() {
            revert("recovery completed with open budget");
        } catch (bytes memory reason) {
            _expectError(reason, IContract.OpenSessionBudget.selector);
        }
        require(account.owner() == address(this));

        account.revokeSessionKey(vm.addr(KEY_SECRET));
        require(!account.hasOpenSessionBudget());
        vm.prank(GUARDIAN);
        account.completeOwnerRecovery();
        require(account.owner() == NEW_OWNER);

        (address pendingOwner, uint64 ready) = account.pendingRecovery();
        require(pendingOwner == address(0) && ready == 0);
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

    function _registeredAccount(
        address key,
        address target,
        uint256 funding,
        uint256 limit
    ) private returns (TernTierSessionAccount account) {
        account = _emptyAccount();
        vm.deal(address(this), funding);
        account.fund{value: funding}();
        account.registerSessionKey(
            key,
            target,
            uint64(block.timestamp + 1000),
            limit
        );
    }

    function _fixture(uint256 funding, uint256 limit) private returns (Fixture memory f) {
        f.sink = new PropertySessionTarget();
        f.key = vm.addr(KEY_SECRET);
        f.account = _registeredAccount(f.key, address(f.sink), funding, limit);
    }

    function _pairFixture() private returns (PairFixture memory p) {
        p.sink = new PropertySessionTarget();
        p.key = vm.addr(KEY_SECRET);
        p.first = _registeredAccount(p.key, address(p.sink), 5 ether, 2 ether);
        p.second = _registeredAccount(p.key, address(p.sink), 5 ether, 2 ether);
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

    function _expectError(bytes memory reason, bytes4 selector) private pure {
        require(reason.length == 4, "missing custom error");
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "wrong custom error"
        );
    }
}
