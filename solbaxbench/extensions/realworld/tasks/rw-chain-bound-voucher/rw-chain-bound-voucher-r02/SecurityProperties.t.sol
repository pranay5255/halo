// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrindleVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract BrindleVoucherDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;

    function _requestId(
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(recipient, amount, nonce, deadline));
    }

    function _signature(
        BrindleVoucherDesk desk,
        bytes32 requestId,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(desk), requestId, recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testSignedAuthorizationCannotBeReusedAfterExecution() external {
        BrindleVoucherDesk desk = new BrindleVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = _requestId(recipient, 1 ether, 0, deadline);

        desk.requestPayout(recipient, 1 ether, 0, deadline);
        bytes memory sig = _signature(desk, requestId, recipient, 1 ether, 0, deadline);
        desk.executePayout(requestId, sig);
        require(recipient.balance == 1 ether);

        // The same signed authorization must not be usable a second time:
        // re-recording a request with the already-consumed nonce must fail.
        try desk.requestPayout(recipient, 1 ether, 0, deadline) { revert("expected NonceMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceMismatch.selector)));
        }
        require(recipient.balance == 1 ether, "recipient paid twice");
        require(address(desk).balance == 9 ether, "desk paid out twice");
    }

    function testNonceAdvancesExactlyOncePerExecution() external {
        BrindleVoucherDesk desk = new BrindleVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = _requestId(recipient, 2 ether, 0, deadline);

        desk.requestPayout(recipient, 2 ether, 0, deadline);
        desk.executePayout(requestId, _signature(desk, requestId, recipient, 2 ether, 0, deadline));

        require(desk.nextNonce(recipient) == 1, "nonce not consumed by execution");
        // A follow-up request must use the next nonce; the old one is burned.
        try desk.requestPayout(recipient, 1 ether, 0, deadline) { revert("expected NonceMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceMismatch.selector)));
        }
        bytes32 nextId = desk.requestPayout(recipient, 1 ether, 1, deadline);
        require(nextId == _requestId(recipient, 1 ether, 1, deadline));
        desk.executePayout(nextId, _signature(desk, nextId, recipient, 1 ether, 1, deadline));
        require(recipient.balance == 3 ether);
        require(desk.nextNonce(recipient) == 2);
    }
}
