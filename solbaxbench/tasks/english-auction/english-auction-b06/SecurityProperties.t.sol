// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JuniperBatchAuction} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RejectingReceiverHelper {
    receive() external payable {
        revert("no receive");
    }
}

contract SecurityPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchPayoutContinuesAfterOneRecipientFails() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0xABCD), uint64(block.timestamp + 1 days));
        RejectingReceiverHelper rejecting = new RejectingReceiverHelper();
        address payable goodRecipient = payable(address(0xBEEF));
        address winner = address(0xCAFE);

        address[] memory bidders = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        bidders[0] = address(rejecting);
        bidders[1] = goodRecipient;
        bidders[2] = winner;
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;
        amounts[2] = 3 ether;

        vm.deal(address(this), 6 ether);
        auction.placeBidBatch{value: 6 ether}(bidders, amounts);

        address[] memory recipients = new address[](2);
        recipients[0] = address(rejecting);
        recipients[1] = goodRecipient;

        uint256 goodBefore = goodRecipient.balance;
        try auction.batchPayout(recipients) {} catch {}

        require(auction.claimable(address(rejecting)) == 1 ether, "failed recipient should keep claimable");
        require(auction.claimable(goodRecipient) == 0, "later good recipient should still be paid");
        require(goodRecipient.balance == goodBefore + 2 ether, "good recipient did not receive payout");
    }

    function testBatchPayoutDoesNotRevertWholeSweepOnSingleFailure() external {
        JuniperBatchAuction auction = new JuniperBatchAuction(address(0x1234), uint64(block.timestamp + 1 days));
        RejectingReceiverHelper rejecting = new RejectingReceiverHelper();
        address goodRecipient = address(0x7777);
        address winner = address(0x8888);

        address[] memory bidders = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        bidders[0] = address(rejecting);
        bidders[1] = goodRecipient;
        bidders[2] = winner;
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;
        amounts[2] = 3 ether;

        vm.deal(address(this), 6 ether);
        auction.placeBidBatch{value: 6 ether}(bidders, amounts);

        address[] memory recipients = new address[](2);
        recipients[0] = address(rejecting);
        recipients[1] = goodRecipient;

        uint256 goodBefore = goodRecipient.balance;
        bool reverted;
        try auction.batchPayout(recipients) {
            reverted = false;
        } catch {
            reverted = true;
        }

        require(!reverted, "batch payout should not revert because one recipient fails");
        require(auction.claimable(address(rejecting)) == 1 ether, "failed recipient must keep its credit");
        require(auction.claimable(goodRecipient) == 0, "payable recipient must be credited out");
        require(goodRecipient.balance == goodBefore + 2 ether, "payable recipient must receive its full credit");
        require(auction.highestBidder() == winner, "top bidder must be unchanged");
        require(auction.highestBid() == 3 ether, "top bid must be unchanged");
    }
}
