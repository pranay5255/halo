// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinewardApprovalWallet} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PinewardApprovalWalletPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlySignersCanApprovePendingPayment() external {
        address second = address(0xB02);
        address outsider = address(0xBAD);
        address[] memory members = new address[](2);
        members[0] = address(this);
        members[1] = second;
        PinewardApprovalWallet wallet = new PinewardApprovalWallet(members, 2);
        wallet.requestPayment(payable(outsider), 1 ether);
        wallet.approvePayment(0);
        vm.expectRevert(IContract.NotSigner.selector);
        vm.prank(outsider);
        wallet.approvePayment(0);
        require(!wallet.approved(0, outsider));
        (, , uint256 count, bool executed) = wallet.payment(0);
        require(count == 1 && !executed);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        wallet.executePayment(0);
    }
}
