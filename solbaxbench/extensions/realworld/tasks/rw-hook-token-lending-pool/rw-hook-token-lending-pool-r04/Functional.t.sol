// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BrackenHookPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PlainToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BrackenHookPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event SupplyRequested(bytes32 indexed id, address indexed user, uint256 amount, uint256 unlockAt);
    event SupplyExecuted(bytes32 indexed id, address indexed user, uint256 amount);
    event WithdrawRequested(bytes32 indexed id, address indexed user, uint256 amount, uint256 unlockAt);
    event WithdrawExecuted(bytes32 indexed id, address indexed user, uint256 amount);

    function testRequestSupplyStoresRequestAndEmits() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 100);
        vm.warp(1000);
        bytes32 expectedId = keccak256(abi.encodePacked(address(this), uint256(5e18), uint256(1000), uint256(0)));
        vm.expectEmit(true, true, false, true, address(pool));
        emit SupplyRequested(expectedId, address(this), 5e18, 1100);
        bytes32 id = pool.requestSupply(5e18);
        require(id == expectedId);
        (uint256 amount, uint256 unlockAt, bool executed) = pool.supplyRequest(id);
        require(amount == 5e18 && unlockAt == 1100 && !executed);
        require(pool.token() == address(token));
        require(pool.delay() == 100);
    }

    function testExecuteSupplyAfterDelayCreditsAndPullsTokens() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 100);
        token.mint(address(this), 10e18);
        vm.warp(1000);
        bytes32 id = pool.requestSupply(4e18);
        vm.warp(1100);
        vm.expectEmit(true, true, false, true, address(pool));
        emit SupplyExecuted(id, address(this), 4e18);
        pool.executeSupply(id);
        require(pool.balanceOf(address(this)) == 4e18);
        require(pool.totalDeposited() == 4e18);
        require(token.balanceOf(address(pool)) == 4e18);
        require(token.balanceOf(address(this)) == 6e18);
        (, , bool executed) = pool.supplyRequest(id);
        require(executed);
    }

    function testExecuteWithdrawAfterDelaySendsTokensAndDebits() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 50);
        token.mint(address(this), 10e18);
        vm.warp(10);
        bytes32 sid = pool.requestSupply(8e18);
        vm.warp(60);
        pool.executeSupply(sid);
        vm.warp(200);
        bytes32 expectedWid = keccak256(abi.encodePacked(address(this), uint256(3e18), uint256(200), uint256(1), "withdraw"));
        vm.expectEmit(true, true, false, true, address(pool));
        emit WithdrawRequested(expectedWid, address(this), 3e18, 250);
        bytes32 wid = pool.requestWithdraw(3e18);
        require(wid == expectedWid);
        vm.warp(250);
        vm.expectEmit(true, true, false, true, address(pool));
        emit WithdrawExecuted(wid, address(this), 3e18);
        pool.executeWithdraw(wid);
        require(pool.balanceOf(address(this)) == 5e18);
        require(pool.totalDeposited() == 5e18);
        require(token.balanceOf(address(this)) == 5e18);
        require(token.balanceOf(address(pool)) == 5e18);
    }

    function testMultipleActorsAreTrackedSeparately() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 10);
        address other = address(0xBEEF);
        token.mint(address(this), 6e18);
        token.mint(other, 7e18);
        vm.warp(1);
        bytes32 idA = pool.requestSupply(6e18);
        vm.prank(other);
        bytes32 idB = pool.requestSupply(7e18);
        vm.warp(11);
        pool.executeSupply(idA);
        vm.prank(other);
        pool.executeSupply(idB);
        require(pool.balanceOf(address(this)) == 6e18);
        require(pool.balanceOf(other) == 7e18);
        require(pool.totalDeposited() == 13e18);
        require(token.balanceOf(address(pool)) == 13e18);
    }

    function testZeroRequestSupplyReverts() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 10);
        try pool.requestSupply(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testZeroRequestWithdrawReverts() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 10);
        try pool.requestWithdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testWithdrawRequestAboveBalanceReverts() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 10);
        try pool.requestWithdraw(1e18) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
    }

    function testExecuteBeforeDelayReverts() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 1000);
        token.mint(address(this), 5e18);
        bytes32 id = pool.requestSupply(5e18);
        try pool.executeSupply(id) { revert("expected DelayNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotElapsed.selector)));
        }
    }

    function testUnknownAndDoubleExecutionRevert() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 1);
        token.mint(address(this), 5e18);
        bytes32 unknown = keccak256("nope");
        try pool.executeSupply(unknown) { revert("expected UnknownRequest"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnknownRequest.selector)));
        }
        bytes32 id = pool.requestSupply(5e18);
        vm.warp(block.timestamp + 1);
        pool.executeSupply(id);
        try pool.executeSupply(id) { revert("expected RequestAlreadyExecuted"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestAlreadyExecuted.selector)));
        }
    }

    function testHookCallbackFromNonTokenReverts() external {
        PlainToken token = new PlainToken();
        BrackenHookPool pool = new BrackenHookPool(address(token), 1);
        try pool.onHookTransfer(address(this), address(this), 1) { revert("expected NotToken"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotToken.selector)));
        }
    }
}
