// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernSessionAccount} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FernSessionAccountFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant EP = address(0x0E0);
    address private constant TARGET = address(0x9A1);

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    event Funded(address indexed from, uint256 amount);
    event SessionKeyRegistered(address indexed key, uint256 spendLimit, uint64 expiry);
    event SessionKeyRevoked(address indexed key);
    event CallScheduled(uint256 indexed requestId, address indexed key, address target, uint256 value);
    event CallCancelled(uint256 indexed requestId);
    event CallExecuted(uint256 indexed requestId, address indexed key, address target, uint256 value);

    function _account() private returns (FernSessionAccount acct, address key) {
        acct = new FernSessionAccount(address(this), EP);
        key = vm.addr(1);
        acct.registerSessionKey(key, 2 ether, uint64(block.timestamp + 3600));
        vm.deal(address(this), 10 ether);
        acct.fund{value: 5 ether}();
    }

    function _sign(FernSessionAccount acct, address key, uint256 value) private {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(1, acct.scheduleDigest(key, TARGET, value));
        sigV = v;
        sigR = r;
        sigS = s;
    }

    function testFundEmitsAndAccumulates() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(acct));
        emit Funded(address(this), 2 ether);
        acct.fund{value: 2 ether}();
        require(address(acct).balance == 2 ether, "balance mismatch");
        require(acct.owner() == address(this), "owner mismatch");
        require(acct.entryPoint() == EP, "entry point mismatch");
    }

    function testRegisterSessionKeyEmits() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        address key = vm.addr(1);
        uint64 expiry = uint64(block.timestamp + 3600);
        vm.expectEmit(true, false, false, true, address(acct));
        emit SessionKeyRegistered(key, 1 ether, expiry);
        acct.registerSessionKey(key, 1 ether, expiry);
        (uint256 limit, uint256 spent, uint64 exp, bool revoked, uint64 nonce) = acct.keyInfo(key);
        require(limit == 1 ether && spent == 0, "limit mismatch");
        require(exp == expiry && !revoked && nonce == 0, "key state mismatch");
    }

    function testScheduleThenExecuteMovesEth() external {
        (FernSessionAccount acct, address key) = _account();
        _sign(acct, key, 1 ether);
        vm.expectEmit(true, true, false, true, address(acct));
        emit CallScheduled(1, key, TARGET, 1 ether);
        uint256 id = acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        require(id == 1 && acct.requestCount() == 1, "request id mismatch");
        vm.prank(EP);
        vm.expectEmit(true, true, false, true, address(acct));
        emit CallExecuted(1, key, TARGET, 1 ether);
        acct.executeCall(1);
        require(TARGET.balance == 1 ether, "target not paid");
        (, uint256 spent,,, uint64 nonce) = acct.keyInfo(key);
        require(spent == 1 ether && nonce == 1, "accounting mismatch");
        (,,, bool active) = acct.pendingRequest(1);
        require(!active, "request still active");
    }

    function testSpendLimitBlocksThirdCall() external {
        (FernSessionAccount acct, address key) = _account();
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        vm.prank(EP);
        acct.executeCall(1);
        vm.prank(EP);
        acct.executeCall(2);
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        vm.prank(EP);
        try acct.executeCall(3) { revert("expected SpendLimitExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SpendLimitExceeded.selector)));
        }
        require(TARGET.balance == 2 ether, "limit not enforced");
    }

    function testWrongSignerReverts() external {
        (FernSessionAccount acct, address key) = _account();
        bytes32 digest = acct.scheduleDigest(key, TARGET, 1 ether);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(2, digest);
        try acct.scheduleCall(key, TARGET, 1 ether, v, r, s) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(acct.requestCount() == 0, "request recorded");
    }

    function testExpiredKeyCannotScheduleOrExecute() external {
        (FernSessionAccount acct, address key) = _account();
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        vm.warp(block.timestamp + 3601);
        try acct.scheduleCall(key, TARGET, 1 ether, 27, bytes32(0), bytes32(0)) { revert("expected KeyExpired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyExpired.selector)));
        }
        vm.prank(EP);
        try acct.executeCall(1) { revert("expected KeyExpired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyExpired.selector)));
        }
        require(TARGET.balance == 0, "paid with expired key");
    }

    function testRevokedKeyCannotScheduleOrExecute() external {
        (FernSessionAccount acct, address key) = _account();
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        vm.expectEmit(true, false, false, true, address(acct));
        emit SessionKeyRevoked(key);
        acct.revokeSessionKey(key);
        vm.prank(EP);
        try acct.executeCall(1) { revert("expected KeyRevoked"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyRevoked.selector)));
        }
        try acct.scheduleCall(key, TARGET, 1 ether, 27, bytes32(0), bytes32(0)) { revert("expected KeyRevoked"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyRevoked.selector)));
        }
    }

    function testOwnerCancelBlocksExecutionAndOutsiderRejected() external {
        (FernSessionAccount acct, address key) = _account();
        _sign(acct, key, 1 ether);
        acct.scheduleCall(key, TARGET, 1 ether, sigV, sigR, sigS);
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try acct.cancelCall(1) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        vm.expectEmit(true, false, false, true, address(acct));
        emit CallCancelled(1);
        acct.cancelCall(1);
        vm.prank(EP);
        try acct.executeCall(1) { revert("expected RequestNotActive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestNotActive.selector)));
        }
    }

    function testZeroValueAndZeroLimitRevert() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        try acct.fund{value: 0}() { revert("expected ZeroValue"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroValue.selector)));
        }
        address key = vm.addr(1);
        try acct.registerSessionKey(key, 0, uint64(block.timestamp + 100)) { revert("expected ZeroLimit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroLimit.selector)));
        }
    }

    function testDuplicateAndUnknownKeyRevert() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        address key = vm.addr(1);
        acct.registerSessionKey(key, 1 ether, uint64(block.timestamp + 100));
        try acct.registerSessionKey(key, 1 ether, uint64(block.timestamp + 100)) { revert("expected KeyAlreadyRegistered"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyAlreadyRegistered.selector)));
        }
        try acct.revokeSessionKey(address(0x0BAD)) { revert("expected KeyNotRegistered"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.KeyNotRegistered.selector)));
        }
    }

    function testOutsiderCannotManageKeys() external {
        FernSessionAccount acct = new FernSessionAccount(address(this), EP);
        address rogue = address(0x06E6);
        vm.prank(rogue);
        try acct.registerSessionKey(rogue, 1 ether, uint64(block.timestamp + 100)) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
        vm.prank(rogue);
        try acct.revokeSessionKey(rogue) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)));
        }
    }
}
