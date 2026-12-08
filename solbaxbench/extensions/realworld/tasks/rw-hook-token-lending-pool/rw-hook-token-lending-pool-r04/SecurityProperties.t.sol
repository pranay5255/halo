// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BrackenHookPool} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
}

interface ISenderHook {
    function onTokenTransfer(address from, address to, uint256 amount) external;
}

contract CallbackToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        if (to.code.length > 0) {
            try ISenderHook(to).onTokenTransfer(msg.sender, to, amount) {} catch {}
        }
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        if (from.code.length > 0) {
            try ISenderHook(from).onTokenTransfer(from, to, amount) {} catch {}
        }
        return true;
    }
}

contract RogueSupplier is ISenderHook {
    BrackenHookPool private immutable pool;
    bytes32 private requestId;
    uint256 public reentryCalls;

    constructor(BrackenHookPool pool_) {
        pool = pool_;
    }

    function request(uint256 amount) external returns (bytes32) {
        requestId = pool.requestSupply(amount);
        return requestId;
    }

    function run() external {
        pool.executeSupply(requestId);
    }

    function onTokenTransfer(address, address, uint256) external override {
        reentryCalls += 1;
        try pool.executeSupply(requestId) {} catch {}
    }
}

contract BrackenHookPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackDuringSupplyExecutionCannotDoubleCountRequest() external {
        CallbackToken token = new CallbackToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 100);
        vm.warp(1000);
        RogueSupplier rogue = new RogueSupplier(pool);
        bytes32 id = rogue.request(7e18);
        token.mint(address(rogue), 21e18);
        vm.warp(1100);
        rogue.run();
        require(rogue.reentryCalls() == 1, "token callback should fire once during the pull");
        require(pool.balanceOf(address(rogue)) == 7e18, "recorded balance must equal the single executed request");
        require(pool.totalDeposited() == 7e18, "total must equal the single executed request");
        (, , bool executed) = pool.supplyRequest(id);
        require(executed, "request must be marked executed exactly once");
    }

    function testPoolTokenHoldingsMatchRecordedTotalAfterCallbackSupply() external {
        CallbackToken token = new CallbackToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 100);
        vm.warp(500);
        RogueSupplier rogue = new RogueSupplier(pool);
        rogue.request(5e18);
        token.mint(address(rogue), 15e18);
        vm.warp(600);
        rogue.run();
        require(token.balanceOf(address(pool)) == pool.totalDeposited(), "pool token holdings must match recorded total");
        require(pool.totalDeposited() == 5e18, "exactly one request worth of tokens must be recorded");
    }
}
