// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RowanOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RevertingSeller {
    receive() external payable {
        revert("no eth");
    }
}

contract RowanOrderEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OrderOpened(
        uint256 indexed orderId,
        address indexed maker,
        uint128 totalUnits,
        uint256 unitPriceWei,
        uint256 escrowedAmount
    );
    event OrderSettled(
        uint256 indexed orderId,
        address indexed maker,
        address indexed seller,
        uint128 filledUnits,
        uint256 payout,
        uint128 remainingUnits
    );
    event OrderCancelled(uint256 indexed orderId, address indexed maker, uint256 refundedAmount);

    receive() external payable {}

    function testOpenOrderStoresEscrowAndEmits() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        vm.deal(address(this), 5 ether);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit OrderOpened(1, address(this), 2, 1 ether, 2 ether);
        uint256 orderId = escrow.openOrder{value: 2 ether}(2, 1 ether);

        require(orderId == 1, "order id");
        (address maker, uint256 price, uint128 units, uint256 held, bool isOpen) = escrow.getOrder(orderId);
        require(maker == address(this), "maker");
        require(price == 1 ether, "price");
        require(units == 2, "units");
        require(held == 2 ether, "held");
        require(isOpen, "open");
        require(escrow.nextOrderId() == 2, "next id");
        require(address(escrow).balance == 2 ether, "contract balance");
    }

    function testBatchSettlePartialFillEmitsAndReducesState() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        vm.deal(address(this), 4 ether);
        uint256 orderId = escrow.openOrder{value: 3 ether}(3, 1 ether);
        address payable seller = payable(address(0xBEEF));

        uint256[] memory ids = new uint256[](1);
        uint128[] memory fills = new uint128[](1);
        address payable[] memory sellers = new address payable[](1);
        ids[0] = orderId;
        fills[0] = 1;
        sellers[0] = seller;

        vm.expectEmit(true, true, true, true, address(escrow));
        emit OrderSettled(orderId, address(this), seller, 1, 1 ether, 2);
        escrow.batchSettle(ids, fills, sellers);

        (, , uint128 units, uint256 held, bool isOpen) = escrow.getOrder(orderId);
        require(units == 2, "remaining units");
        require(held == 2 ether, "remaining escrow");
        require(isOpen, "still open");
        require(seller.balance == 1 ether, "seller paid");
        require(address(escrow).balance == 2 ether, "escrow reduced");
    }

    function testBatchSettleCanProcessSeveralEntriesIncludingSameOrder() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        address makerTwo = address(0xCAFE);
        address payable sellerOne = payable(address(0x1111));
        address payable sellerTwo = payable(address(0x2222));
        address payable sellerThree = payable(address(0x3333));

        vm.deal(address(this), 5 ether);
        vm.deal(makerTwo, 5 ether);

        uint256 orderA = escrow.openOrder{value: 3 ether}(3, 1 ether);
        vm.prank(makerTwo);
        uint256 orderB = escrow.openOrder{value: 2 ether}(2, 1 ether);

        uint256[] memory ids = new uint256[](3);
        uint128[] memory fills = new uint128[](3);
        address payable[] memory sellers = new address payable[](3);
        ids[0] = orderA;
        fills[0] = 1;
        sellers[0] = sellerOne;
        ids[1] = orderB;
        fills[1] = 1;
        sellers[1] = sellerTwo;
        ids[2] = orderA;
        fills[2] = 1;
        sellers[2] = sellerThree;

        escrow.batchSettle(ids, fills, sellers);

        (, , uint128 unitsA, uint256 heldA, bool openA) = escrow.getOrder(orderA);
        (, , uint128 unitsB, uint256 heldB, bool openB) = escrow.getOrder(orderB);
        require(unitsA == 1, "orderA units");
        require(heldA == 1 ether, "orderA held");
        require(openA, "orderA open");
        require(unitsB == 1, "orderB units");
        require(heldB == 1 ether, "orderB held");
        require(openB, "orderB open");
        require(sellerOne.balance == 1 ether, "sellerOne paid");
        require(sellerTwo.balance == 1 ether, "sellerTwo paid");
        require(sellerThree.balance == 1 ether, "sellerThree paid");
        require(address(escrow).balance == 2 ether, "remaining escrow total");
    }

    function testCancelOrderRefundsMakerAndEmits() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        vm.deal(address(this), 3 ether);
        uint256 orderId = escrow.openOrder{value: 2 ether}(2, 1 ether);

        vm.expectEmit(true, true, false, true, address(escrow));
        emit OrderCancelled(orderId, address(this), 2 ether);
        escrow.cancelOrder(orderId);

        (, , uint128 units, uint256 held, bool isOpen) = escrow.getOrder(orderId);
        require(units == 0, "units cleared");
        require(held == 0, "escrow cleared");
        require(!isOpen, "closed");
        require(address(this).balance == 3 ether, "refund received");
        require(address(escrow).balance == 0, "no funds left");
    }

    function testIncorrectEscrowReverts() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        vm.deal(address(this), 2 ether);

        try escrow.openOrder{value: 1 ether}(2, 1 ether) {
            revert("expected IncorrectEscrow");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.IncorrectEscrow.selector)),
                "wrong error"
            );
        }
        require(escrow.nextOrderId() == 1, "next id unchanged");
    }

    function testEmptyBatchReverts() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        uint256[] memory ids = new uint256[](0);
        uint128[] memory fills = new uint128[](0);
        address payable[] memory sellers = new address payable[](0);

        try escrow.batchSettle(ids, fills, sellers) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)),
                "wrong error"
            );
        }
    }

    function testArrayLengthMismatchReverts() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        uint256[] memory ids = new uint256[](1);
        uint128[] memory fills = new uint128[](0);
        address payable[] memory sellers = new address payable[](1);
        ids[0] = 1;
        sellers[0] = payable(address(0x1234));

        try escrow.batchSettle(ids, fills, sellers) {
            revert("expected ArrayLengthMismatch");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ArrayLengthMismatch.selector)),
                "wrong error"
            );
        }
    }

    function testOverfillReverts() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        vm.deal(address(this), 2 ether);
        uint256 orderId = escrow.openOrder{value: 1 ether}(1, 1 ether);

        uint256[] memory ids = new uint256[](1);
        uint128[] memory fills = new uint128[](1);
        address payable[] memory sellers = new address payable[](1);
        ids[0] = orderId;
        fills[0] = 2;
        sellers[0] = payable(address(0x9999));

        try escrow.batchSettle(ids, fills, sellers) {
            revert("expected Overfill");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Overfill.selector)),
                "wrong error"
            );
        }
    }

    function testNotMakerRevertsOnCancel() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        address other = address(0xABCD);
        vm.deal(address(this), 2 ether);
        uint256 orderId = escrow.openOrder{value: 1 ether}(1, 1 ether);

        vm.prank(other);
        try escrow.cancelOrder(orderId) {
            revert("expected NotMaker");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotMaker.selector)),
                "wrong error"
            );
        }
    }

    function testTransferFailureInSettlementReverts() external {
        RowanOrderEscrow escrow = new RowanOrderEscrow();
        RevertingSeller seller = new RevertingSeller();
        vm.deal(address(this), 2 ether);
        uint256 orderId = escrow.openOrder{value: 1 ether}(1, 1 ether);

        uint256[] memory ids = new uint256[](1);
        uint128[] memory fills = new uint128[](1);
        address payable[] memory sellers = new address payable[](1);
        ids[0] = orderId;
        fills[0] = 1;
        sellers[0] = payable(address(seller));

        try escrow.batchSettle(ids, fills, sellers) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong error"
            );
        }

        (, , uint128 units, uint256 held, bool isOpen) = escrow.getOrder(orderId);
        require(units == 1, "units unchanged");
        require(held == 1 ether, "held unchanged");
        require(isOpen, "still open");
    }
}
