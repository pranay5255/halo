// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MyrtleProofDistributor} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract MyrtleProofDistributorPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testAmountAboveRecordCapacityIsRejected() external {
        uint256 amount = uint256(type(uint128).max) + 1;
        bytes32 root = keccak256(abi.encode(uint256(42), address(this), amount));
        MyrtleProofDistributor d = new MyrtleProofDistributor(address(0x1234), root, amount);
        bytes32[] memory proof = new bytes32[](0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        d.request(42, amount, proof);
        require(d.requestedTotal() == 0);
        (,, bool requested,) = d.requestInfo(42);
        require(!requested);
    }
}
