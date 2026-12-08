// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzExchangeReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract PropertyQuoteFeed {
    function latestPrice() external pure returns (uint256) { return 1e18; }
}

contract QuoteCallbackHelper {
    IContract private immutable reserve;
    bool private attempted;
    constructor(address reserve_) { reserve = IContract(reserve_); }
    function deposit() external payable { reserve.depositQuote{value: msg.value}(); }
    function redeem() external { reserve.redeemQuote(1 ether); }
    receive() external payable {
        if (!attempted) {
            attempted = true;
            try reserve.redeemQuote(1 ether) {} catch {}
        }
    }
}

contract QuartzExchangePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackCannotRedeemSameCreditTwice() external {
        PropertyQuoteFeed feed = new PropertyQuoteFeed();
        QuartzExchangeReserve reserve = new QuartzExchangeReserve(address(feed));
        address other = address(0xBEEF);
        vm.deal(other, 1 ether);
        vm.prank(other);
        reserve.depositQuote{value: 1 ether}();
        QuoteCallbackHelper holder = new QuoteCallbackHelper(address(reserve));
        vm.deal(address(this), 1 ether);
        holder.deposit{value: 1 ether}();
        holder.redeem();
        require(address(holder).balance == 1 ether, "credit paid more than once");
        require(reserve.creditOf(address(holder)) == 0);
        require(reserve.creditOf(other) == 1 ether);
        require(reserve.totalCredit() == 1 ether);
        require(address(reserve).balance == 1 ether);
    }
}
