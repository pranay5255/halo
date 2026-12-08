// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CedarOperatorAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract RefusingBeneficiary {
    receive() external payable { revert(); }
}

contract CedarOperatorAuctionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSettlementPaymentFailurePreservesAuctionAndFunds() external {
        RefusingBeneficiary recipient = new RefusingBeneficiary();
        address operator = address(0x1234);
        address bidder = address(0xA11CE);
        CedarOperatorAuction a = new CedarOperatorAuction(operator, payable(address(recipient)));
        vm.deal(bidder, 1 ether);
        vm.prank(bidder);
        a.bid{value: 1 ether}();
        vm.prank(operator);
        (bool ok, bytes memory reason) = address(a).call(abi.encodeCall(IContract.settle, ()));
        require(!ok, "failed payment must revert");
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        require(!a.closed());
        require(a.highestBidder() == bidder && a.highestBid() == 1 ether);
        require(address(a).balance == 1 ether && address(recipient).balance == 0);
    }
}
