// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SorrelTierRestakePool} from "../src/Submission.sol";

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

contract SorrelTierRestakePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant FIRST = address(0xF1257);
    address private constant SECOND = address(0x5EC0D);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant OPERATOR = address(0xCAFE);
    address private constant RECIPIENT = address(0xDEAD);

    function testDirectTransferKeepsShareQuoteAndLaterDelegatorValue() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(FIRST, 1);
        token.mint(SECOND, 5000);

        vm.prank(FIRST);
        pool.delegate(1);
        require(pool.convertToAssets(pool.balanceOf(FIRST)) == 1);

        token.mint(address(pool), 10000);
        require(pool.totalStake() == 1);
        require(pool.totalShares() == 1000);
        require(pool.convertToAssets(pool.balanceOf(FIRST)) == 1);

        vm.prank(SECOND);
        pool.delegate(5000);
        uint256 shareAmount = pool.balanceOf(SECOND);
        require(shareAmount > 0);
        vm.prank(SECOND);
        pool.requestExit(shareAmount);
        require(pool.settleExit(0) >= 4950);
    }

    function testSlashRepricesQueuedClaimsAndRoundsFeeDown() external {
        MockERC20 token = new MockERC20();
        SorrelTierRestakePool pool = new SorrelTierRestakePool(address(token), OPERATOR, RECIPIENT);
        token.mint(ALICE, 199);
        token.mint(BOB, 201);

        vm.prank(ALICE);
        pool.delegate(199);
        vm.prank(BOB);
        pool.delegate(201);
        vm.prank(ALICE);
        pool.requestExit(199000);
        vm.prank(BOB);
        pool.requestExit(201000);
        require(pool.convertToAssets(199000) == 199);

        vm.prank(OPERATOR);
        pool.reportSlash(101);
        require(pool.totalStake() == 299);
        require(pool.queuedShares() == 400000);
        require(pool.convertToAssets(199000) == 148);
        require(pool.convertToAssets(201000) == 150);
        require(
            pool.convertToAssets(199000) + pool.convertToAssets(201000) <= pool.totalStake()
        );

        uint256 firstPayout = pool.settleExit(0);
        require(firstPayout == 147);
        require(pool.totalStake() == 151);
        require(pool.convertToAssets(201000) == 151);
        require(pool.convertToAssets(201000) <= pool.totalStake());
        require(pool.settleExit(1) == 150);
        require(pool.totalStake() == 0);
        require(pool.totalShares() == 0);
        require(pool.queuedShares() == 0);
        require(pool.commission() == 2);
        require(token.balanceOf(address(pool)) == 2);
    }
}
