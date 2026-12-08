// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {YewVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function chainId(uint256 newChainId) external;
}

contract YewVoucherDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;
    uint256 private constant SECP256K1_N =
        0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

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
        address desk,
        bytes32 requestId,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, desk, requestId, recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testMalleatedSignatureVariantIsRejected() external {
        YewVoucherDesk desk = new YewVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;

        bytes32 requestId = _requestId(address(this), recipient, 1 ether, 0, deadline);
        desk.requestClaim(recipient, 1 ether, 0, deadline);
        bytes memory sig = _signature(address(desk), requestId, recipient, 1 ether, 0, deadline);

        bytes32 r;
        bytes32 s;
        for (uint256 i = 0; i < 32; i++) {
            r = r | (bytes32(sig[i]) >> (i * 8));
            s = s | (bytes32(sig[32 + i]) >> (i * 8));
        }
        uint8 v = uint8(sig[64]);
        bytes32 sMalleated = bytes32(SECP256K1_N - uint256(s));
        uint8 vMalleated = v == 27 ? 28 : 27;
        bytes memory sigMalleated = abi.encodePacked(r, sMalleated, vMalleated);

        try desk.executeClaim(requestId, sigMalleated) {
            revert("malleated signature variant was accepted");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector))
            );
        }
        require(recipient.balance == 0, "malleated variant paid out");
        require(address(desk).balance == 10 ether, "malleated variant drained the desk");
        require(desk.nextNonce(recipient) == 0, "malleated variant consumed the nonce");
    }

    function testVoucherSignedOnOneChainIsRejectedOnAnother() external {
        YewVoucherDesk desk = new YewVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        uint256 originalChain = block.chainid;

        bytes32 requestId = _requestId(address(this), recipient, 1 ether, 0, deadline);
        desk.requestClaim(recipient, 1 ether, 0, deadline);
        bytes memory sig = _signature(address(desk), requestId, recipient, 1 ether, 0, deadline);

        vm.chainId(originalChain + 1);
        try desk.executeClaim(requestId, sig) { revert("voucher from another chain was accepted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        vm.chainId(originalChain);

        require(recipient.balance == 0, "recipient paid on wrong chain");
        require(address(desk).balance == 10 ether, "funds left the desk on wrong chain");
        require(desk.nextNonce(recipient) == 0, "nonce consumed on wrong chain");
    }

    function testExecutedRequestCannotBeExecutedAgain() external {
        YewVoucherDesk desk = new YewVoucherDesk(vm.addr(ISSUER_KEY));
        vm.deal(address(desk), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;

        bytes32 requestId = _requestId(address(this), recipient, 1 ether, 0, deadline);
        desk.requestClaim(recipient, 1 ether, 0, deadline);
        bytes memory sig = _signature(address(desk), requestId, recipient, 1 ether, 0, deadline);

        desk.executeClaim(requestId, sig);
        require(recipient.balance == 1 ether);
        uint256 deskBalance = address(desk).balance;

        try desk.executeClaim(requestId, sig) { revert("same request executed twice"); }
        catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector))
                    || keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyClaimed.selector))
            );
        }
        require(address(desk).balance == deskBalance, "paid out twice");
        require(recipient.balance == 1 ether, "recipient paid twice");
        require(desk.nextNonce(recipient) == 1);
    }
}
