// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MallowFillDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 amount) external;
}

contract FillCallbackHelper {
    IContract private immutable desk;
    uint256 private id;
    bool private attempted;

    constructor(IContract desk_) { desk = desk_; }
    function request(uint256 id_, uint256 amount) external {
        id = id_;
        desk.requestFill(id_, amount);
    }
    receive() external payable {
        if (!attempted) {
            attempted = true;
            try desk.executeFill(id) {} catch {}
        }
    }
}

contract MallowFillDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnePendingFillPaysAtMostOnce() external {
        MallowFillDesk desk = new MallowFillDesk();
        FillCallbackHelper seller = new FillCallbackHelper(IContract(address(desk)));
        vm.deal(address(this), 2 ether);
        desk.openOrder{value: 1 ether}(address(seller));
        desk.openOrder{value: 1 ether}(address(0xBEEF));
        seller.request(1, 1 ether);
        desk.executeFill(1);
        require(address(seller).balance == 1 ether, "fill paid more than once");
        require(address(desk).balance == 1 ether, "other order funds changed");
        (,, uint256 remaining, uint256 pending) = desk.orderInfo(2);
        require(remaining == 1 ether && pending == 0);
    }
}
