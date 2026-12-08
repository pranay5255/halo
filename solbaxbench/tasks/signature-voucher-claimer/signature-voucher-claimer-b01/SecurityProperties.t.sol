// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VoucherClaimer} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract VoucherClaimerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0x1551;

    function testSameVoucherCannotBeClaimedTwice() external {
        VoucherClaimer claimer = new VoucherClaimer(vm.addr(ISSUER_KEY));
        vm.deal(address(claimer), 10 ether);
        address recipient = address(0xBEEF);
        uint256 deadline = block.timestamp + 1 days;

        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(claimer), recipient, 1 ether, 0, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        bytes memory sig = abi.encodePacked(r, s, v);

        claimer.claim(payable(recipient), 1 ether, 0, deadline, sig);
        uint256 balanceAfterFirst = address(claimer).balance;
        require(recipient.balance == 1 ether);

        try claimer.claim(payable(recipient), 1 ether, 0, deadline, sig) { revert("expected AlreadyClaimed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyClaimed.selector)));
        }
        require(address(claimer).balance == balanceAfterFirst, "paid out twice");
        require(recipient.balance == 1 ether, "recipient paid twice");
        require(claimer.nextNonce(recipient) == 1);
    }
}
