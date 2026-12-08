// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowBatchStakePool} from "../src/Submission.sol";

contract FalseReturnToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        from;
        to;
        amount;
        return false;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract WillowBatchStakePoolPropertiesTest {
    function testStakeBatchRevertsOrCreatesNoEntriesWhenTokenPullReportsFailure() external {
        FalseReturnToken token = new FalseReturnToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 100 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 1 ether;
        amounts[1] = 2 ether;
        amounts[2] = 3 ether;

        bool reverted;
        try pool.stakeBatch(amounts) {
        } catch (bytes memory reason) {
            reverted = true;
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TokenTransferFailed.selector)), "wrong error");
        }

        if (!reverted) {
            require(pool.entryCount(address(this)) == 0, "entries created without token transfer");
            require(token.balanceOf(address(pool)) == 0, "pool received no tokens");
        }
    }
}
