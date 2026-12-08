// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarborQuorumWallet} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract HarborQuorumPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanChangeOperator() external {
        address signer = address(0xA11);
        address operator = address(0xB22);
        address outsider = address(0xC33);
        address[] memory signers = new address[](1);
        signers[0] = signer;
        HarborQuorumWallet wallet = new HarborQuorumWallet(signers, 1);
        wallet.setOperator(operator);

        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        wallet.setOperator(outsider);
        require(wallet.operator() == operator);

        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(signer);
        wallet.setOperator(signer);
        require(wallet.operator() == operator);

        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(operator);
        wallet.setOperator(address(0));
        require(wallet.operator() == operator);
    }
}
