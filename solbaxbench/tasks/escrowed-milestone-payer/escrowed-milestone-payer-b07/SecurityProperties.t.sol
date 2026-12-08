// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordQuoteEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
}

contract PropertyQuoteFeed {
    function price() external pure returns (uint256) { return 1 ether; }
}

contract ClaimCallbackHelper {
    FjordQuoteEscrow private immutable escrow;
    bool private attempted;
    constructor(FjordQuoteEscrow target) { escrow = target; }
    function take(uint256 id) external { escrow.claim(id); }
    receive() external payable {
        if (!attempted) {
            attempted = true;
            try escrow.claim(1) {} catch {}
        }
    }
}

contract FjordQuotePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testClaimCannotPaySameMilestoneTwice() external {
        PropertyQuoteFeed feed = new PropertyQuoteFeed();
        FjordQuoteEscrow escrow = new FjordQuoteEscrow(address(feed));
        ClaimCallbackHelper recipient = new ClaimCallbackHelper(escrow);
        vm.deal(address(this), 3 ether);
        escrow.create{value: 1 ether}(1, address(recipient), 1 ether);
        escrow.create{value: 2 ether}(2, address(0xBEEF), 1 ether);
        escrow.accept(1);
        recipient.take(1);
        require(address(recipient).balance == 1 ether, "milestone paid more than once");
        require(address(escrow).balance == 2 ether, "other funding impaired");
        (,,,,,,bool paid,) = escrow.milestone(1);
        require(paid, "payment not recorded");
    }
}
