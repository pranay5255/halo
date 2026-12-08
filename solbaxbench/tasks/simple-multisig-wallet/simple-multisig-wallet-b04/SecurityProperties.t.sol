// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FoxgloveQuorumWallet} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function deal(address account, uint256 balance) external;
    function expectRevert(bytes4 selector) external;
}

contract FoxgloveQuorumWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant CURVE_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function testHighSSignatureIsRejected() external {
        address operator = address(0x1234);
        address recipient = address(0x9876);
        FoxgloveQuorumWallet w = new FoxgloveQuorumWallet(vm.addr(0x111), vm.addr(0x222), operator);
        vm.deal(address(w), 1 ether);
        vm.deal(recipient, 0);
        bytes32 hash = w.digest(recipient, 1 ether, 0);
        (uint8 v1, bytes32 r1, bytes32 s1) = vm.sign(0x111, hash);
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(0x222, hash);
        bytes memory altered = abi.encodePacked(r1, bytes32(CURVE_ORDER - uint256(s1)), v1 == 27 ? uint8(28) : uint8(27));
        bytes memory normal = abi.encodePacked(r2, s2, v2);
        vm.prank(operator);
        vm.expectRevert(IContract.InvalidSignature.selector);
        w.execute(payable(recipient), 1 ether, 0, altered, normal);
        require(w.nextNonce() == 0 && recipient.balance == 0 && address(w).balance == 1 ether);
    }
}
