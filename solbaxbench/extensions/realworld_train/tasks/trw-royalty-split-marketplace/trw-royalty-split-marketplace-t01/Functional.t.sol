// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MarigoldRoyaltyRequestMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingPaymentHelper {
    receive() external payable {
        revert("native payment declined");
    }
}

contract MarigoldRoyaltyRequestMarketFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event PurchaseRequested(address indexed buyer, uint256 tokenId, uint256 price);
    event SaleSettled(
        address indexed buyer,
        address indexed seller,
        uint256 tokenId,
        uint256 sellerProceeds,
        uint256 royaltyTotal
    );

    address private constant SELLER = address(0x5E11);
    address private constant CREATOR_ONE = address(0xC001);
    address private constant CREATOR_TWO = address(0xC002);
    address private constant BUYER = address(0xB001);
    address private constant OTHER_BUYER = address(0xB002);
    address private constant RELAYER = address(0xA111);
    uint256 private constant TOKEN_ID = 77;
    uint256 private constant PRICE = 1 ether;
    uint64 private constant ROYALTY_BPS = 1000;

    function _defaultMarket() private returns (MarigoldRoyaltyRequestMarket market) {
        return new MarigoldRoyaltyRequestMarket(
            SELLER,
            CREATOR_ONE,
            CREATOR_TWO,
            TOKEN_ID,
            PRICE,
            ROYALTY_BPS
        );
    }

    function _market(uint256 price, uint64 royaltyBps)
        private
        returns (MarigoldRoyaltyRequestMarket market)
    {
        return new MarigoldRoyaltyRequestMarket(
            SELLER,
            CREATOR_ONE,
            CREATOR_TWO,
            TOKEN_ID,
            price,
            royaltyBps
        );
    }

    function _rejectingSellerMarket()
        private
        returns (MarigoldRoyaltyRequestMarket market)
    {
        RejectingPaymentHelper seller = new RejectingPaymentHelper();
        return new MarigoldRoyaltyRequestMarket(
            address(seller),
            CREATOR_ONE,
            CREATOR_TWO,
            TOKEN_ID,
            PRICE,
            ROYALTY_BPS
        );
    }

    function _requestDefault(MarigoldRoyaltyRequestMarket market) private {
        vm.deal(BUYER, PRICE);
        vm.prank(BUYER);
        market.requestPurchase{value: PRICE}();
    }

    function testRequestPurchaseRecordsListingAndEmits() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        IContract.ListingView memory initial = market.listing();
        require(initial.seller == SELLER);
        require(initial.tokenId == TOKEN_ID);
        require(initial.price == PRICE);
        require(initial.royaltyBps == ROYALTY_BPS);
        require(initial.pendingBuyer == address(0));
        require(!initial.requested && !initial.settled);

        vm.deal(BUYER, PRICE);
        vm.expectEmit(true, false, false, true, address(market));
        emit PurchaseRequested(BUYER, TOKEN_ID, PRICE);
        vm.prank(BUYER);
        market.requestPurchase{value: PRICE}();

        IContract.ListingView memory pending = market.listing();
        require(pending.pendingBuyer == BUYER);
        require(pending.requested && !pending.settled);
        require(address(market).balance == PRICE);
        require(SELLER.balance == 0);
    }

    function testExecuteSalePaysAllPartiesAndEmits() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        _requestDefault(market);

        vm.expectEmit(true, true, false, true, address(market));
        emit SaleSettled(BUYER, SELLER, TOKEN_ID, 0.9 ether, 0.1 ether);
        vm.prank(RELAYER);
        market.executeSale();

        require(SELLER.balance == 0.9 ether);
        require(CREATOR_ONE.balance == 0.05 ether);
        require(CREATOR_TWO.balance == 0.05 ether);
        require(market.royaltyOwed(CREATOR_ONE) == 0);
        require(market.royaltyOwed(CREATOR_TWO) == 0);
        require(address(market).balance == 0);

        IContract.ListingView memory settled = market.listing();
        require(settled.settled && !settled.requested);
        require(settled.pendingBuyer == address(0));
        require(settled.seller == SELLER && settled.price == PRICE);
    }

    function testZeroRoyaltyRateSendsFullPriceToSeller() external {
        MarigoldRoyaltyRequestMarket market = _market(PRICE, 0);
        _requestDefault(market);
        market.executeSale();

        require(SELLER.balance == PRICE);
        require(CREATOR_ONE.balance == 0);
        require(CREATOR_TWO.balance == 0);
        require(address(market).balance == 0);
        IContract.ListingView memory settled = market.listing();
        require(settled.settled);
    }

    function testFullRoyaltyRateSkipsZeroSellerProceeds() external {
        MarigoldRoyaltyRequestMarket market = _market(PRICE, 10_000);
        _requestDefault(market);
        market.executeSale();

        require(SELLER.balance == 0);
        require(CREATOR_ONE.balance == 0.5 ether);
        require(CREATOR_TWO.balance == 0.5 ether);
        require(address(market).balance == 0);
        IContract.ListingView memory settled = market.listing();
        require(settled.settled);
    }

    function testOddRoyaltyAssignsRemainderToSecondCreator() external {
        MarigoldRoyaltyRequestMarket market = _market(110, 1000);
        vm.deal(BUYER, 110);
        vm.prank(BUYER);
        market.requestPurchase{value: 110}();
        market.executeSale();

        require(SELLER.balance == 99);
        require(CREATOR_ONE.balance == 5);
        require(CREATOR_TWO.balance == 6);
        require(address(market).balance == 0);
    }

    function testSecondRequestRevertsWithoutReplacingBuyer() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        _requestDefault(market);
        vm.deal(OTHER_BUYER, PRICE);
        vm.prank(OTHER_BUYER);

        try market.requestPurchase{value: PRICE}() {
            revert("expected PurchaseAlreadyRequested");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.PurchaseAlreadyRequested.selector))
            );
        }

        IContract.ListingView memory pending = market.listing();
        require(pending.pendingBuyer == BUYER);
        require(pending.requested && !pending.settled);
        require(address(market).balance == PRICE);
    }

    function testIncorrectPaymentRevertsWithAmounts() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        vm.deal(BUYER, PRICE);
        vm.prank(BUYER);

        try market.requestPurchase{value: PRICE - 1}() {
            revert("expected IncorrectPayment");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(
                        abi.encodeWithSelector(
                            IContract.IncorrectPayment.selector,
                            PRICE,
                            PRICE - 1
                        )
                    )
            );
        }

        IContract.ListingView memory pending = market.listing();
        require(!pending.requested);
        require(pending.pendingBuyer == address(0));
        require(address(market).balance == 0);
    }

    function testExecuteWithoutRequestReverts() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        try market.executeSale() {
            revert("expected NoPendingPurchase");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.NoPendingPurchase.selector))
            );
        }
        require(!market.listing().settled);
    }

    function testSettledListingRejectsNewRequestAndExecution() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        _requestDefault(market);
        market.executeSale();
        vm.deal(OTHER_BUYER, PRICE);
        vm.prank(OTHER_BUYER);

        try market.requestPurchase{value: PRICE}() {
            revert("expected ListingSettled");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.ListingSettled.selector))
            );
        }

        try market.executeSale() {
            revert("expected NoPendingPurchase");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.NoPendingPurchase.selector))
            );
        }
        require(address(market).balance == 0);
    }

    function testWithdrawWithoutRoyaltyReverts() external {
        MarigoldRoyaltyRequestMarket market = _defaultMarket();
        vm.prank(CREATOR_ONE);
        try market.withdrawRoyalty() {
            revert("expected NoRoyalty");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.NoRoyalty.selector))
            );
        }
        require(market.royaltyOwed(CREATOR_ONE) == 0);
    }

    function testSellerTransferFailureRestoresPendingRequest() external {
        MarigoldRoyaltyRequestMarket market = _rejectingSellerMarket();
        _requestDefault(market);

        try market.executeSale() {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) ==
                    keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector))
            );
        }

        IContract.ListingView memory pending = market.listing();
        require(pending.requested && !pending.settled);
        require(pending.pendingBuyer == BUYER);
        require(CREATOR_ONE.balance == 0);
        require(CREATOR_TWO.balance == 0);
        require(address(market).balance == PRICE);
    }
}
