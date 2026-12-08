// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SequoiaQuorumConverter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract SequoiaQuorumConverterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlySignersCanContributeToQuorum() external {
        address signer = address(0xBEEF);
        address outsider = address(0xD00D);
        address[] memory members = new address[](2);
        members[0] = address(this);
        members[1] = signer;
        SequoiaQuorumConverter wallet = new SequoiaQuorumConverter(members, 2, address(0x100), address(0x200), address(0x300), address(0x400));
        wallet.propose(100, 0);
        wallet.approve(0);
        vm.expectRevert(IContract.NotSigner.selector);
        vm.prank(outsider);
        wallet.approve(0);
        require(!wallet.approved(0, outsider));
        (,, uint256 count, bool done) = wallet.proposal(0);
        require(count == 1 && !done);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        wallet.execute(0);
    }
}
