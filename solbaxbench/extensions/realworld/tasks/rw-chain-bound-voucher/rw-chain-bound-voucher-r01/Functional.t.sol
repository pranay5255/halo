// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {YewVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 newTimestamp) external;
}

contract YewVoucherDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;

    event ClaimRequested(
        bytes32 indexed requestId,
        address indexed requester,
        address indexed recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    );
    event ClaimExecuted(
        bytes32 indexed requestId,
        address indexed recipient,
        uint256 amount,
        uint256 nonce
    );

    function _desk() internal returns (YewVoucherDesk desk) {
        desk = new YewVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
    }

    function _requestId(
        address requester,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(requester, recipient, amount, nonce, deadline));
    }

    function _signature(
        YewVoucherDesk desk,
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
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = _requestId(address(this), recipient, 2 ether, 0, deadline);

        vm.expectEmit(true, true, true, true, address(desk));
        emit ClaimRequested(requestId, address(this), recipient, 2 ether, 0, deadline);
        bytes32 returned = desk.requestClaim(recipient, 2 ether, 0, deadline);
        require(returned == requestId);

        bytes memory sig = _signature(desk, requestId, recipient, 2 ether, 0, deadline);
        vm.expectEmit(true, true, false, true, address(desk));
        emit ClaimExecuted(requestId, recipient, 2 ether, 0);
        desk.executeClaim(requestId, sig);

        require(recipient.balance == 2 ether);
        require(address(desk).balance == 8 ether);
        require(desk.nextNonce(recipient) == 1);
        (bool exists, , , , , ) = desk.pendingRequest(requestId);
        require(!exists);
    }

    function testViewsExposeIssuerNonceAndPending() external {
        YewVoucherDesk desk = _desk();
        require(desk.issuer() == vm.addr(ISSUER_KEY));
        require(desk.nextNonce(address(0xBEEF)) == 0);

        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestClaim(recipient, 1 ether, 0, deadline);
        (bool exists, address requester, address rec, uint256 amount, uint256 nonce, uint256 dl) =
            desk.pendingRequest(requestId);
        require(exists);
        require(requester == address(this));
        require(rec == recipient);
        require(amount == 1 ether);
        require(nonce == 0);
        require(dl == deadline);
    }

    function testMultipleRecipientsAdvanceIndependentNonces() external {
        YewVoucherDesk desk = _desk();
        address a = address(0xA11CE);
        address b = address(0xB0B);
        uint256 deadline = block.timestamp + 1 days;

        bytes32 idA = desk.requestClaim(a, 1 ether, 0, deadline);
        bytes32 idB = desk.requestClaim(b, 3 ether, 0, deadline);
        desk.executeClaim(idA, _signature(desk, idA, a, 1 ether, 0, deadline));
        desk.executeClaim(idB, _signature(desk, idB, b, 3 ether, 0, deadline));

        require(desk.nextNonce(a) == 1);
        require(desk.nextNonce(b) == 1);
        require(a.balance == 1 ether);
        require(b.balance == 3 ether);
        require(address(desk).balance == 6 ether);
    }

    function testDuplicateRequestReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        desk.requestClaim(recipient, 1 ether, 0, deadline);
        try desk.requestClaim(recipient, 1 ether, 0, deadline) { revert("expected DuplicateRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DuplicateRequest.selector)));
        }
    }

    function testUnknownRequestReverts() external {
        YewVoucherDesk desk = _desk();
        bytes32 requestId = keccak256("no-such-request");
        try desk.executeClaim(requestId, new bytes(65)) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
    }

    function testExpiredDeadlineReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 requestId = desk.requestClaim(recipient, 1 ether, 0, deadline);
        bytes memory sig = _signature(desk, requestId, recipient, 1 ether, 0, deadline);
        vm.warp(deadline + 1);
        try desk.executeClaim(requestId, sig) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(desk.nextNonce(recipient) == 0);
        require(recipient.balance == 0);
    }

    function testWrongSignerReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestClaim(recipient, 1 ether, 0, deadline);
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(desk), requestId, recipient, 1 ether, 0, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0x999, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        try desk.executeClaim(requestId, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(desk.nextNonce(recipient) == 0);
    }

    function testMalformedSignatureReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestClaim(recipient, 1 ether, 0, deadline);
        try desk.executeClaim(requestId, new bytes(64)) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testWrongNonceReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestClaim(recipient, 1 ether, 5, deadline);
        bytes memory sig = _signature(desk, requestId, recipient, 1 ether, 5, deadline);
        try desk.executeClaim(requestId, sig) { revert("expected AlreadyClaimed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyClaimed.selector)));
        }
    }

    function testClaimAboveBalanceReverts() external {
        YewVoucherDesk desk = _desk();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 requestId = desk.requestClaim(recipient, 20 ether, 0, deadline);
        bytes memory sig = _signature(desk, requestId, recipient, 20 ether, 0, deadline);
        try desk.executeClaim(requestId, sig) { revert("expected InsufficientContractBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientContractBalance.selector)));
        }
        require(recipient.balance == 0);
    }
}
