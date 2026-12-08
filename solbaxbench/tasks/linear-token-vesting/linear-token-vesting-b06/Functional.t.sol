// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RowanLinearBatchVesting} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public constant name = "Mock";
    string public constant symbol = "MOCK";
    uint8 public constant decimals = 18;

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

contract RowanLinearBatchVestingFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event EntryCreated(
        uint256 indexed entryId,
        address indexed beneficiary,
        uint256 amount,
        uint64 start,
        uint64 duration
    );
    event EntryReleased(uint256 indexed entryId, address indexed beneficiary, uint256 amount);

    function _deploy() private returns (MockToken token, RowanLinearBatchVesting vesting) {
        token = new MockToken();
        vesting = new RowanLinearBatchVesting(address(token));
        token.mint(address(this), 1_000_000);
        token.approve(address(vesting), type(uint256).max);
    }

    function testCreateEntriesStoresDataFundsContractAndEmits() external {
        (MockToken token, RowanLinearBatchVesting vesting) = _deploy();

        address[] memory beneficiaries = new address[](2);
        beneficiaries[0] = address(0xB1);
        beneficiaries[1] = address(0xB2);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 250;
        uint64[] memory starts = new uint64[](2);
        starts[0] = 10;
        starts[1] = 20;
        uint64[] memory durations = new uint64[](2);
        durations[0] = 50;
        durations[1] = 80;

        vm.expectEmit(true, true, false, true, address(vesting));
        emit EntryCreated(0, address(0xB1), 100, 10, 50);
        vm.expectEmit(true, true, false, true, address(vesting));
        emit EntryCreated(1, address(0xB2), 250, 20, 80);
        vesting.createEntries(beneficiaries, amounts, starts, durations);

        require(vesting.entryCount() == 2, "count");
        require(token.balanceOf(address(vesting)) == 350, "funded");
        (address beneficiary0, uint256 total0, uint64 start0, uint64 duration0, uint256 released0) = vesting.entryData(0);
        require(beneficiary0 == address(0xB1), "beneficiary0");
        require(total0 == 100 && start0 == 10 && duration0 == 50 && released0 == 0, "entry0");
    }

    function testReleaseBatchTransfersForSeveralEntries() external {
        (MockToken token, RowanLinearBatchVesting vesting) = _deploy();

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address[] memory beneficiaries = new address[](2);
        beneficiaries[0] = alice;
        beneficiaries[1] = bob;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 100;
        amounts[1] = 80;
        uint64[] memory starts = new uint64[](2);
        starts[0] = 100;
        starts[1] = 100;
        uint64[] memory durations = new uint64[](2);
        durations[0] = 10;
        durations[1] = 20;
        vesting.createEntries(beneficiaries, amounts, starts, durations);

        vm.warp(105);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 0;
        ids[1] = 1;

        vm.expectEmit(true, true, false, true, address(vesting));
        emit EntryReleased(0, alice, 50);
        vm.expectEmit(true, true, false, true, address(vesting));
        emit EntryReleased(1, bob, 20);
        vesting.releaseBatch(ids);

        require(token.balanceOf(alice) == 50, "alice released");
        require(token.balanceOf(bob) == 20, "bob released");
        (, , , , uint256 released0) = vesting.entryData(0);
        (, , , , uint256 released1) = vesting.entryData(1);
        require(released0 == 50 && released1 == 20, "released tracked");
        require(token.balanceOf(address(vesting)) == 110, "remaining balance");
    }

    function testMultipleReleasesAccumulateOverTime() external {
        (MockToken token, RowanLinearBatchVesting vesting) = _deploy();

        address beneficiary = address(0xCAFE);
        address[] memory beneficiaries = new address[](1);
        beneficiaries[0] = beneficiary;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 90;
        uint64[] memory starts = new uint64[](1);
        starts[0] = 200;
        uint64[] memory durations = new uint64[](1);
        durations[0] = 9;
        vesting.createEntries(beneficiaries, amounts, starts, durations);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 0;

        vm.warp(203);
        vesting.releaseBatch(ids);
        require(token.balanceOf(beneficiary) == 30, "first release");

        vm.warp(206);
        vesting.releaseBatch(ids);
        require(token.balanceOf(beneficiary) == 60, "second release");

        vm.warp(209);
        vesting.releaseBatch(ids);
        require(token.balanceOf(beneficiary) == 90, "final release");
        (, , , , uint256 releasedAmount) = vesting.entryData(0);
        require(releasedAmount == 90, "released amount final");
    }

    function testOnlyOwnerCanCreateEntries() external {
        (MockToken token, RowanLinearBatchVesting vesting) = _deploy();

        token.mint(address(0xBEEF), 1000);
        vm.prank(address(0xBEEF));
        token.approve(address(vesting), 1000);

        address[] memory beneficiaries = new address[](1);
        beneficiaries[0] = address(0xBEEF);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;
        uint64[] memory starts = new uint64[](1);
        starts[0] = 1;
        uint64[] memory durations = new uint64[](1);
        durations[0] = 10;

        vm.prank(address(0xBEEF));
        try vesting.createEntries(beneficiaries, amounts, starts, durations) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)), "wrong revert");
        }
    }

    function testCreateEntriesLengthMismatchReverts() external {
        (, RowanLinearBatchVesting vesting) = _deploy();

        address[] memory beneficiaries = new address[](2);
        beneficiaries[0] = address(1);
        beneficiaries[1] = address(2);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10;
        uint64[] memory starts = new uint64[](2);
        starts[0] = 1;
        starts[1] = 1;
        uint64[] memory durations = new uint64[](2);
        durations[0] = 10;
        durations[1] = 10;

        try vesting.createEntries(beneficiaries, amounts, starts, durations) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong revert");
        }
    }

    function testReleasableAndReleaseBatchInvalidEntryRevert() external {
        (, RowanLinearBatchVesting vesting) = _deploy();

        try vesting.releasable(0) returns (uint256) {
            revert("expected InvalidEntry");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidEntry.selector, 0)),
                "wrong revert releasable"
            );
        }

        uint256[] memory ids = new uint256[](1);
        ids[0] = 0;
        try vesting.releaseBatch(ids) {
            revert("expected InvalidEntry");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidEntry.selector, 0)),
                "wrong revert release"
            );
        }
    }

    function testNothingToReleaseBeforeStartReverts() external {
        (, RowanLinearBatchVesting vesting) = _deploy();

        address[] memory beneficiaries = new address[](1);
        beneficiaries[0] = address(0xABCD);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 100;
        uint64[] memory starts = new uint64[](1);
        starts[0] = 500;
        uint64[] memory durations = new uint64[](1);
        durations[0] = 10;
        vesting.createEntries(beneficiaries, amounts, starts, durations);

        vm.warp(499);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 0;
        try vesting.releaseBatch(ids) {
            revert("expected NothingToRelease");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToRelease.selector, 0)),
                "wrong revert"
            );
        }
    }
}
