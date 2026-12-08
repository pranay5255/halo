// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SycamoreVoucherBatch} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract MockBatchToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "bal");
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SycamoreVoucherBatchPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ISSUER_KEY = 0xA11CE;
    uint256 private constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function _malleableSignature(
        SycamoreVoucherBatch batch,
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) internal returns (bytes memory) {
        bytes32 digest = keccak256(
            abi.encode(block.chainid, address(batch), recipient, amount, nonce, deadline)
        );
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ISSUER_KEY, ethSigned);
        uint8 flippedV = v == 27 ? 28 : 27;
        bytes32 highS = bytes32(SECP256K1_N - uint256(s));
        return abi.encodePacked(r, highS, flippedV);
    }

    function testHighSSignatureIsRejected() external {
        MockBatchToken token = new MockBatchToken();
        SycamoreVoucherBatch batch = new SycamoreVoucherBatch(address(token), vm.addr(ISSUER_KEY), 500 ether);

        token.mint(address(this), 500 ether);
        token.approve(address(batch), 500 ether);
        batch.fund(100 ether);

        address recipient = address(0xBEEF);
        bytes[] memory signatures = new bytes[](1);
        signatures[0] = _malleableSignature(batch, recipient, 25 ether, 0, block.timestamp + 1 days);

        address[] memory recipients = new address[](1);
        recipients[0] = recipient;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 25 ether;
        uint256[] memory nonces = new uint256[](1);
        nonces[0] = 0;
        uint256[] memory deadlines = new uint256[](1);
        deadlines[0] = block.timestamp + 1 days;

        try batch.claimBatch(recipients, amounts, nonces, deadlines, signatures) {
            revert("accepted high-s signature");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }

        require(token.balanceOf(recipient) == 0);
        require(batch.nextNonce(recipient) == 0);
        require(batch.totalClaimed() == 0);
    }
}
