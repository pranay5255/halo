// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarigoldRoyaltyRequestMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RejectingRoyaltyHelper {
    bool private acceptsNative;

    function acceptNative() external {
        acceptsNative = true;
    }

    function withdrawCredit(MarigoldRoyaltyRequestMarket market) external {
        market.withdrawRoyalty();
    }

    receive() external payable {
        if (!acceptsNative) revert("native payment declined");
    }
}

contract MarigoldRoyaltyRequestMarketPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant SELLER = address(0x5E11);
    address private constant FIRST_CREATOR = address(0xC001);
    address private constant SECOND_CREATOR = address(0xC002);
    address private constant BUYER = address(0xB001);
    address private constant RELAYER = address(0xA111);
    uint256 private constant TOKEN_ID = 91;
    uint256 private constant PRICE = 1 ether;
    uint64 private constant ROYALTY_BPS = 1000;

    function _requestedMarket(address firstCreator, address secondCreator)
        private
        returns (MarigoldRoyaltyRequestMarket market)
    {
        market = new MarigoldRoyaltyRequestMarket(
            SELLER,
            firstCreator,
            secondCreator,
            TOKEN_ID,
            PRICE,
            ROYALTY_BPS
        );
        vm.deal(BUYER, PRICE);
        vm.prank(BUYER);
        market.requestPurchase{value: PRICE}();
    }

    function testFirstCreatorDeliveryFailureStillSettlesAndPreservesCredit() external {
        RejectingRoyaltyHelper creator = new RejectingRoyaltyHelper();
        MarigoldRoyaltyRequestMarket market = _requestedMarket(
            address(creator),
            SECOND_CREATOR
        );

        vm.prank(RELAYER);
        market.executeSale();

        IContract.ListingView memory settled = market.listing();
        require(settled.settled, "sale must settle");
        require(!settled.requested, "request must be cleared");
        require(settled.pendingBuyer == address(0), "buyer must be cleared");
        require(SELLER.balance == 0.9 ether, "seller proceeds must be delivered");
        require(SECOND_CREATOR.balance == 0.05 ether, "other creator must be paid");
        require(address(creator).balance == 0, "declined delivery must not be credited as sent");
        require(
            market.royaltyOwed(address(creator)) == 0.05 ether,
            "declined share must remain withdrawable"
        );
        require(market.royaltyOwed(SECOND_CREATOR) == 0);
        require(address(market).balance == 0.05 ether, "ledger must remain funded");

        creator.acceptNative();
        creator.withdrawCredit(market);
        require(market.royaltyOwed(address(creator)) == 0, "credit must be cleared");
        require(address(creator).balance == 0.05 ether, "recorded share must be withdrawable");
        require(address(market).balance == 0, "withdrawal must release the recorded share");
    }

    function testSecondCreatorDeliveryFailureDoesNotUndoSettlement() external {
        RejectingRoyaltyHelper creator = new RejectingRoyaltyHelper();
        MarigoldRoyaltyRequestMarket market = _requestedMarket(
            FIRST_CREATOR,
            address(creator)
        );

        market.executeSale();

        IContract.ListingView memory settled = market.listing();
        require(settled.settled, "sale must settle after the second delivery declines");
        require(!settled.requested, "request must be cleared");
        require(FIRST_CREATOR.balance == 0.05 ether, "first creator share must remain paid");
        require(SELLER.balance == 0.9 ether, "seller must still be paid");
        require(
            market.royaltyOwed(address(creator)) == 0.05 ether,
            "second creator share must be recorded"
        );
        require(market.royaltyOwed(FIRST_CREATOR) == 0);
        require(address(market).balance == 0.05 ether, "only the recorded share must remain");
    }
}
