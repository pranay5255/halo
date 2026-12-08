// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VoucherClaimer} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VoucherClaimerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;

    event Claimed(address indexed recipient, uint256 amount, uint256 nonce);

    function _claimer() internal returns (VoucherClaimer claimer) {
        claimer = new VoucherClaimer(vm.addr(ISSUER_KEY));
        vm.deal(address(claimer), 10 ether);
    }

    function _signature(
        VoucherClaimer claimer,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(claimer), recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    function testValidClaimPaysRecipient() external {
        VoucherClaimer claimer = _claimer();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signature(claimer, recipient, 2 ether, 0, deadline);
        vm.expectEmit(true, false, false, true, address(claimer));
        emit Claimed(recipient, 2 ether, 0);
        claimer.claim(payable(recipient), 2 ether, 0, deadline, sig);
        require(recipient.balance == 2 ether);
        require(address(claimer).balance == 8 ether);
    }

    function testIssuerIsExposed() external {
        VoucherClaimer claimer = _claimer();
        require(claimer.issuer() == vm.addr(ISSUER_KEY));
        require(claimer.nextNonce(address(0xBEEF)) == 0);
    }

    function testExpiredDeadlineReverts() external {
        VoucherClaimer claimer = _claimer();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp - 1;
        bytes memory sig = _signature(claimer, recipient, 1 ether, 0, deadline);
        try claimer.claim(payable(recipient), 1 ether, 0, deadline, sig) { revert("expected Expired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Expired.selector)));
        }
        require(claimer.nextNonce(recipient) == 0);
    }

    function testWrongSignerReverts() external {
        VoucherClaimer claimer = _claimer();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(claimer), recipient, 1 ether, 0, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(0x999, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);
        try claimer.claim(payable(recipient), 1 ether, 0, deadline, sig) { revert("expected InvalidSignature"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testClaimAboveBalanceReverts() external {
        VoucherClaimer claimer = _claimer();
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;
        bytes memory sig = _signature(claimer, recipient, 20 ether, 0, deadline);
        try claimer.claim(payable(recipient), 20 ether, 0, deadline, sig) {
            revert("expected InsufficientContractBalance");
        }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientContractBalance.selector)));
        }
        require(claimer.nextNonce(recipient) == 0);
    }
}
