// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrindleVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract BrindleVoucherDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;

    event PayoutRequested(bytes32 indexed requestId, address indexed recipient, uint256 amount, uint256 nonce, uint256 deadline);
    event PayoutExecuted(bytes32 indexed requestId, address indexed recipient, uint256 amount, uint256 nonce);

    function _desk() internal returns (BrindleVoucherDesk desk) {
        desk = new BrindleVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
    }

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

    function testRequestThenExecutePaysRecipient() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = _requestId(recipient, 2 ether, 0, deadline);

        vm.expectEmit(true, true, false, true, address(desk));
        emit PayoutRequested(requestId, recipient, 2 ether, 0, deadline);
        bytes32 returned = desk.requestPayout(recipient, 2 ether, 0, deadline);
        require(returned == requestId);
        require(desk.pendingExists(requestId));
        require(desk.pendingRecipient(requestId) == recipient);
        require(desk.pendingAmount(requestId) == 2 ether);
        require(desk.pendingNonce(requestId) == 0);
        require(desk.pendingDeadline(requestId) == deadline);

        bytes memory sig = _signature(desk, requestId, recipient, 2 ether, 0, deadline);
        vm.expectEmit(true, true, false, true, address(desk));
        emit PayoutExecuted(requestId, recipient, 2 ether, 0);
        desk.executePayout(requestId, sig);
        require(recipient.balance == 2 ether);
        require(address(desk).balance == 8 ether);
        require(!desk.pendingExists(requestId));
    }

    function testIssuerAndInitialNonce() external {
        BrindleVoucherDesk desk = _desk();
        require(desk.issuer() == vm.addr(ISSUER_KEY));
        require(desk.nextNonce(address(0xBEEF)) == 0);
    }

    function testExpiredDeadlineOnRequestReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp - 1;
        try desk.requestPayout(recipient, 1 ether, 0, deadline) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(!desk.pendingExists(_requestId(recipient, 1 ether, 0, deadline)));
    }

    function testWrongNonceOnRequestReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        try desk.requestPayout(recipient, 1 ether, 5, deadline) { revert("expected NonceMismatch"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceMismatch.selector)));
        }
    }

    function testDuplicateRequestReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        desk.requestPayout(recipient, 1 ether, 0, deadline);
        try desk.requestPayout(recipient, 1 ether, 0, deadline) { revert("expected RequestAlreadyPending"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyPending.selector)));
        }
    }

    function testUnknownRequestOnExecuteReverts() external {
        BrindleVoucherDesk desk = _desk();
        bytes32 requestId = _requestId(address(0xBEEF), 1 ether, 0, block.timestamp + 1 days);
        try desk.executePayout(requestId, new bytes(65)) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
    }

    function testWrongSignerOnExecuteReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestPayout(recipient, 1 ether, 0, deadline);
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(desk), requestId, recipient, 1 ether, 0, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0x999, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        try desk.executePayout(requestId, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(desk.pendingExists(requestId));
        require(recipient.balance == 0);
    }

    function testShortSignatureOnExecuteReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestPayout(recipient, 1 ether, 0, deadline);
        try desk.executePayout(requestId, new bytes(64)) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testExecuteAboveBalanceReverts() external {
        BrindleVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestPayout(recipient, 20 ether, 0, deadline);
        bytes memory sig = _signature(desk, requestId, recipient, 20 ether, 0, deadline);
        try desk.executePayout(requestId, sig) { revert("expected InsufficientContractBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientContractBalance.selector)));
        }
        require(desk.pendingExists(requestId));
        require(recipient.balance == 0);
    }

    function testMultipleRecipientsIndependentNonces() external {
        BrindleVoucherDesk desk = _desk();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 idA = desk.requestPayout(alice, 1 ether, 0, deadline);
        bytes32 idB = desk.requestPayout(bob, 3 ether, 0, deadline);
        require(idA != idB);
        desk.executePayout(idA, _signature(desk, idA, alice, 1 ether, 0, deadline));
        desk.executePayout(idB, _signature(desk, idB, bob, 3 ether, 0, deadline));
        require(alice.balance == 1 ether);
        require(bob.balance == 3 ether);
        require(address(desk).balance == 6 ether);
    }
}
