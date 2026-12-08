// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SundialMetaRelay} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PayTarget {
    event Paid(address indexed from, uint256 value);
    function pay() external payable {
        emit Paid(msg.sender, msg.value);
    }
}

contract SundialMetaRelayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant OWNER_KEY = 0xA11CE;

    event RequestScheduled(bytes32 indexed requestHash, address indexed owner, uint256 executeAfter);
    event Executed(bytes32 indexed requestHash, address indexed executor);

    function _relay() internal returns (SundialMetaRelay relay) {
        relay = new SundialMetaRelay(vm.addr(OWNER_KEY));
        vm.deal(address(relay), 10 ether);
    }

    function _request(
        address target,
        uint256 value,
        uint256 nonce,
        uint256 deadline,
        uint256 delay
    ) internal pure returns (IContract.ForwardRequest memory) {
        return IContract.ForwardRequest({
            target: target,
            data: abi.encodeWithSignature("pay()"),
            value: value,
            nonce: nonce,
            deadline: deadline,
            delay: delay
        });
    }

    function _sign(SundialMetaRelay relay, IContract.ForwardRequest memory req) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(relay),
                req.target,
                keccak256(req.data),
                req.value,
                req.nonce,
                req.deadline,
                req.delay
            )
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(OWNER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function _hash(SundialMetaRelay relay, IContract.ForwardRequest memory req, uint256 counter) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                address(relay),
                req.target,
                keccak256(req.data),
                req.value,
                req.nonce,
                req.deadline,
                req.delay,
                counter
            )
        );
    }

    function testSubmitSchedulesRequestAndEmits() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 1 ether, 0, deadline, 2 hours);
        bytes memory sig = _sign(relay, req);
        bytes32 expectedHash = _hash(relay, req, 1);
        vm.expectEmit(true, true, false, true, address(relay));
        emit RequestScheduled(expectedHash, vm.addr(OWNER_KEY), block.timestamp + 2 hours);
        bytes32 h = relay.submit(req, sig);
        require(h == expectedHash);
        require(relay.isScheduled(h));
        require(relay.executeAt(h) == block.timestamp + 2 hours);
        require(relay.nextNonce() == 1);
    }

    function testExecuteAfterTimelockForwardsValue() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 3 ether, 0, deadline, 1 hours);
        bytes32 h = relay.submit(req, _sign(relay, req));
        vm.warp(block.timestamp + 1 hours + 1);
        vm.expectEmit(true, true, false, true, address(relay));
        emit Executed(h, address(this));
        relay.execute(h);
        require(address(target).balance == 3 ether);
        require(!relay.isScheduled(h));
        require(address(relay).balance == 7 ether);
    }

    function testExecuteBeforeTimelockReverts() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 1 ether, 0, deadline, 1 days);
        bytes32 h = relay.submit(req, _sign(relay, req));
        try relay.execute(h) { revert("expected TimelockNotMet"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockNotMet.selector)));
        }
        require(relay.isScheduled(h));
        require(address(target).balance == 0);
    }

    function testExecuteUnknownHashReverts() external {
        SundialMetaRelay relay = _relay();
        try relay.execute(bytes32(uint256(0x1234))) { revert("expected NotScheduled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotScheduled.selector)));
        }
    }

    function testExpiredDeadlineReverts() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp - 1;
        IContract.ForwardRequest memory req = _request(address(target), 1 ether, 0, deadline, 1 hours);
        try relay.submit(req, _sign(relay, req)) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(relay.nextNonce() == 0);
    }

    function testWrongSignerReverts() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 1 ether, 0, deadline, 1 hours);
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(relay), req.target, keccak256(req.data), req.value, req.nonce, req.deadline, req.delay)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0xBAD, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        try relay.submit(req, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(relay.nextNonce() == 0);
    }

    function testExecuteWithInsufficientBalanceReverts() external {
        SundialMetaRelay relay = new SundialMetaRelay(vm.addr(OWNER_KEY));
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req = _request(address(target), 5 ether, 0, deadline, 0);
        bytes32 h = relay.submit(req, _sign(relay, req));
        try relay.execute(h) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        require(address(target).balance == 0);
    }

    function testMultipleRequestsFromSameOwner() external {
        SundialMetaRelay relay = _relay();
        PayTarget target = new PayTarget();
        uint256 deadline = block.timestamp + 1 days;
        IContract.ForwardRequest memory req0 = _request(address(target), 1 ether, 0, deadline, 10);
        IContract.ForwardRequest memory req1 = _request(address(target), 2 ether, 1, deadline, 20);
        bytes32 h0 = relay.submit(req0, _sign(relay, req0));
        bytes32 h1 = relay.submit(req1, _sign(relay, req1));
        require(h0 != h1);
        require(relay.nextNonce() == 2);
        vm.warp(block.timestamp + 21);
        relay.execute(h0);
        relay.execute(h1);
        require(address(target).balance == 3 ether);
    }
}
