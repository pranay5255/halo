// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrioleConsensusWallet} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract OrioleConsensusWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function testHighSAlternativeCannotApprove() external {
        address account = vm.addr(11);
        address[] memory accounts = new address[](1);
        accounts[0] = account;
        OrioleConsensusWallet wallet = new OrioleConsensusWallet(accounts, 1);
        vm.prank(account);
        uint256 id = wallet.propose(payable(address(0xBEEF)), 1 ether);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(11, wallet.approvalDigest(id));
        bytes32 highS = bytes32(ORDER - uint256(s));
        uint8 flippedV = v == 27 ? 28 : 27;
        vm.expectRevert(IContract.InvalidSignature.selector);
        wallet.approve(id, flippedV, r, highS);
        require(!wallet.approved(id, account));
        (,, uint256 count, bool done) = wallet.request(id);
        require(count == 0 && !done);
        wallet.approve(id, v, r, s);
        require(wallet.approved(id, account));
    }
}
