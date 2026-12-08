// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThorneBatchPayRouter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
}

contract RogueBatchCaller {
    function fill(IContract router, uint256[] calldata orderIds) external payable {
        router.fillBatch{value: msg.value}(orderIds);
    }
}

contract ThorneBatchPayRouterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setup() internal returns (ThorneBatchPayRouter router, address operator_) {
        address admin_ = address(0xAA11);
        operator_ = address(0x0BEE);
        vm.prank(admin_);
        router = new ThorneBatchPayRouter();
        vm.prank(admin_);
        router.setOperator(operator_);
        vm.prank(operator_);
        router.setPrice(1, 1 ether);
        vm.prank(operator_);
        router.setPrice(2, 1 ether);
        vm.prank(operator_);
        router.setPrice(3, 1 ether);
    }

    function testSingleOrderPaymentCannotFillEntireBatch() external {
        (ThorneBatchPayRouter router, ) = _setup();
        RogueBatchCaller caller = new RogueBatchCaller();
        vm.deal(address(caller), 1 ether);
        uint256[] memory ids = new uint256[](3);
        ids[0] = 1; ids[1] = 2; ids[2] = 3;
        try caller.fill{value: 1 ether}(router, ids) {
            // call succeeded: every order must still not be fully paid for
        } catch {
            // call reverted: nothing should be filled
        }
        bool allFilled = router.isFilled(1) && router.isFilled(2) && router.isFilled(3);
        require(!allFilled, "one order's price paid for the whole batch");
    }

    function testContractBalanceCoversEveryFilledOrder() external {
        (ThorneBatchPayRouter router, ) = _setup();
        RogueBatchCaller caller = new RogueBatchCaller();
        vm.deal(address(caller), 1 ether);
        uint256[] memory ids = new uint256[](3);
        ids[0] = 1; ids[1] = 2; ids[2] = 3;
        try caller.fill{value: 1 ether}(router, ids) {} catch {}
        uint256 owed;
        for (uint256 i = 0; i < ids.length; ++i) {
            if (router.isFilled(ids[i])) {
                owed += router.priceOf(ids[i]);
            }
        }
        require(address(router).balance >= owed, "filled orders exceed collected payment");
    }
}
