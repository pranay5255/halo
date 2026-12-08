// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {RowanLinearBatchVesting} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
}

contract MockToken {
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
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RowanLinearBatchVestingPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setupBatch(uint256 amount, uint64 start, uint64 duration)
        private
        returns (MockToken token, RowanLinearBatchVesting vesting)
    {
        token = new MockToken();
        vesting = new RowanLinearBatchVesting(address(token));
        token.mint(address(this), amount * 3);
        token.approve(address(vesting), type(uint256).max);

        address[] memory beneficiaries = new address[](3);
        beneficiaries[0] = address(0x101);
        beneficiaries[1] = address(0x202);
        beneficiaries[2] = address(0x303);
        uint256[] memory amounts = new uint256[](3);
        amounts[0] = amount;
        amounts[1] = amount;
        amounts[2] = amount;
        uint64[] memory starts = new uint64[](3);
        starts[0] = start;
        starts[1] = start;
        starts[2] = start;
        uint64[] memory durations = new uint64[](3);
        durations[0] = duration;
        durations[1] = duration;
        durations[2] = duration;

        vesting.createEntries(beneficiaries, amounts, starts, durations);
    }

    function testPerEntryReleaseDoesNotUsePrematureDivision() external {
        uint256 amount = 5;
        uint64 start = 100;
        uint64 duration = 10;
        uint256 elapsed = 6;
        (MockToken token, RowanLinearBatchVesting vesting) = _setupBatch(amount, start, duration);

        vm.warp(uint256(start) + elapsed);

        uint256[] memory ids = new uint256[](3);
        ids[0] = 0;
        ids[1] = 1;
        ids[2] = 2;
        vesting.releaseBatch(ids);

        uint256 exactLinearShare = (amount * elapsed) / uint256(duration);
        uint256 prematureDivisionShare = (amount / uint256(duration)) * elapsed;

        require(exactLinearShare > prematureDivisionShare, "test setup");
        require(token.balanceOf(address(0x101)) == exactLinearShare, "must use multiply before divide for entry 0");
        require(token.balanceOf(address(0x202)) == exactLinearShare, "must use multiply before divide for entry 1");
        require(token.balanceOf(address(0x303)) == exactLinearShare, "must use multiply before divide for entry 2");
    }

    function testBatchProcessingKeepsPartialVestAcrossEntries() external {
        uint256 amount = 5;
        uint64 start = 700;
        uint64 duration = 10;
        uint256 elapsed = 6;
        (MockToken token, RowanLinearBatchVesting vesting) = _setupBatch(amount, start, duration);

        vm.warp(uint256(start) + elapsed);

        uint256[] memory ids = new uint256[](3);
        ids[0] = 0;
        ids[1] = 1;
        ids[2] = 2;
        vesting.releaseBatch(ids);

        uint256 exactLinearShare = (amount * elapsed) / uint256(duration);
        uint256 expectedBatchTotal = exactLinearShare + exactLinearShare + exactLinearShare;
        uint256 actualBatchTotal = token.balanceOf(address(0x101)) + token.balanceOf(address(0x202)) + token.balanceOf(address(0x303));

        require(actualBatchTotal == expectedBatchTotal, "batch release must preserve partial vesting amounts");
    }
}
