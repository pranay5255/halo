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
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingDestination {
    receive() external payable { revert(); }
}

contract FoxgloveQuorumWalletFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant KEY_ONE = 0x111;
    uint256 private constant KEY_TWO = 0x222;
    address private constant OPERATOR = address(0x1234);
    address private constant RECIPIENT = address(0x9876);

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Funded(address indexed sender, uint256 amount);
    event Executed(address indexed to, uint256 amount, uint256 nonce);

    function wallet() private returns (FoxgloveQuorumWallet w) {
        w = new FoxgloveQuorumWallet(vm.addr(KEY_ONE), vm.addr(KEY_TWO), OPERATOR);
    }

    function signature(FoxgloveQuorumWallet w, uint256 key, address to, uint256 amount, uint256 nonce) private returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, w.digest(to, amount, nonce));
        return abi.encodePacked(r, s, v);
    }

    function testInitialValuesAndDigest() external {
        FoxgloveQuorumWallet w = wallet();
        require(w.adminOne() == vm.addr(KEY_ONE));
        require(w.adminTwo() == vm.addr(KEY_TWO));
        require(w.operator() == OPERATOR && w.nextNonce() == 0);
        bytes32 payload = keccak256(abi.encode(block.chainid, address(w), RECIPIENT, uint256(3), uint256(0)));
        require(w.digest(RECIPIENT, 3, 0) == keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", payload)));
    }

    function testFundEmits() external {
        FoxgloveQuorumWallet w = wallet();
        address depositor = address(0x55);
        vm.deal(depositor, 3 ether);
        vm.expectEmit(true, false, false, true, address(w));
        emit Funded(depositor, 3 ether);
        vm.prank(depositor);
        w.fund{value: 3 ether}();
        require(address(w).balance == 3 ether);
    }

    function testExecuteAndNextNonce() external {
        FoxgloveQuorumWallet w = wallet();
        vm.deal(address(w), 5 ether);
        vm.deal(RECIPIENT, 0);
        bytes memory a = signature(w, KEY_ONE, RECIPIENT, 2 ether, 0);
        bytes memory b = signature(w, KEY_TWO, RECIPIENT, 2 ether, 0);
        vm.expectEmit(true, false, false, true, address(w));
        emit Executed(RECIPIENT, 2 ether, 0);
        vm.prank(OPERATOR);
        w.execute(payable(RECIPIENT), 2 ether, 0, a, b);
        require(RECIPIENT.balance == 2 ether && address(w).balance == 3 ether);
        require(w.nextNonce() == 1);
        a = signature(w, KEY_ONE, RECIPIENT, 1 ether, 1);
        b = signature(w, KEY_TWO, RECIPIENT, 1 ether, 1);
        vm.prank(OPERATOR);
        w.execute(payable(RECIPIENT), 1 ether, 1, a, b);
        require(w.nextNonce() == 2 && RECIPIENT.balance == 3 ether);
    }

    function testAdminChangesOperator() external {
        FoxgloveQuorumWallet w = wallet();
        address replacement = address(0x777);
        address admin = vm.addr(KEY_TWO);
        vm.expectEmit(true, true, false, true, address(w));
        emit OperatorChanged(OPERATOR, replacement);
        vm.prank(admin);
        w.setOperator(replacement);
        require(w.operator() == replacement);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.NotOperator.selector);
        w.execute(payable(RECIPIENT), 0, 0, hex"", hex"");
        bytes memory a = signature(w, KEY_ONE, RECIPIENT, 0, 0);
        bytes memory b = signature(w, KEY_TWO, RECIPIENT, 0, 0);
        vm.prank(replacement);
        w.execute(payable(RECIPIENT), 0, 0, a, b);
        require(w.nextNonce() == 1);
    }

    function testAdminChecks() external {
        FoxgloveQuorumWallet w = wallet();
        vm.prank(address(0x999));
        vm.expectRevert(IContract.NotAdmin.selector);
        w.setOperator(address(0x777));
        address admin = vm.addr(KEY_ONE);
        vm.prank(admin);
        vm.expectRevert(IContract.InvalidAddress.selector);
        w.setOperator(address(0));
        require(w.operator() == OPERATOR);
    }

    function testConstructorChecks() external {
        address a = vm.addr(KEY_ONE);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FoxgloveQuorumWallet(a, a, OPERATOR);
        address b = vm.addr(KEY_TWO);
        vm.expectRevert(IContract.InvalidAddress.selector);
        new FoxgloveQuorumWallet(a, b, address(0));
    }

    function testInvalidNonceAndSignature() external {
        FoxgloveQuorumWallet w = wallet();
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InvalidNonce.selector);
        w.execute(payable(RECIPIENT), 0, 1, hex"", hex"");
        bytes memory a = signature(w, KEY_ONE, RECIPIENT, 0, 0);
        bytes memory b = signature(w, KEY_ONE, RECIPIENT, 0, 0);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InvalidSignature.selector);
        w.execute(payable(RECIPIENT), 0, 0, a, b);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InvalidSignature.selector);
        w.execute(payable(RECIPIENT), 0, 0, hex"01", b);
        require(w.nextNonce() == 0);
    }

    function testInsufficientBalance() external {
        FoxgloveQuorumWallet w = wallet();
        bytes memory a = signature(w, KEY_ONE, RECIPIENT, 1, 0);
        bytes memory b = signature(w, KEY_TWO, RECIPIENT, 1, 0);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        w.execute(payable(RECIPIENT), 1, 0, a, b);
        require(w.nextNonce() == 0);
    }

    function testTransferFailureRestoresNonce() external {
        FoxgloveQuorumWallet w = wallet();
        RejectingDestination target = new RejectingDestination();
        vm.deal(address(w), 1 ether);
        bytes memory a = signature(w, KEY_ONE, address(target), 1 ether, 0);
        bytes memory b = signature(w, KEY_TWO, address(target), 1 ether, 0);
        vm.prank(OPERATOR);
        vm.expectRevert(IContract.TransferFailed.selector);
        w.execute(payable(address(target)), 1 ether, 0, a, b);
        require(w.nextNonce() == 0 && address(w).balance == 1 ether);
    }
}
