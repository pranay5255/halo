// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PalisadeBatchWallet} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract PropertyBatchReceiver {
    uint256 public calls;
    uint256 public totalValue;

    function collect() external payable {
        calls += 1;
        totalValue += msg.value;
    }
}

contract PalisadeBatchWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant KEY1 = 0xA11;
    uint256 private constant KEY2 = 0xB22;
    uint256 private constant KEY3 = 0xC33;

    function _signers() internal returns (address[] memory signers) {
        signers = new address[](3);
        signers[0] = vm.addr(KEY1);
        signers[1] = vm.addr(KEY2);
        signers[2] = vm.addr(KEY3);
    }

    function _digest(
        PalisadeBatchWallet wallet,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory payloads,
        uint256 batchNonce,
        uint256 deadline
    ) internal view returns (bytes32) {
        bytes32[] memory payloadHashes = new bytes32[](payloads.length);
        for (uint256 i = 0; i < payloads.length; i++) {
            payloadHashes[i] = keccak256(payloads[i]);
        }
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(wallet), batchNonce, deadline, targets, values, payloadHashes)
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function testApprovedBatchNonceCannotBeUsedTwice() external {
        PalisadeBatchWallet wallet = new PalisadeBatchWallet(_signers(), 2);
        vm.deal(address(this), 3 ether);
        wallet.fund{value: 2 ether}();

        PropertyBatchReceiver receiver = new PropertyBatchReceiver();
        address[] memory targets = new address[](1);
        targets[0] = address(receiver);
        uint256[] memory values = new uint256[](1);
        values[0] = 1 ether;
        bytes[] memory payloads = new bytes[](1);
        payloads[0] = abi.encodeWithSelector(PropertyBatchReceiver.collect.selector);

        uint256 batchNonce = 44;
        uint256 deadline = block.timestamp + 1 days;
        bytes32 ethSigned = _digest(wallet, targets, values, payloads, batchNonce, deadline);
        (uint8 v1, bytes32 r1, bytes32 s1) = vm.sign(KEY1, ethSigned);
        (uint8 v2, bytes32 r2, bytes32 s2) = vm.sign(KEY2, ethSigned);
        bytes[] memory signatures = new bytes[](2);
        signatures[0] = abi.encodePacked(r1, s1, v1);
        signatures[1] = abi.encodePacked(r2, s2, v2);

        wallet.executeBatch(targets, values, payloads, batchNonce, deadline, signatures);
        require(receiver.calls() == 1, "first execution missing");
        require(receiver.totalValue() == 1 ether, "first value missing");
        require(wallet.nonceConsumed(batchNonce), "nonce should be marked used");

        try wallet.executeBatch(targets, values, payloads, batchNonce, deadline, signatures) {
            revert("expected NonceAlreadyUsed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NonceAlreadyUsed.selector)),
                "wrong error"
            );
        }

        require(receiver.calls() == 1, "batch executed twice");
        require(receiver.totalValue() == 1 ether, "value sent twice");
        require(address(wallet).balance == 1 ether, "wallet paid twice");
    }
}
