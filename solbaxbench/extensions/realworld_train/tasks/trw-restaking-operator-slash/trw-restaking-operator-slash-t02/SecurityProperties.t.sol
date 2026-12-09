// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RowanRestakeSharePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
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

contract RowanRestakeSharePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct Fixture {
        MockERC20 token;
        RowanRestakeSharePool pool;
        address operator;
        address sink;
    }

    function _fixture() private returns (Fixture memory f) {
        f.token = new MockERC20();
        f.operator = address(0x0B0B);
        f.sink = address(0x51A5);
        f.pool = new RowanRestakeSharePool(address(f.token), f.operator, f.sink);
    }

    function _delegate(Fixture memory f, address who, uint256 assets) private returns (uint256) {
        f.token.mint(who, assets);
        vm.prank(who);
        return f.pool.delegate(assets);
    }

    function testDirectTransferPreservesLaterDelegatorValue() external {
        Fixture memory f = _fixture();
        _delegate(f, address(0xF1257A), 1);
        f.token.mint(address(f.pool), 1000000);
        require(f.pool.totalStaked() == 1 && f.pool.effectiveStake() == 1);
        _delegate(f, address(0x5EC0D), 5000);
        uint256 minted = f.pool.balanceOf(address(0x5EC0D));
        require(minted > 0);
        require(f.pool.totalStaked() == 5001);
        vm.prank(address(0x5EC0D));
        f.pool.requestExit(minted);
        vm.prank(address(0x5EC0D));
        require(f.pool.claimExit() >= 4950);
    }

    function testReportedSlashSetsFloorRoundedEntryAndExitQuotes() external {
        Fixture memory f = _fixture();
        address alice = address(0xA11CE);
        _delegate(f, alice, 1000);
        vm.prank(alice);
        f.pool.requestExit(400000);
        vm.prank(f.operator);
        f.pool.reportSlash(201);
        uint256 quoted = f.pool.previewExit(400000);
        require(f.pool.effectiveStake() == 799);
        require(quoted == 319);
        require(quoted * 1001000 <= 320000000);
        require((quoted + 1) * 1001000 > 320000000);
        require(f.pool.convertToShares(1) == 1251);
        vm.prank(alice);
        require(f.pool.claimExit() == quoted);
        require(f.pool.totalStaked() == 681);
        require(f.pool.totalShares() == 600000);
        require(f.token.balanceOf(alice) == 319);
        f.pool.applySlash();
        require(f.pool.totalStaked() == 480);
        require(f.token.balanceOf(address(f.pool)) == 480);
        require(f.token.balanceOf(f.sink) == 201);
    }
}
